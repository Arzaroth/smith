//! fj's repositories.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const common = @import("fj_common.zig");
const fj_git = @import("fj_git.zig");
const input = @import("fj_input.zig");
const render = @import("fj_render.zig");
const term = @import("../term.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const in_repo = &[_][]const u8{ "host", "remote" };

const in_unit = &[_][]const u8{ "host", "enable" };

const units = [_]struct { []const u8, []const u8 }{
    .{ "issues", "has_issues" },
    .{ "prs", "has_pull_requests" },
    .{ "actions", "has_actions" },
    .{ "wiki", "has_wiki" },
    .{ "packages", "has_packages" },
    .{ "projects", "has_projects" },
    .{ "releases", "has_releases" },
};

const merge_settings = [_][]const u8{
    "allow-fast-forward-only-merge", "allow-manual-merge",          "allow-merge-commits",               "allow-rebase",
    "allow-rebase-explicit",         "allow-rebase-update",         "allow-squash-merge",                "autodetect-manual-merge",
    "default-allow-maintainer-edit", "ignore-whitespace-conflicts", "default-delete-branch-after-merge",
};

pub const answers = [_]Tool.Answer{
    .{ .path = "repo browse", .takes = in_repo, .run = browse },
    .{ .path = "repo clone", .takes = &.{ "host", "ssh", "identity-file" }, .run = clone },
    .{ .path = "repo create", .takes = &.{ "host", "description", "private", "remote", "push", "ssh" }, .run = create },
    .{ .path = "repo delete", .takes = &.{"host"}, .run = delete },
    .{ .path = "repo edit", .takes = &.{ "host", "archived", "default-branch", "description", "enable-prune", "mirror-interval", "name", "private", "template", "website", "avatar", "unset-avatar" }, .run = edit },
    .{ .path = "repo fork", .takes = &.{ "host", "name", "remote" }, .run = fork },
    .{ .path = "repo labels create", .takes = &.{ "host", "description", "exclusive", "archived" }, .run = createLabel },
    .{ .path = "repo labels delete", .takes = &.{"host"}, .run = deleteLabel },
    .{ .path = "repo labels edit", .takes = &.{ "host", "name", "color", "description", "exclusive", "archived" }, .run = editLabel },
    .{ .path = "repo labels view", .takes = &.{ "host", "archived" }, .run = viewLabels },
    .{ .path = "repo migrate", .takes = &.{ "host", "mirror", "private", "include", "lfs-endpoint", "service", "token", "login" }, .run = migrate },
    .{ .path = "repo readme", .takes = in_repo, .run = readme },
    .{ .path = "repo star", .takes = in_repo, .run = star },
    .{ .path = "repo star-status", .takes = &.{ "host", "remote", "list" }, .run = starStatus },
    .{ .path = "repo units actions", .takes = in_unit, .run = editUnit },
    .{ .path = "repo units issues", .takes = in_unit, .run = editUnit },
    .{ .path = "repo units packages", .takes = in_unit, .run = editUnit },
    .{ .path = "repo units projects", .takes = in_unit, .run = editUnit },
    .{ .path = "repo units prs", .takes = &(in_unit.* ++ merge_settings ++ [_][]const u8{ "default-merge-style", "default-update-style" }), .run = editUnit },
    .{ .path = "repo units releases", .takes = in_unit, .run = editUnit },
    .{ .path = "repo units wiki", .takes = &(in_unit.* ++ [_][]const u8{ "branch", "external-url", "globally-editable" }), .run = editUnit },
    .{ .path = "repo unstar", .takes = in_repo, .run = unstar },
    .{ .path = "repo unwatch", .takes = in_repo, .run = unwatch },
    .{ .path = "repo view", .takes = in_repo, .run = view },
    .{ .path = "repo watch", .takes = in_repo, .run = watch },
    .{ .path = "repo watch-status", .takes = &.{ "host", "remote", "list" }, .run = watchStatus },
};

pub const refusals = [_]Tool.Refusal{};

/// The repository named before the subcommand, as in `repo labels O/R view`.
fn led(ctx: *Ctx, inv: *const Invocation) !common.Target {
    return common.repository(ctx, inv, if (inv.leads.len > 0) inv.leads[0] else null);
}

fn plural(ctx: *Ctx, n: i64, one: []const u8, many: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{d} {s}", .{ n, if (n == 1) one else many });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const w = ctx.out;
    try w.print("{s}\n", .{try render.line(ctx, item, "full_name")});
    if (shape.at(item, "parent") == .object) try w.print("Fork of {s}\n", .{try render.line(ctx, item, "parent.full_name")});
    if (shape.on(item, "mirror")) try w.print("Mirror of {s}\n", .{try render.line(ctx, item, "original_url")});
    const description = shape.text(item, "description");
    if (std.mem.indexOfScalar(u8, std.mem.cutSuffix(u8, description, "\n") orelse description, '\n') != null) try w.writeByte('\n');
    try render.quote(ctx, description);
    try w.writeByte('\n');
    try render.archived(ctx, item);
    const language = try render.line(ctx, item, "language");
    if (language.len > 0) try w.print("Primary language is {s}\n", .{language});
    try w.print("{s} - {d} watching - {s}\n", .{
        try plural(ctx, shape.int(item, "stars_count"), "star", "stars"),
        shape.int(item, "watchers_count"),
        try plural(ctx, shape.int(item, "forks_count"), "fork", "forks"),
    });
    var counts: std.ArrayList([]const u8) = .empty;
    const tracked_elsewhere = shape.at(item, "external_tracker") == .object;
    if (shape.on(item, "has_issues") and !tracked_elsewhere) try counts.append(ctx.alloc, try plural(ctx, shape.int(item, "open_issues_count"), "issue", "issues"));
    if (shape.on(item, "has_pull_requests")) try counts.append(ctx.alloc, try plural(ctx, shape.int(item, "open_pr_counter"), "PR", "PRs"));
    if (shape.on(item, "has_releases")) try counts.append(ctx.alloc, try plural(ctx, shape.int(item, "release_counter"), "release", "releases"));
    if (counts.items.len > 0) try w.print("{s}\n", .{try std.mem.join(ctx.alloc, " - ", counts.items)});
    if (tracked_elsewhere) try w.print("Issue tracker is at {s}\n", .{try render.line(ctx, item, "external_tracker.external_tracker_url")});
    try w.print("\nView online at {s}\n", .{try render.line(ctx, item, "html_url")});
    return 0;
}

fn isReadme(name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse name.len], "readme");
}

