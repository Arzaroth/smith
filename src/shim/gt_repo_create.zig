const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const repos = @import("gt_repo.zig");
const local = @import("gt_repo_git.zig");
const Clone = @import("gt_pull_git.zig");
const git = @import("../git.zig");
const accounts = @import("gt_accounts.zig");
const same = std.ascii.eqlIgnoreCase;

const copy = [_][]const u8{ "copy-content", "copy-git-hooks", "copy-avatar", "copy-labels", "copy-topics", "copy-webhooks" };
const init_flags = [_][]const u8{ "auto-init", "label-template", "gitignores", "license", "readme", "as-template", "trust-model", "object-format" };
pub const answers = [_]Tool.Answer{
    .{ .path = "repo create", .takes = &(copy ++ init_flags ++ [_][]const u8{ "host", "user", "json", "jq", "csv", "clone", "default-branch", "description", "org", "private", "public", "push", "remote-name", "source", "team", "template" }), .run = create },
    .{ .path = "repo migrate", .takes = &(accounts.item_flags ++ [_][]const u8{ "auth-password", "auth-password-file", "auth-token", "auth-token-file", "auth-user", "description", "issues", "labels", "lfs", "lfs-endpoint", "milestones", "mirror", "mirror-interval", "name", "owner", "private", "pull-requests", "releases", "server-path", "service", "timeout", "wiki" }), .run = migrate },
};

