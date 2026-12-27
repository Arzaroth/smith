const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;
const eql = common.eql;

const git = @import("../git.zig");
const native = @import("../cmd/common.zig");
const Argv = common.Argv;
const fmt = std.fmt.allocPrint;

pub const answers = [_]Tool.Answer{
    .{ .path = "repo list", .takes = &(common.out_flags ++ common.page_flags ++ [_][]const u8{ "all", "archived", "group", "member", "mine", "order", "paginate", "sort", "starred", "user" }), .run = list },
    .{ .path = "repo search", .takes = &(common.out_flags ++ common.page_flags ++ [_][]const u8{"search"}), .run = list },
    .{ .path = "repo view", .takes = &.{ "branch", "web", "output", "jq" }, .run = view },
    .{ .path = "repo create", .takes = &.{ "private", "public", "group", "name", "description", "defaultBranch", "skipGitInit", "readme", "remoteName" }, .run = create },
    .{ .path = "repo update", .takes = &.{ "archive", "description", "defaultBranch" }, .run = update },
    .{ .path = "repo fork", .takes = &.{ "clone", "remote", "name", "path" }, .run = local },
    .{ .path = "repo clone", .run = local },
    .{ .path = "repo delete", .takes = &.{"yes"}, .run = local },
    .{ .path = "repo remote add", .takes = &.{ "name", "protocol" }, .run = remote },
    .{ .path = "repo mirror", .takes = &.{ "direction", "enabled", "url" }, .run = mirror },
    .{ .path = "repo archive", .takes = &.{ "format", "sha" }, .run = archive },
    .{ .path = "repo transfer", .takes = &.{ "target-namespace", "yes" }, .run = transfer },
    .{ .path = "repo members add", .takes = &.{ "repo", "username", "role" }, .run = member },
    .{ .path = "repo members remove", .takes = &.{ "repo", "username" }, .run = member },
};
pub const refusals = [_]Tool.Refusal{
    .{ .path = "repo publish", .why = "Forgejo has no CI/CD catalog" },
};