fn readme(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    const files = try t.client.getValue(try t.repo.path(ctx.alloc, "/contents", .{}));
    const name = for (if (files == .array) files.array.items else &.{}) |f| {
        if (std.mem.eql(u8, shape.text(f, "type"), "file") and isReadme(shape.text(f, "name"))) break shape.text(f, "name");
    } else return ctx.fail("Repo does not have a README", .{});
    const body = try t.client.call(.GET, try t.repo.path(ctx.alloc, "/raw/{s}", .{try api.escape(ctx.alloc, name)}), .{ .accept = "*/*" });
    if (std.ascii.endsWithIgnoreCase(name, ".md")) {
        try render.quote(ctx, body.body);
        try ctx.out.writeByte('\n');
    } else try wrapped(ctx.out, try term.clean(ctx.alloc, body.body, true));
    return 0;
}

/// Quoted text with its lines broken at 78 bytes, as fj prints what is not
/// Markdown.
fn wrapped(w: *std.Io.Writer, text: []const u8) !void {
    const width = 78;
    var lines = std.mem.splitScalar(u8, std.mem.cutSuffix(u8, text, "\n") orelse text, '\n');
    while (lines.next()) |whole| {
        var line = std.mem.trimEnd(u8, whole, "\r");
        while ((std.unicode.utf8CountCodepoints(line) catch line.len) > width) {
            var end: usize = width;
            while (line[end] & 0xc0 == 0x80) end -= 1;
            const at = std.mem.lastIndexOfAny(u8, line[0..end], &std.ascii.whitespace) orelse end;
            try w.print("> {s}\n", .{line[0..at]});
            line = std.mem.trimStart(u8, line[at..], &std.ascii.whitespace);
        }
        try w.print("> {s}\n", .{line});
    }
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    const t = try common.repository(ctx, inv, inv.arg(0));
    try ctx.openBrowser(try t.repo.webUrl(ctx.alloc, "", .{}));
    return 0;
}