fn spelling(ctx: *Ctx, client: *api.Client, value: ?[]const u8, path: []const u8) !?[]const u8 {
    const raw = value orelse return null;
    const items = try client.getValue(path);
    if (items != .array) return ctx.fail("expected template names", .{});
    var list: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, raw, ',');
    while (parts.next()) |word| {
        for (items.array.items) |entry| {
            const s = if (entry == .string) entry.string else shape.text(entry, "key");
            if (s.len > 0 and same(s, std.mem.trim(u8, word, " "))) {
                try list.append(ctx.alloc, s);
                break;
            }
        } else return common.usage(ctx, "unknown template {s}", .{word});
    }
    return try std.mem.join(ctx.alloc, ",", list.items);
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const raw = try accounts.required(ctx, inv.arg(0), "a name", "Repository");
    var org = try code.notBlank(ctx, inv, "org");
    const name = try repos.checkedName(ctx, if (std.mem.indexOfScalar(u8, raw, '/')) |i| blk: {
        if (org != null or i == 0) return common.usage(ctx, "specify the owner once", .{});
        org = raw[0..i];
        break :blk raw[i + 1 ..];
    } else raw);
    if (org) |s| if (!target.segment(s)) return common.usage(ctx, "invalid organization", .{});
    const template = try code.notBlank(ctx, inv, "template");
    const source = try code.notBlank(ctx, inv, "source");
    const team = try code.notBlank(ctx, inv, "team");
    if (team != null and org == null) return common.usage(ctx, "--team requires an organization", .{});
    if (inv.on("public") and inv.given("private")) return common.usage(ctx, "conflicting visibility", .{});
    if (template != null) {
        for (init_flags) |f| if (inv.given(f)) return common.usage(ctx, "--{s} conflicts with --template", .{f});
        if (@import("../repo.zig").parseSpec(template.?) == null) return common.usage(ctx, "expected a template repository", .{});
    } else {
        for (copy) |f| if (inv.given(f)) return common.usage(ctx, "--{s} requires --template", .{f});
        if (!inv.on("auto-init")) for ([_][]const u8{ "gitignores", "license", "readme", "default-branch" }) |f| if (inv.given(f)) return common.usage(ctx, "--{s} requires --auto-init", .{f});
    }
    if (source == null and (inv.given("remote-name") or inv.given("push"))) return common.usage(ctx, "publish options require --source", .{});
    if (source != null and (inv.on("clone") or inv.on("auto-init") or template != null)) return common.usage(ctx, "--source requires an empty destination", .{});
    if (ctx.dry_run != null and (source != null or inv.on("clone"))) return common.usage(ctx, "dry runs cannot change a clone", .{});
    const description = inv.get("description");
    if (description) |v| try repos.checkDescription(ctx, v);
    const branch = try code.notBlank(ctx, inv, "default-branch");
    if (branch) |b| try code.requireRefs(ctx, "branch", &.{b});
    const trust = if (inv.given("trust-model")) try common.choice(ctx, inv, "trust-model", &.{ "default", "committer", "collaborator", "collaboratorcommitter" }) else null;
    var format = if (inv.given("object-format")) try common.choice(ctx, inv, "object-format", &.{ "sha1", "sha256" }) else null;
    const remote = try local.remoteName(ctx, inv.get("remote-name") orelse "origin");
    var push_branch: ?[]const u8 = null;
    const before = ctx.cwd;
    defer ctx.cwd = before;
    if (source) |dir| {
        ctx.cwd = try common.inCwd(ctx, dir);
        const prefix = try git.capture(ctx, &.{ "rev-parse", "--show-prefix" }) orelse return common.usage(ctx, "--source requires a clone", .{});
        if (prefix.len > 0 or !eql(u8, try git.capture(ctx, &.{ "rev-parse", "--is-inside-work-tree" }) orelse "", "true")) return common.usage(ctx, "--source must be the clone root", .{});
        if (try git.capture(ctx, &.{ "remote", "get-url", "--", remote }) != null) return ctx.fail("remote already exists", .{});
        const actual = try git.capture(ctx, &.{ "rev-parse", "--show-object-format" }) orelse return ctx.fail("unknown object format", .{});
        if (format != null and !eql(u8, format.?, actual)) return common.usage(ctx, "object format mismatch", .{});
        format = actual;
        if (inv.on("push")) {
            push_branch = try Clone.currentBranch(ctx) orelse return common.usage(ctx, "checkout a branch before pushing", .{});
            if (try code.localCommit(ctx, "HEAD") == null) return common.usage(ctx, "no commits to push", .{});
        }
    }
    const base = if (template) |s| try target.repository(ctx, inv, s) else null;
    var client = if (base) |t| t.client else try target.server(ctx, inv);
    const me = try target.me(ctx, &client);
    if (org) |o| if (same(o, me)) {
        org = null;
    };
    if (team != null and org == null) return common.usage(ctx, "a personal repository has no teams", .{});
    const owner = org orelse me;
    if (!target.segment(owner)) return ctx.fail("invalid owner", .{});
    const full = try std.mem.join(ctx.alloc, "/", &.{ owner, name });
    const ids = if (team) |s| try repos.teamIds(ctx, &client, owner, &.{s}) else null;
    if (inv.arg(0) == null and !try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Create {s}?", .{full}), false)) return error.Canceled;
    var item = if (base) |t| try client.sendValue(.POST, try t.repo.path(ctx.alloc, "/generate", .{}), .{
        .name = name,
        .owner = owner,
        .description = description,
        .default_branch = branch,
        .private = inv.on("private"),
        .git_content = code.switched(inv, "copy-content") orelse true,
        .git_hooks = code.switched(inv, "copy-git-hooks") orelse true,
        .avatar = code.switched(inv, "copy-avatar") orelse true,
        .labels = code.switched(inv, "copy-labels") orelse true,
        .topics = code.switched(inv, "copy-topics") orelse true,
        .webhooks = inv.on("copy-webhooks"),
    }) else try client.sendValue(.POST, if (org) |o| try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/repos", .{o}) else "/user/repos", .{
        .name = name,
        .description = description,
        .private = inv.on("private"),
        .auto_init = inv.on("auto-init"),
        .template = inv.on("as-template"),
        .default_branch = branch,
        .trust_model = trust,
        .object_format_name = format,
        .readme = inv.get("readme"),
        .gitignores = try spelling(ctx, &client, inv.get("gitignores"), "/gitignore/templates"),
        .license = try spelling(ctx, &client, inv.get("license"), "/licenses"),
        .issue_labels = try spelling(ctx, &client, inv.get("label-template"), "/label/templates"),
    });
    if (ctx.dry_run == null and !same(shape.text(item, "full_name"), full)) return ctx.fail("server created an unexpected repository", .{});
    if (ctx.dry_run == null and inv.on("private") and !shape.on(item, "private")) return ctx.fail("server did not confirm the repository is private", .{});
    if (ids) |team_ids| _ = try client.call(.PUT, try std.fmt.allocPrint(ctx.alloc, "/teams/{d}/repos/{s}", .{ team_ids[0], full }), .{});
    if (ctx.dry_run != null) return 0;
    var place = target.Place{ .client = client, .repo = .{ .host = client.host, .owner = owner, .name = name } };
    const c = Clone{ .ctx = ctx, .place = &place };
    if (source != null) {
        try c.run(&.{ "remote", "add", "--", remote, try local.cloneUrl(c, item) });
        if (push_branch) |b| {
            try c.checkPush(remote, full);
            try c.reach(remote, &.{ "push", "--quiet", "--set-upstream", "--", remote, try std.mem.concat(ctx.alloc, u8, &.{ "refs/heads/", b }) });
            try item.object.put(ctx.alloc, "empty", .{ .bool = false });
            try item.object.put(ctx.alloc, "default_branch", shapes.string(b));
        }
    }
    const status = try accounts.created(&p, item, shapes.repository_fields, shape.text(item, "html_url"));
    if (inv.on("clone")) try local.checkout(c, inv, item, name, "upstream");
    return status;
}