const Sort = struct {
    key: []const u8,
    desc: bool,
    fn before(s: Sort, a: json.Value, b: json.Value) bool {
        const left = if (s.desc) b else a;
        const right = if (s.desc) a else b;
        if (shape.at(left, s.key) == .integer) return shape.int(left, s.key) < shape.int(right, s.key);
        return std.mem.lessThan(u8, shape.text(left, s.key), shape.text(right, s.key));
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "all", "group", "member", "mine", "starred", "user" });
    const page = try common.Page.init(ctx, inv);
    const order = try common.choice(ctx, inv, "order", &.{ "last_activity_at", "id", "name", "path", "created_at", "updated_at", "star_count" });
    const sort: Sort = .{ .key = if (eql(order, "last_activity_at")) "updated_at" else if (eql(order, "path")) "name" else if (eql(order, "star_count")) "stars_count" else order, .desc = eql(try common.choice(ctx, inv, "sort", &.{ "desc", "asc" }), "desc") };
    const search = eql(inv.path(), "repo search");
    const q = if (search) try common.required(ctx, inv, "search") else null;
    var client = try common.hostClient(ctx, null);
    const path = if (search or inv.on("all")) try native.query(ctx, "/repos/search", &.{.{ "q", q }}) else if (inv.get("group")) |g| try fmt(ctx.alloc, "/orgs/{s}/repos", .{try api.escape(ctx.alloc, g)}) else if (inv.get("user")) |u| try fmt(ctx.alloc, "/users/{s}/repos", .{try api.escape(ctx.alloc, u)}) else if (inv.on("starred")) "/user/starred" else "/user/repos";
    const owner = if (eql(path, "/user/repos") and !inv.on("member")) try common.me(ctx, &client) else null;
    var values: std.ArrayList(json.Value) = .empty;
    const items = try client.listValues(path, 10000, if (search or inv.on("all")) "data" else null);
    for (items) |v| {
        if (owner) |o| if (!std.ascii.eqlIgnoreCase(o, shape.text(v, "owner.login"))) continue;
        if (inv.given("archived") and shape.on(v, "archived") != inv.on("archived")) continue;
        try values.append(ctx.alloc, v);
    }
    if (!search) std.mem.sort(json.Value, values.items, sort, Sort.before);
    const results = if (inv.on("paginate")) values.items[@min(values.items.len, (page.number - 1) * page.per)..] else page.window(values.items);
    var out: json.Array = .init(ctx.alloc);
    for (results) |v| {
        if (as_json) {
            const r: @import("../repo.zig").Repo = .{ .host = client.host, .owner = shape.text(v, "owner.login"), .name = shape.text(v, "name") };
            try out.append(try shapes.project(ctx, r, v));
        } else try ctx.out.print("{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, "full_name")), try common.clean(ctx, shape.text(v, "html_url")) });
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    var at = try common.place(ctx, inv, inv.arg(0));
    if (inv.on("web")) {
        const url = if (inv.get("branch")) |b| try at.repo.webUrl(ctx.alloc, "/src/branch/{s}", .{try api.escape(ctx.alloc, b)}) else try at.repo.webUrl(ctx.alloc, "", .{});
        try ctx.openBrowser(url);
        return 0;
    }
    if (inv.given("branch")) return common.usage(ctx, "--branch needs --web here", .{});
    if (as_json) return common.printJson(ctx, try shapes.project(ctx, at.repo, try at.get("", .{})));
    return common.smith(ctx, &.{ "repo", "view", "-R", try at.spec() });
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "private", "public" });
    const path = inv.arg(0) orelse inv.get("name") orelse return common.usage(ctx, "supply a repository name", .{});
    if (inv.get("group") != null and std.mem.indexOfScalar(u8, path, '/') != null) return common.usage(ctx, "use a bare name with --group", .{});
    const spec = if (inv.get("group")) |g| try fmt(ctx.alloc, "{s}/{s}", .{ g, path }) else path;
    var at = try common.place(ctx, inv, spec);
    if (inv.get("name")) |n| if (!eql(n, at.repo.name)) return common.usage(ctx, "Forgejo uses the same name for the project and its path", .{});
    const readme = inv.on("readme");
    const skip = inv.on("skipGitInit");
    if (inv.given("remoteName") and (skip or readme)) return common.usage(ctx, "--remoteName needs local initialization without --readme", .{});
    const name = inv.get("remoteName") orelse "origin";
    if (!skip and !readme) {
        _ = try git.safeName(ctx, "remote", name);
        if (try git.capture(ctx, &.{ "remote", "get-url", name }) != null) return ctx.fail("remote {s} already exists", .{name});
    }
    const mine = std.ascii.eqlIgnoreCase(try common.me(ctx, &at.client), at.repo.owner);
    const endpoint = if (mine) "/user/repos" else try fmt(ctx.alloc, "/orgs/{s}/repos", .{try api.escape(ctx.alloc, at.repo.owner)});
    const made = try at.client.sendValue(.POST, endpoint, .{ .name = at.repo.name, .description = inv.get("description"), .default_branch = inv.get("defaultBranch"), .private = !inv.on("public"), .auto_init = readme });
    try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
    if (skip) return 0;
    if (readme) return common.smith(ctx, &.{ "repo", "clone", try at.spec() });
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) try git.run(ctx, &.{"init"});
    try addRemote(&at, made, name, null);
    return 0;
}

fn update(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (!inv.given("archive") and !inv.given("defaultBranch") and !inv.given("description")) return common.usage(ctx, "supply a setting to update", .{});
    var at = try common.place(ctx, inv, inv.arg(0));
    const made = try at.send(.PATCH, "", .{}, .{ .archived = if (inv.given("archive")) inv.on("archive") else null, .description = inv.get("description"), .default_branch = inv.get("defaultBranch") });
    try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
    return 0;
}

fn local(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (eql(inv.path(), "repo clone") and inv.arg(0) == null) return common.usage(ctx, "give a repository to clone", .{});
    const at = try common.place(ctx, inv, inv.arg(0));
    const in_clone = eql(inv.path(), "repo fork") and inv.arg(0) == null and inv.get("repo") == null;
    if (inv.on("remote") and !in_clone) return common.usage(ctx, "--remote requires an in-clone fork without a repository argument", .{});
    var a = try Argv.init(ctx, &.{ "repo", inv.path()["repo ".len..] });
    if (!in_clone) try a.add(try at.spec());
    if (inv.arg(1)) |dir| {
        if (std.mem.startsWith(u8, dir, "-")) return common.usage(ctx, "use ./ before a directory beginning with -", .{});
        try a.add(dir);
    }
    try common.exclusive(ctx, inv, &.{ "clone", "remote" });
    try a.on("clone", inv.on("clone"));
    try a.on("remote", inv.on("remote"));
    try a.on("yes", inv.on("yes"));
    if (inv.get("name")) |n| if (inv.get("path")) |p| if (!eql(p, n)) return common.usage(ctx, "Forgejo uses the same name and path", .{});
    try a.flag("fork-name", inv.get("name") orelse inv.get("path"));
    if (inv.gitflags.len > 0) {
        try a.add("--");
        for (inv.gitflags) |f| try a.add(f);
    }
    return a.run();
}