fn clone(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    const over_ssh = try fj_git.ssh(ctx, inv, t.repo.host);
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const dir = inv.arg(1) orelse try fj_git.directory(ctx, shape.text(item, "name"), "");
    try fj_git.clone(ctx, try fj_git.address(ctx, item, over_ssh), dir, inv.get("identity-file"));
    const parent = shape.at(item, "parent");
    if (parent == .object) try git.run(ctx, &.{ "-C", dir, "remote", "add", "--", "upstream", try fj_git.address(ctx, parent, over_ssh) });
    try ctx.out.print("Cloned {s} into {s}\n", .{ try render.line(ctx, item, "full_name"), dir });
    return 0;
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const elsewhere = try input.without(ctx, inv, "remote");
    var client = try common.server(ctx, &elsewhere);
    const over_ssh = try fj_git.ssh(ctx, inv, client.host);
    const push = inv.on("push");
    const connect = push or inv.given("remote");
    const remote = inv.get("remote") orelse "origin";
    if (connect) {
        if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return ctx.fail("not in a git repository", .{});
        for (try git.remotes(ctx)) |r| if (std.mem.eql(u8, r.name, remote)) return ctx.fail("A remote named \"{s}\" already exists", .{remote});
    }
    const Create = struct {
        auto_init: bool = false,
        default_branch: []const u8 = "main",
        description: ?[]const u8,
        name: []const u8,
        private: bool,
        readme: []const u8 = "",
        template: bool = false,
        trust_model: []const u8 = "default",
    };
    const item = try client.sendValue(.POST, "/user/repos", Create{ .name = inv.arg(0).?, .description = inv.get("description"), .private = inv.on("private") });
    try ctx.out.print("created new repo at {s}\n", .{try render.line(ctx, item, "html_url")});
    if (!connect) return 0;
    try git.run(ctx, &.{ "remote", "add", "--", remote, try fj_git.address(ctx, item, over_ssh) });
    if (!push) return 0;
    if (try git.currentBranch(ctx) == null) return ctx.fail("HEAD is not on a branch; cannot push to remote", .{});
    try git.run(ctx, &.{ "push", "-u", "--", remote, "HEAD" });
    return 0;
}

fn fork(ctx: *Ctx, inv: *const Invocation) !u8 {
    const spec = inv.arg(0).?;
    var t = try common.repository(ctx, inv, spec);
    if (inv.get("host")) |named| {
        const asked = (try common.place(ctx, &(try input.without(ctx, inv, "remote")), "x/y")).host;
        if (!std.ascii.eqlIgnoreCase(asked.name, t.repo.host.name)) return ctx.fail("conflicting hosts {s} and {s}. please only specify one", .{ t.repo.host.name, named });
    }
    const Fork = struct { name: ?[]const u8 };
    const item = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/forks", .{}), Fork{ .name = inv.get("name") });
    try ctx.out.print("Forked {s}/{s} into {s}\n", .{ t.repo.owner, t.repo.name, try render.line(ctx, item, "full_name") });
    return 0;
}

const services = [_][]const u8{ "git", "github", "gitlab", "forgejo", "gitea", "gogs", "onedev", "gitbucket", "codebase", "pagure", "bitbucket-dc" };

const Included = struct {
    lfs: bool = false,
    wiki: bool = false,
    issues: bool = false,
    prs: bool = false,
    milestones: bool = false,
    labels: bool = false,
    releases: bool = false,

    fn parse(ctx: *Ctx, given: ?[]const u8) !Included {
        var out: Included = .{};
        const list = given orelse return out;
        const all = std.mem.eql(u8, list, "all");
        var it = std.mem.splitScalar(u8, list, ',');
        if (!all) names: while (it.next()) |name| {
            inline for (@typeInfo(Included).@"struct".field_names) |f| if (std.mem.eql(u8, name, f)) {
                @field(out, f) = true;
                continue :names;
            };
            return common.usage(ctx, "invalid value '{s}' for --include: unknown include option", .{list});
        };
        if (all) inline for (@typeInfo(Included).@"struct".field_names) |f| {
            @field(out, f) = true;
        };
        return out;
    }

    fn beyondGit(i: Included) bool {
        return i.wiki or i.issues or i.prs or i.milestones or i.labels or i.releases;
    }
};