fn sourceUrl(s: []const u8) bool {
    const uri = std.Uri.parse(s) catch return false;
    return uri.host != null and uri.user == null and uri.password == null and uri.fragment == null and uri.query == null and @import("surface.zig").contains(&.{ "http", "https", "git" }, uri.scheme);
}

fn importRepo(client: *api.Client, body: []const u8) !json.Value {
    const r = try client.raw(.POST, "/repos/migrate", .{ .body = body });
    if (!r.ok()) return client.ctx.fail("repository migration failed (HTTP {d})", .{r.status});
    return client.parseValue(r.body);
}

fn migrate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const server = try code.notBlank(ctx, inv, "server-path");
    const service = try common.choice(ctx, inv, "service", &.{ "git", "gitea", "gitlab", "gogs", "github", "bitbucket" });
    if (eql(u8, service, "bitbucket")) return ctx.fail("Forgejo cannot migrate Bitbucket metadata", .{});
    const source = server orelse try accounts.required(ctx, inv.arg(0), "a URL", "Source URL");
    const user = try code.notBlank(ctx, inv, "auth-user");
    const password = inv.given("auth-password") or inv.given("auth-password-file");
    const token = inv.given("auth-token") or inv.given("auth-token-file");
    if (server != null) {
        if (inv.arg(0) != null or !std.fs.path.isAbsolute(source) or token or password or user != null or !eql(u8, service, "git")) return common.usage(ctx, "server paths require an absolute path without remote credentials", .{});
    } else if (!sourceUrl(source)) return common.usage(ctx, "expected an HTTP(S) or git URL without credentials", .{});
    if ((password and user == null) or (token and (password or user != null))) return common.usage(ctx, "invalid source credentials", .{});
    const last = std.fs.path.basename(std.mem.trimEnd(u8, source, "/"));
    const name = try repos.checkedName(ctx, inv.get("name") orelse if (std.mem.endsWith(u8, last, ".git")) last[0 .. last.len - 4] else last);
    const owner = try code.notBlank(ctx, inv, "owner");
    if (owner) |o| if (!target.segment(o)) return common.usage(ctx, "invalid owner", .{});
    try repos.checkDescription(ctx, code.given(inv, "description"));
    const mirror = inv.on("mirror");
    if (mirror or eql(u8, service, "git")) for ([_][]const u8{ "issues", "labels", "milestones", "pull-requests", "releases" }) |f| if (inv.on(f)) return common.usage(ctx, "cannot import --{s} with this source", .{f});
    if (inv.get("mirror-interval")) |s| if (!mirror or (accounts.nanoseconds(s) orelse -1) < 0) return common.usage(ctx, "invalid mirror interval", .{});
    if (inv.get("lfs-endpoint")) |url| if (!inv.on("lfs") or !sourceUrl(url)) return common.usage(ctx, "invalid LFS endpoint", .{});
    const timeout = accounts.nanoseconds(inv.get("timeout") orelse "10m") orelse 0;
    if (timeout <= 0) return common.usage(ctx, "--timeout must be positive", .{});
    const body = try json.Stringify.valueAlloc(ctx.alloc, .{
        .repo_name = name,
        .uid = @as(i64, 0),
        .repo_owner = owner,
        .clone_addr = source,
        .service = service,
        .description = inv.get("description"),
        .auth_username = user,
        .auth_password = try common.secret(ctx, inv, "auth-password", "auth-password-file"),
        .auth_token = try common.secret(ctx, inv, "auth-token", "auth-token-file"),
        .issues = inv.on("issues"),
        .labels = inv.on("labels"),
        .milestones = inv.on("milestones"),
        .pull_requests = inv.on("pull-requests"),
        .releases = inv.on("releases"),
        .wiki = inv.on("wiki"),
        .mirror = mirror,
        .mirror_interval = inv.get("mirror-interval"),
        .private = inv.on("private"),
        .lfs = inv.on("lfs"),
        .lfs_endpoint = inv.get("lfs-endpoint"),
    }, .{ .emit_null_optional_fields = false });
    var client = try target.server(ctx, inv);
    if (inv.arg(0) == null and server == null and !try ctx.confirm("Start migration?", false)) return error.Canceled;
    const Result = union(enum) { done: anyerror!json.Value, timer: std.Io.Cancelable!void };
    var buffer: [2]Result = undefined;
    var race = std.Io.Select(Result).init(ctx.io, &buffer);
    defer race.cancelDiscard();
    try race.concurrent(.timer, std.Io.sleep, .{ ctx.io, .fromNanoseconds(timeout), .awake });
    race.async(.done, importRepo, .{ &client, body });
    const item = switch (try race.await()) {
        .done => |v| try v,
        .timer => return ctx.fail("migration timed out and may continue on the server", .{}),
    };
    return accounts.created(&p, item, shapes.repository_fields, shape.text(item, "html_url"));
}