fn addRemote(at: *Place, v: json.Value, name: []const u8, protocol: ?[]const u8) !void {
    const ssh = if (protocol) |p| eql(p, "ssh") else at.repo.host.git_protocol == .ssh;
    const url = shape.text(v, if (ssh) "ssh_url" else "clone_url");
    if (url.len == 0) return at.ctx.fail("no clone URL for {s}", .{try at.name()});
    try git.run(at.ctx, &.{ "remote", "add", "--", try git.safeName(at.ctx, "remote", name), url });
}

fn remote(ctx: *Ctx, inv: *const Invocation) !u8 {
    _ = try common.choice(ctx, inv, "protocol", &.{ "ssh", "https" });
    var at = try common.place(ctx, inv, inv.arg(0));
    try addRemote(&at, try at.get("", .{}), inv.get("name") orelse at.repo.owner, inv.get("protocol"));
    return 0;
}

fn archive(ctx: *Ctx, inv: *const Invocation) !u8 {
    const format = try common.choice(ctx, inv, "format", &.{ "zip", "tar.gz" });
    var at = try common.place(ctx, inv, inv.arg(0));
    const ref = inv.get("sha") orelse shape.text(try at.get("", .{}), "default_branch");
    const path = try at.path("/archive/{s}.{s}", .{ try api.escape(ctx.alloc, ref), format });
    const dir = inv.arg(1) orelse ".";
    const name = try native.fileName(ctx, try fmt(ctx.alloc, "{s}-{s}.{s}", .{ at.repo.name, try std.mem.replaceOwned(u8, ctx.alloc, ref, "/", "-"), format }));
    try std.Io.Dir.cwd().createDirPath(ctx.io, dir);
    const target = try std.fs.path.join(ctx.alloc, &.{ dir, name });
    _ = try at.client.download(path, target, false);
    try ctx.out.print("{s}\n", .{target});
    return 0;
}

fn transfer(ctx: *Ctx, inv: *const Invocation) !u8 {
    const owner = try common.required(ctx, inv, "target-namespace");
    var at = try common.place(ctx, inv, inv.arg(0));
    if (!try ctx.confirm(try fmt(ctx.alloc, "Transfer {s} to {s}?", .{ try at.name(), owner }), inv.on("yes"))) return error.Canceled;
    _ = try at.send(.POST, "/transfer", .{}, .{ .new_owner = owner });
    return 0;
}

fn member(ctx: *Ctx, inv: *const Invocation) !u8 {
    const user = try api.escape(ctx.alloc, try common.required(ctx, inv, "username"));
    var at = try common.place(ctx, inv, null);
    const path = try at.path("/collaborators/{s}", .{user});
    if (eql(inv.path(), "repo members remove")) {
        _ = try at.client.call(.DELETE, path, .{});
    } else {
        const role = try common.choice(ctx, inv, "role", &.{ "developer", "reporter" });
        try at.client.sendNoContent(.PUT, path, .{ .permission = if (eql(role, "developer")) "write" else "read" });
    }
    return 0;
}

fn mirror(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (!eql(inv.get("direction") orelse "pull", "push")) return common.usage(ctx, "Forgejo cannot convert an existing repository to a pull mirror; use --direction push for an outbound mirror", .{});
    if (inv.given("enabled") and !inv.on("enabled")) return common.usage(ctx, "Forgejo cannot create a disabled push mirror", .{});
    const url = try common.required(ctx, inv, "url");
    const uri = std.Uri.parse(url) catch return common.usage(ctx, "expected an HTTPS or SSH repository URL", .{});
    const ssh = eql(uri.scheme, "ssh");
    if ((!ssh and !eql(uri.scheme, "https")) or uri.host == null or uri.host.?.isEmpty() or uri.path.isEmpty() or uri.password != null or (!ssh and uri.user != null) or uri.query != null or uri.fragment != null)
        return common.usage(ctx, "use an HTTPS or ssh:// repository URL without embedded credentials or query parameters", .{});
    var at = try common.place(ctx, inv, inv.arg(0));
    const made = try at.send(.POST, "/push_mirrors", .{}, .{ .remote_address = url, .sync_on_commit = true, .use_ssh = ssh });
    try ctx.out.print("Created push mirror {s} for {s}\n", .{ try common.clean(ctx, shape.text(made, "remote_name")), try at.name() });
    const key = shape.text(made, "public_key");
    if (key.len > 0) try ctx.out.print("{s}\n", .{try common.clean(ctx, key)});
    return 0;
}