fn migrate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const include = try Included.parse(ctx, inv.get("include"));
    const service = try input.choice(ctx, inv, "service", &services) orelse "git";
    const lfs_endpoint = try input.url(ctx, inv, "lfs-endpoint");
    var client = try common.server(ctx, inv);
    if (std.mem.eql(u8, service, "git") and include.beyondGit())
        return ctx.fail("Migrating from a `git` service doesn't support migration items other than LFS. Please specify a different service or remove the included items", .{});

    const given = inv.arg(0).?;
    const trimmed = if (std.mem.endsWith(u8, given, "/")) given[0 .. given.len - 1] else given;
    const source = try std.fmt.allocPrint(ctx.alloc, "{s}{s}{s}", .{
        if (std.mem.indexOf(u8, trimmed, "://") == null) "https://" else "",
        trimmed,
        if (std.mem.endsWith(u8, trimmed, ".git")) "" else ".git",
    });
    const user: ?[]const u8 = if (inv.on("login")) try input.ask(ctx, "Username:", false) else null;
    const password: ?[]const u8 = if (user != null) try input.ask(ctx, "Password:", true) else null;
    const token: ?[]const u8 = if (inv.on("token")) try input.ask(ctx, "Token:", true) else null;

    const target = inv.arg(1).?;
    const slash = std.mem.lastIndexOfScalar(u8, target, '/');
    const Migrate = struct {
        auth_password: ?[]const u8,
        auth_username: ?[]const u8,
        auth_token: ?[]const u8,
        clone_addr: []const u8,
        issues: bool,
        labels: bool,
        lfs: bool,
        lfs_endpoint: ?[]const u8,
        milestones: bool,
        mirror: bool,
        private: bool,
        pull_requests: bool,
        releases: bool,
        repo_name: []const u8,
        repo_owner: ?[]const u8,
        service: []const u8,
        wiki: bool,
    };
    try ctx.out.writeAll("Migrating...\n");
    try ctx.out.flush();
    const wanted: Migrate = .{
        .auth_password = password,
        .auth_username = user,
        .auth_token = token,
        .clone_addr = source,
        .issues = include.issues,
        .labels = include.labels,
        .lfs = include.lfs,
        .lfs_endpoint = lfs_endpoint,
        .milestones = include.milestones,
        .mirror = inv.on("mirror"),
        .private = inv.on("private"),
        .pull_requests = include.prs,
        .releases = include.releases,
        .repo_name = if (slash) |i| target[i + 1 ..] else target,
        .repo_owner = if (slash) |i| target[0..i] else null,
        .service = if (std.mem.eql(u8, service, "bitbucket-dc")) "bitbucketdc" else service,
        .wiki = include.wiki,
    };
    const path = "/repos/migrate";
    var answer = try client.raw(.POST, path, .{ .body = try std.json.Stringify.valueAlloc(ctx.alloc, wanted, .{ .emit_null_optional_fields = false }) });
    if (!answer.ok()) {
        // The server repeats the URL it could not clone, credentials included.
        for ([_]?[]const u8{ password, token }) |hidden| if (hidden) |secret| if (secret.len > 0) {
            answer.body = try std.mem.replaceOwned(u8, ctx.alloc, answer.body, secret, "***");
            answer.body = try std.mem.replaceOwned(u8, ctx.alloc, answer.body, try api.escape(ctx.alloc, secret), "***");
        };
        return client.failStatus(.POST, path, answer);
    }
    const item = try client.parseValue(answer.body);
    try ctx.out.print("Done! View online at {s}\n", .{try render.line(ctx, item, "html_url")});
    return 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    const name = try t.repo.fullName(ctx.alloc);
    const answer = try input.ask(ctx, try std.fmt.allocPrint(ctx.alloc, "Are you sure you want to delete {s}? (y/N)", .{name}), false);
    if (!surface.contains(&.{ "Yes", "yes", "Y", "y" }, answer)) {
        try ctx.out.writeAll("Did not delete\n");
        return 0;
    }
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "", .{}), .{});
    try ctx.out.print("Deleted {s}\n", .{name});
    return 0;
}

/// Whether a path answers with a success rather than 404.
fn found(client: *api.Client, path: []const u8) !bool {
    const r = try client.raw(.GET, path, .{});
    if (r.status == 404) return false;
    if (!r.ok()) return client.failStatus(.GET, path, r);
    return true;
}

fn starPath(ctx: *Ctx, t: *const common.Target) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "/user/starred/{s}/{s}", .{ t.repo.owner, t.repo.name });
}

fn isStarred(ctx: *Ctx, t: *common.Target) !bool {
    if (try found(&t.client, try starPath(ctx, t))) return true;
    if (!try found(&t.client, try t.repo.path(ctx.alloc, "", .{}))) return ctx.fail("Could not find the specified repo", .{});
    return false;
}

fn star(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    if (try isStarred(ctx, &t)) {
        try ctx.out.writeAll("You already starred this repo\n");
        return 0;
    }
    _ = try t.client.call(.PUT, try starPath(ctx, &t), .{});
    try ctx.out.print("Starred {s}/{s}!\n", .{ t.repo.owner, t.repo.name });
    return 0;
}

fn unstar(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    if (!try isStarred(ctx, &t)) {
        try ctx.out.writeAll("You already don't star this repo\n");
        return 0;
    }
    _ = try t.client.call(.DELETE, try starPath(ctx, &t), .{});
    try ctx.out.print("Removed star from {s}/{s}!\n", .{ t.repo.owner, t.repo.name });
    return 0;
}

fn listed(ctx: *Ctx, inv: *const Invocation, path: []const u8) ![]const json.Value {
    if (inv.arg(0) != null) return common.usage(ctx, "--list cannot be used with a repository", .{});
    var client = try common.server(ctx, inv);
    const list = try client.getValue(path);
    return if (list == .array) list.array.items else &.{};
}

fn names(ctx: *Ctx, repositories: []const json.Value, word: []const u8) !void {
    for (repositories) |r| try ctx.out.print("{s} {s}/{s}\n", .{ word, try render.line(ctx, r, "owner.login"), try render.line(ctx, r, "name") });
}

fn starStatus(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.on("list")) {
        const list = try listed(ctx, inv, "/user/starred");
        try ctx.out.print("You star {s}\n", .{try plural(ctx, @intCast(list.len), "repo", "-> repos")});
        try names(ctx, list, "Starred");
        return 0;
    }
    var t = try common.repository(ctx, inv, inv.arg(0));
    const is = try isStarred(ctx, &t);
    try ctx.out.print("You have {s}starred {s}/{s}\n", .{ if (is) "" else "not ", t.repo.owner, t.repo.name });
    return 0;
}

fn isWatched(ctx: *Ctx, t: *common.Target) !bool {
    return found(&t.client, try t.repo.path(ctx.alloc, "/subscription", .{}));
}

fn watch(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    if (try isWatched(ctx, &t)) {
        try ctx.out.writeAll("You already watch this repo\n");
        return 0;
    }
    _ = try t.client.call(.PUT, try t.repo.path(ctx.alloc, "/subscription", .{}), .{});
    try ctx.out.print("You are now watching {s}/{s}\n", .{ t.repo.owner, t.repo.name });
    return 0;
}

fn unwatch(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.arg(0));
    if (!try isWatched(ctx, &t)) {
        try ctx.out.writeAll("You already don't watch this repo\n");
        return 0;
    }
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/subscription", .{}), .{});
    try ctx.out.print("You no longer watch {s}/{s}\n", .{ t.repo.owner, t.repo.name });
    return 0;
}

fn watchStatus(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.on("list")) {
        const list = try listed(ctx, inv, "/user/subscriptions");
        try ctx.out.print("You are subscribed to {d} repos\n", .{list.len});
        try names(ctx, list, "Subscribed to");
        return 0;
    }
    var t = try common.repository(ctx, inv, inv.arg(0));
    const is = try isWatched(ctx, &t);
    try ctx.out.print("You are {s}subscribed to {s}/{s}\n", .{ if (is) "" else "not ", t.repo.owner, t.repo.name });
    return 0;
}

const Body = struct {
    alloc: std.mem.Allocator,
    object: json.ObjectMap = .empty,

    fn text(b: *Body, inv: *const Invocation, flag: []const u8, key: []const u8) !void {
        if (inv.get(flag)) |v| try b.object.put(b.alloc, key, .{ .string = v });
    }

    fn boolean(b: *Body, ctx: *Ctx, inv: *const Invocation, flag: []const u8, key: []const u8) !void {
        if (try input.boolean(ctx, inv, flag)) |v| try b.object.put(b.alloc, key, .{ .bool = v });
    }

    fn put(b: *Body, key: []const u8, value: ?[]const u8) !void {
        if (value) |v| try b.object.put(b.alloc, key, .{ .string = v });
    }
};

/// A flag's name as the API spells it.
fn underscored(ctx: *Ctx, flag: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, ctx.alloc, flag, "-", "_");
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.given("avatar") and inv.given("unset-avatar")) return common.usage(ctx, "--avatar cannot be used with --unset-avatar", .{});
    var body: Body = .{ .alloc = ctx.alloc };
    for ([_][]const u8{ "archived", "enable-prune", "private", "template" }) |f| try body.boolean(ctx, inv, f, try underscored(ctx, f));
    for ([_][]const u8{ "default-branch", "description", "mirror-interval", "name", "website" }) |f| try body.text(inv, f, try underscored(ctx, f));
    const image: ?[]const u8 = if (inv.get("avatar")) |file| blk: {
        const bytes = try input.read(ctx, file);
        const out = try ctx.alloc.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.len));
        break :blk std.base64.standard.Encoder.encode(out, bytes);
    } else null;
    var t = try common.repository(ctx, inv, inv.arg(0));
    if (body.object.count() > 0) {
        _ = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "", .{}), json.Value{ .object = body.object });
        if (inv.get("name")) |name| t.repo.name = name;
    }
    const path = try t.repo.path(ctx.alloc, "/avatar", .{});
    if (image) |i| {
        try t.client.sendNoContent(.POST, path, .{ .image = i });
    } else if (inv.on("unset-avatar")) _ = try t.client.call(.DELETE, path, .{});
    return 0;
}

fn editUnit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const unit = inv.path()["repo units ".len..];
    var body: Body = .{ .alloc = ctx.alloc };
    for (units) |u| if (std.mem.eql(u8, u[0], unit)) try body.boolean(ctx, inv, "enable", u[1]);
    for (merge_settings) |f| try body.boolean(ctx, inv, f, try underscored(ctx, f));
    try body.put("default_merge_style", try input.choice(ctx, inv, "default-merge-style", &.{ "merge", "rebase", "rebase-merge", "squash", "fast-forward-only" }));
    try body.put("default_update_style", try input.choice(ctx, inv, "default-update-style", &.{ "rebase", "merge" }));
    try body.text(inv, "branch", "wiki_branch");
    try body.boolean(ctx, inv, "globally-editable", "globally_editable_wiki");
    if (try input.url(ctx, inv, "external-url")) |url| {
        var wiki: json.ObjectMap = .empty;
        try wiki.put(ctx.alloc, "external_wiki_url", .{ .string = url });
        try body.object.put(ctx.alloc, "external_wiki", .{ .object = wiki });
    }
    var t = try led(ctx, inv);
    _ = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "", .{}), json.Value{ .object = body.object });
    return 0;
}

/// A label on its color. fj colors the background even in a pipe, where it
/// leaves out the text color and the reset.
fn painted(ctx: *Ctx, label: json.Value) ![]const u8 {
    const name = std.mem.trim(u8, try render.line(ctx, label, "name"), " \t");
    if (ctx.stdout_tty and !ctx.color) return name;
    const hex = shape.text(label, "color");
    const rgb = if (hex.len == 6) std.fmt.parseInt(u24, hex, 16) catch null else null;
    const color = rgb orelse return ctx.fail("invalid label color \"{s}\"", .{hex});
    const r: f32 = @floatFromInt(color >> 16);
    const g: f32 = @floatFromInt(color >> 8 & 0xff);
    const b: f32 = @floatFromInt(color & 0xff);
    const bright = (0.299 * r + 0.578 * g + 0.114 * b) / 255.0 > 0.5;
    const text, const reset = if (!ctx.stdout_tty) .{ "", "" } else .{ if (bright) "\x1b[30m" else "\x1b[37m", "\x1b[0m" };
    const back = try std.fmt.allocPrint(ctx.alloc, "\x1b[48;2;{d};{d};{d}m", .{ color >> 16, color >> 8 & 0xff, color & 0xff });
    const slash = std.mem.indexOfScalar(u8, name, '/');
    if (!shape.on(label, "exclusive") or slash == null) return std.fmt.allocPrint(ctx.alloc, "{s}{s} {s} {s}", .{ back, text, name, reset });
    const dark = [3]u8{ @trunc(r * 0.85), @trunc(g * 0.85), @trunc(b * 0.85) };
    return std.fmt.allocPrint(ctx.alloc, "\x1b[48;2;{d};{d};{d}m{s} {s} {s} {s} {s}", .{ dark[0], dark[1], dark[2], text, name[0..slash.?], back, name[slash.? + 1 ..], reset });
}

fn labelList(ctx: *Ctx, t: *common.Target) ![]const json.Value {
    const list = try t.client.getValue(try t.repo.path(ctx.alloc, "/labels", .{}));
    return if (list == .array) list.array.items else &.{};
}

fn viewLabels(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try led(ctx, inv);
    for (try labelList(ctx, &t)) |l| {
        const archived = shape.on(l, "is_archived");
        if (archived and !inv.on("archived")) continue;
        const description = try render.line(ctx, l, "description");
        try ctx.out.print("{s} {d}{s}\n  {s}\n\n", .{ try painted(ctx, l), shape.int(l, "id"), if (archived) "(archived)" else "", if (description.len > 0) description else "(no description)" });
    }
    return 0;
}

/// A label's number, or the one with that name.
fn labelId(ctx: *Ctx, t: *common.Target, given: []const u8) !i64 {
    if (std.fmt.parseInt(i64, given, 10)) |id| return id else |_| {}
    const all = try t.client.listValues(try t.repo.path(ctx.alloc, "/labels", .{}), std.math.maxInt(u32), null);
    for (all) |l| if (std.mem.eql(u8, shape.text(l, "name"), given)) return shape.int(l, "id");
    return ctx.fail("No label found with the given name.", .{});
}

fn createLabel(ctx: *Ctx, inv: *const Invocation) !u8 {
    const description = try render.typed(ctx, inv, "description", "");
    var t = try led(ctx, inv);
    const Label = struct { color: []const u8, description: ?[]const u8, exclusive: bool, is_archived: bool, name: []const u8 };
    const made = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/labels", .{}), Label{
        .color = inv.arg(1).?,
        .description = description,
        .exclusive = inv.on("exclusive"),
        .is_archived = inv.on("archived"),
        .name = inv.arg(0).?,
    });
    try ctx.out.print("Successfully created label {s}\n", .{try painted(ctx, made)});
    return 0;
}

fn deleteLabel(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try led(ctx, inv);
    const id = try labelId(ctx, &t, inv.arg(0).?);
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/labels/{d}", .{id}), .{});
    try ctx.out.print("Successfully deleted label {s}\n", .{inv.arg(0).?});
    return 0;
}

fn editLabel(ctx: *Ctx, inv: *const Invocation) !u8 {
    const Label = struct { color: ?[]const u8, description: ?[]const u8, exclusive: ?bool, is_archived: ?bool, name: ?[]const u8 };
    const exclusive = try input.boolean(ctx, inv, "exclusive");
    const archived = try input.boolean(ctx, inv, "archived");
    var t = try led(ctx, inv);
    const id = try labelId(ctx, &t, inv.arg(0).?);
    const edited = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/labels/{d}", .{id}), Label{
        .color = inv.get("color"),
        .description = try render.typed(ctx, inv, "description", ""),
        .exclusive = exclusive,
        .is_archived = archived,
        .name = inv.get("name"),
    });
    try ctx.out.print("Edited label: {s}\n", .{try painted(ctx, edited)});
    return 0;
}
