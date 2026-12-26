//! fj's organizations, with their labels, repositories and teams.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const common = @import("fj_common.zig");
const parts = @import("fj_parts.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const at = [_][]const u8{ "host", "remote" };
const paged = at ++ [_][]const u8{"page"};
const settings = at ++ [_][]const u8{ "full-name", "description", "email", "location", "website", "visibility", "admin-can-change-team-access" };
const team_settings = at ++ [_][]const u8{ "can-create-repos", "include-all-repos", "admin", "description", "read-permissions", "write-permissions" };

pub const answers = [_]Tool.Answer{
    .{ .path = "org list", .takes = &(paged ++ .{"only-member-of"}), .run = list },
    .{ .path = "org view", .takes = &at, .run = view },
    .{ .path = "org create", .takes = &settings, .run = create },
    .{ .path = "org edit", .takes = &settings, .run = edit },
    .{ .path = "org activity", .takes = &at, .run = activity },
    .{ .path = "org members", .takes = &paged, .run = members },
    .{ .path = "org visibility", .takes = &(at ++ .{"set"}), .run = visibility },
    .{ .path = "org label list", .takes = &at, .run = labelList },
    .{ .path = "org label add", .takes = &(at ++ .{ "description", "exclusive" }), .run = labelAdd },
    .{ .path = "org label edit", .takes = &(at ++ .{ "new-name", "color", "description", "exclusive", "archived" }), .run = labelEdit },
    .{ .path = "org label rm", .takes = &at, .run = labelRemove },
    .{ .path = "org repo list", .takes = &paged, .run = repoList },
    .{ .path = "org repo create", .takes = &.{ "host", "description", "private", "remote", "push", "ssh" }, .run = repoCreate },
    .{ .path = "org team list", .takes = &at, .run = teamList },
    .{ .path = "org team view", .takes = &(at ++ .{"list-permissions"}), .run = teamView },
    .{ .path = "org team create", .takes = &team_settings, .run = teamCreate },
    .{ .path = "org team edit", .takes = &(team_settings ++ .{"new-name"}), .run = teamEdit },
    .{ .path = "org team delete", .takes = &at, .run = teamDelete },
    .{ .path = "org team repo list", .takes = &paged, .run = teamRepoList },
    .{ .path = "org team repo add", .takes = &at, .run = teamRepoAdd },
    .{ .path = "org team repo rm", .takes = &at, .run = teamRepoRemove },
    .{ .path = "org team member list", .takes = &paged, .run = teamMemberList },
    .{ .path = "org team member add", .takes = &at, .run = teamMemberAdd },
    .{ .path = "org team member rm", .takes = &at, .run = teamMemberRemove },
};

pub const refusals = [_]Tool.Refusal{};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try parts.page(ctx, inv);
    const mine = inv.on("only-member-of");
    if (mine and inv.given("page")) return common.usage(ctx, "--only-member-of does not go with --page", .{});
    var client = try common.server(ctx, inv);
    const found = try parts.list(&client, if (mine) "/user/orgs" else try std.fmt.allocPrint(ctx.alloc, "/orgs?page={d}", .{page}));
    for (found.items) |o| try ctx.out.print("- {s}\n", .{try render.line(ctx, o, "name")});
    if (found.items.len == 0) try ctx.err.writeAll("No results.\n") else if (!mine) try pageOf(ctx.err, page, found.total);
    return 0;
}

fn pageOf(w: *std.Io.Writer, page: u32, total: u64) !void {
    try w.print("Page {d} of {d}\n", .{ page, parts.pages(total, 20) });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const name = inv.arg(0).?;
    const org = try client.getValue(try parts.path(ctx, "/orgs/{s}", .{name}));
    const seen = try client.raw(.GET, try parts.path(ctx, "/orgs/{s}/members?page=1&limit=1", .{name}), .{});
    const headcount = if (seen.ok()) parts.count(seen.head) orelse 0 else (try parts.list(&client, try parts.path(ctx, "/orgs/{s}/public_members?page=1&limit=1", .{name}))).total;
    const team_count = (try parts.list(&client, try parts.path(ctx, "/orgs/{s}/teams?page=1&limit=1", .{name}))).total;

    const w = ctx.out;
    const Visibility = enum { public, limited, private };
    const seen_by = std.meta.stringToEnum(Visibility, shape.text(org, "visibility")) orelse .private;
    try w.print("{s} - {s}\n", .{ try parts.named(ctx, org, "name"), switch (seen_by) {
        .public => "Public",
        .limited => "Limited",
        .private => "Private",
    } });
    try counted(w, headcount, "member");
    try w.writeAll(" - ");
    try counted(w, team_count, "team");
    try w.writeAll("\n\n");
    var first = true;
    for ([_][]const u8{ "website", "email", "location" }) |field| {
        const text = try render.line(ctx, org, field);
        if (text.len == 0) continue;
        try w.print("{s}{s}", .{ if (first) "" else " - ", text });
        first = false;
    }
    if (!first) try w.writeByte('\n');
    const description = shape.text(org, "description");
    if (description.len > 0) {
        try w.writeByte('\n');
        try render.quote(ctx, description);
        try w.writeAll("\n\n");
    }
    return 0;
}

fn counted(w: *std.Io.Writer, n: u64, comptime what: []const u8) !void {
    if (n == 1) try w.writeAll(" 1  " ++ what) else try w.print("{d} " ++ what ++ "s", .{n});
}

const Options = struct {
    username: ?[]const u8 = null,
    full_name: ?[]const u8,
    description: ?[]const u8,
    email: ?[]const u8,
    location: ?[]const u8,
    website: ?[]const u8,
    visibility: ?enum { private, limited, public },
    repo_admin_change_team_access: ?bool,
};

fn options(ctx: *Ctx, inv: *const Invocation) !Options {
    return .{
        .full_name = inv.get("full-name"),
        .description = inv.get("description"),
        .email = inv.get("email"),
        .location = inv.get("location"),
        .website = inv.get("website"),
        .visibility = try parts.choice(ctx, inv, @typeInfo(@FieldType(Options, "visibility")).optional.child, "visibility"),
        .repo_admin_change_team_access = try parts.boolean(ctx, inv, "admin-can-change-team-access"),
    };
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    var body = try options(ctx, inv);
    const name = inv.arg(0).?;
    body.username = name;
    if (nameProblem(name)) |why| return ctx.fail("an organization's name {s}; --full-name takes any text", .{why});
    var client = try common.server(ctx, inv);
    const org = try client.sendValue(.POST, "/orgs", body);
    const Visibility = enum { public, limited };
    const seen_by = if (std.meta.stringToEnum(Visibility, shape.text(org, "visibility"))) |v| @tagName(v) else "private";
    try ctx.out.print("created new {s} org {s}\n", .{ seen_by, try parts.named(ctx, org, "name") });
    return 0;
}

fn nameProblem(name: []const u8) ?[]const u8 {
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-_.", c) == null) return "takes only letters, digits, dashes, underscores and periods";
    if (name.len == 0 or !std.ascii.isAlphanumeric(name[0]) or !std.ascii.isAlphanumeric(name[name.len - 1])) return "starts and ends with a letter or digit";
    for (name[1..], name[0 .. name.len - 1]) |c, before| if (!std.ascii.isAlphanumeric(c) and !std.ascii.isAlphanumeric(before)) return "has no two punctuation marks in a row";
    return null;
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const body = try options(ctx, inv);
    var client = try common.server(ctx, inv);
    _ = try client.sendValue(.PATCH, try parts.path(ctx, "/orgs/{s}", .{inv.arg(0).?}), body);
    return 0;
}

fn activity(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    try parts.activities(ctx, (try parts.list(&client, try parts.path(ctx, "/orgs/{s}/activities/feeds", .{inv.arg(0).?}))).items);
    return 0;
}

fn isMember(ctx: *Ctx, client: *api.Client, org: []const u8, user: []const u8) !bool {
    return membership(client, try parts.path(ctx, "/orgs/{s}/members/{s}", .{ org, user }));
}

fn membership(client: *api.Client, path: []const u8) !bool {
    const response = try client.raw(.GET, path, .{});
    if (response.status == 404) return false;
    if (!response.ok()) return client.failStatus(.GET, path, response);
    return true;
}

fn members(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try parts.page(ctx, inv);
    const org = inv.arg(0).?;
    var client = try common.server(ctx, inv);
    const which = if (try isMember(ctx, &client, org, try parts.me(ctx, &client))) "members" else "public_members";
    const found = try parts.list(&client, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/{s}?page={d}", .{ try api.escape(ctx.alloc, org), which, page }));
    try people(ctx, found.items);
    if (found.items.len == 0) try ctx.out.writeAll("No results.\n") else try pageOf(ctx.out, page, found.total);
    return 0;
}

fn people(ctx: *Ctx, users: []const json.Value) !void {
    for (users) |u| try ctx.out.print("- {s}\n", .{try parts.named(ctx, u, "login")});
}

/// fj 0.7.0 hides the membership for `--set public` too, while saying it is
/// public now; this one makes it public.
fn visibility(ctx: *Ctx, inv: *const Invocation) !u8 {
    const wanted = try parts.choice(ctx, inv, enum { private, public }, "set");
    const org = inv.arg(0).?;
    var client = try common.server(ctx, inv);
    const user = try parts.me(ctx, &client);
    if (!try isMember(ctx, &client, org, user)) {
        try ctx.out.print("You are not a member of {s}\n", .{org});
        return 0;
    }
    const public = try parts.path(ctx, "/orgs/{s}/public_members/{s}", .{ org, user });
    if (wanted) |w| {
        _ = try client.call(if (w == .public) .PUT else .DELETE, public, .{});
        try ctx.out.print("You are now a {t} member of {s}\n", .{ w, org });
        return 0;
    }
    const is = if (try membership(&client, public)) "public" else "private";
    try ctx.out.print("You are a {s} member of {s}\n", .{ is, org });
    return 0;
}

fn labels(ctx: *Ctx, client: *api.Client, org: []const u8) ![]const json.Value {
    return client.listValues(try parts.path(ctx, "/orgs/{s}/labels", .{org}), std.math.maxInt(u32), null);
}

fn labelNamed(ctx: *Ctx, client: *api.Client, org: []const u8, name: []const u8) !json.Value {
    for (try labels(ctx, client, org)) |l| if (std.mem.eql(u8, shape.text(l, "name"), name)) return l;
    return ctx.fail("label not found", .{});
}

fn labelPath(ctx: *Ctx, org: []const u8, label: json.Value) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels/{d}", .{ try api.escape(ctx.alloc, org), shape.int(label, "id") });
}

fn labelList(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    for (try labels(ctx, &client, inv.arg(0).?)) |l| try ctx.out.print("{s}\n", .{try render.line(ctx, l, "name")});
    return 0;
}

fn withoutHash(color: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, color, "#")) color[1..] else color;
}

fn labelAdd(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const made = try client.sendValue(.POST, try parts.path(ctx, "/orgs/{s}/labels", .{inv.arg(0).?}), .{
        .name = inv.arg(1).?,
        .color = withoutHash(inv.arg(2).?),
        .description = inv.get("description"),
        .exclusive = inv.on("exclusive"),
        .is_archived = false,
    });
    try ctx.out.print("Created new label {s}\n", .{try parts.label(ctx, made)});
    return 0;
}

fn labelEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const archived = try parts.boolean(ctx, inv, "archived");
    var client = try common.server(ctx, inv);
    const org = inv.arg(0).?;
    const old = try labelNamed(ctx, &client, org, inv.arg(1).?);
    const new = try client.sendValue(.PATCH, try labelPath(ctx, org, old), .{
        .name = inv.get("new-name"),
        .color = if (inv.get("color")) |c| withoutHash(c) else null,
        .description = inv.get("description"),
        .exclusive = if (inv.given("exclusive")) inv.on("exclusive") else if (inv.get("new-name") != null and std.mem.indexOfScalar(u8, inv.get("new-name").?, '/') == null) @as(?bool, false) else null,
        .is_archived = archived,
    });
    try ctx.out.print("Changed label {s} to {s}\n", .{ try parts.label(ctx, old), try parts.label(ctx, new) });
    return 0;
}

fn labelRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const org = inv.arg(0).?;
    const label = try labelNamed(ctx, &client, org, inv.arg(1).?);
    _ = try client.call(.DELETE, try labelPath(ctx, org, label), .{});
    try ctx.out.print("Removed label {s}\n", .{try parts.label(ctx, label)});
    return 0;
}

fn repoList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try parts.page(ctx, inv);
    var client = try common.server(ctx, inv);
    const found = try parts.list(&client, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/repos?page={d}", .{ try api.escape(ctx.alloc, inv.arg(0).?), page }));
    try parts.repositories(ctx, found.items);
    if (found.items.len == 0) try ctx.out.writeAll("No results.\n") else try pageOf(ctx.out, page, found.total);
    return 0;
}

fn repoCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const push = inv.on("push");
    const ssh = if (inv.given("ssh")) (inv.get("ssh").?.len == 0 or (try parts.boolean(ctx, inv, "ssh")).?) else null;
    var elsewhere = inv.*;
    var names: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    var remote: ?[]const u8 = if (push) "origin" else null;
    for (inv.names, inv.values, 0..) |name, value, i| {
        if (i >= inv.local_start and std.mem.eql(u8, name, "remote")) {
            remote = value;
            continue;
        }
        try names.append(ctx.alloc, name);
        try values.append(ctx.alloc, value);
    }
    elsewhere.names = names.items;
    elsewhere.values = values.items;
    var client = try common.server(ctx, &elsewhere);
    if (remote) |name| {
        if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return ctx.fail("--remote and --push work inside a git repository", .{});
        for (try git.remotes(ctx)) |r| if (std.mem.eql(u8, r.name, name)) return ctx.fail("a remote named \"{s}\" already exists", .{name});
    }
    const made = try client.sendValue(.POST, try parts.path(ctx, "/orgs/{s}/repos", .{inv.arg(0).?}), .{
        .name = inv.arg(1).?,
        .description = inv.get("description"),
        .private = inv.on("private"),
        .auto_init = false,
        .default_branch = "main",
        .readme = "",
        .template = false,
        .trust_model = "default",
    });
    try ctx.out.print("created new repo at {s}\n", .{try render.line(ctx, made, "html_url")});
    const name = remote orelse return 0;
    const url = shape.text(made, if (ssh orelse (client.host.git_protocol == .ssh)) "ssh_url" else "clone_url");
    if (url.len == 0) return ctx.fail("the server gave no clone URL for the new repository", .{});
    try git.run(ctx, &.{ "remote", "add", "--", name, url });
    if (!push) return 0;
    const branch = try git.currentBranch(ctx) orelse return ctx.fail("HEAD is not on a branch, so there is nothing to push", .{});
    try git.run(ctx, &.{ "push", "--quiet", "--set-upstream", "--", name, branch });
    return 0;
}

fn teams(ctx: *Ctx, client: *api.Client, org: []const u8) ![]json.Value {
    return client.listValues(try parts.path(ctx, "/orgs/{s}/teams", .{org}), std.math.maxInt(u32), null);
}

fn teamNamed(ctx: *Ctx, client: *api.Client, org: []const u8, name: []const u8) !json.Value {
    for (try teams(ctx, client, org)) |t| if (std.mem.eql(u8, shape.text(t, "name"), name)) return t;
    return ctx.fail("Unknown team {s}", .{name});
}

const Permission = enum { owner, admin, write, read, none };

fn permission(team: json.Value) Permission {
    return std.meta.stringToEnum(Permission, shape.text(team, "permission")) orelse .none;
}

fn teamList(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const found = try teams(ctx, &client, inv.arg(0).?);
    std.mem.sort(json.Value, found, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return @backingInt(permission(a)) < @backingInt(permission(b));
        }
    }.before);
    for (found) |t| try ctx.out.print("- {s}\n", .{try render.line(ctx, t, "name")});
    return 0;
}

const units = [_][2][]const u8{
    .{ "repo.actions", "CI" },
    .{ "repo.code", "Code" },
    .{ "repo.ext_issues", "External Issues" },
    .{ "repo.ext_wiki", "External Wikis" },
    .{ "repo.issues", "Issues" },
    .{ "repo.packages", "Packages" },
    .{ "repo.projects", "Projects" },
    .{ "repo.pulls", "Pull Requests" },
    .{ "repo.releases", "Releases" },
    .{ "repo.wiki", "Wikis" },
};

fn teamView(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const org = inv.arg(0).?;
    const team = try teamNamed(ctx, &client, org, inv.arg(1).?);
    const w = ctx.out;
    try w.print("{s} in org {s} {s}\n", .{ inv.arg(1).?, org, if (permission(team) == .admin) "\u{2014} Admin" else "" });
    const description = shape.text(team, "description");
    if (description.len > 0) {
        try w.writeByte('\n');
        try render.quote(ctx, description);
        try w.writeByte('\n');
    }
    if (!inv.on("list-permissions")) return 0;
    try w.writeByte('\n');
    // fj 0.7.0 heads the units a team can only read "Read/Write:" as well.
    for ([_][]const []const u8{ &.{"read"}, &.{ "write", "admin", "owner" } }) |levels| {
        var any = false;
        for (units) |unit| {
            const map = shape.at(team, "units_map");
            const level = if (map == .object) map.object.get(unit[0]) orelse .null else .null;
            if (level != .string or !surface.contains(levels, level.string)) continue;
            if (!any) try w.writeAll("Read/Write:\n");
            any = true;
            try w.print("- {s}\n", .{unit[1]});
        }
        if (any) try w.writeByte('\n');
    }
    return 0;
}

/// `code,issues` or `all` as the API's map from unit to permission.
fn unitMap(ctx: *Ctx, inv: *const Invocation) !json.Value {
    var map: json.ObjectMap = .empty;
    for ([_][]const u8{ "read", "write" }) |level| {
        const wanted = inv.get(try std.fmt.allocPrint(ctx.alloc, "{s}-permissions", .{level})) orelse continue;
        if (std.mem.eql(u8, std.mem.trim(u8, wanted, " "), "all")) {
            for (units) |unit| try map.put(ctx.alloc, unit[0], .{ .string = level });
            continue;
        }
        var each = std.mem.splitScalar(u8, wanted, ',');
        while (each.next()) |unit| {
            try map.put(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "repo.{s}", .{unit}), .{ .string = level });
        }
    }
    return .{ .object = map };
}

fn teamCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const map = try unitMap(ctx, inv);
    var client = try common.server(ctx, inv);
    const admin = inv.on("admin");
    const made = try client.sendValue(.POST, try parts.path(ctx, "/orgs/{s}/teams", .{inv.arg(0).?}), .{
        .name = inv.arg(1).?,
        .description = inv.get("description"),
        .can_create_org_repo = inv.on("can-create-repos"),
        .includes_all_repositories = inv.on("include-all-repos"),
        .permission = if (admin) @as(?[]const u8, "admin") else null,
        .units_map = map,
    });
    try ctx.out.print("created new {s} team {s} in org {s}\n", .{ if (admin) "admin" else "", try render.line(ctx, made, "name"), try render.line(ctx, made, "organization.name") });
    return 0;
}

fn teamPath(ctx: *Ctx, team: json.Value, comptime rest: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "/teams/{d}{s}", .{ shape.int(team, "id"), try parts.path(ctx, rest, args) });
}

fn teamEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const creates = try parts.boolean(ctx, inv, "can-create-repos");
    const everything = try parts.boolean(ctx, inv, "include-all-repos");
    const admin = try parts.boolean(ctx, inv, "admin");
    const map = try unitMap(ctx, inv);
    var client = try common.server(ctx, inv);
    const team = try teamNamed(ctx, &client, inv.arg(0).?, inv.arg(1).?);
    var level: ?[]const u8 = if (admin orelse false) "admin" else if (admin != null and permission(team) == .admin) "write" else null;
    var policy = map;
    if (everything != null and level == null) {
        const current = try client.getValue(try teamPath(ctx, team, "", .{}));
        const access = shape.text(current, "permission");
        if (!surface.contains(&.{ "read", "write", "admin", "none" }, access)) return ctx.fail("cannot preserve the team's permission", .{});
        level = access;
        if (map.object.count() == 0 and !std.mem.eql(u8, access, "admin")) {
            policy = shape.at(current, "units_map");
            if (policy != .object) return ctx.fail("cannot preserve team unit permissions", .{});
        }
    }
    if (map.object.count() != 0 and (if (level) |access| std.mem.eql(u8, access, "admin") else permission(team) == .admin))
        return common.usage(ctx, "unit permissions cannot restrict an admin team; specify --admin false to demote it", .{});
    _ = try client.sendValue(.PATCH, try teamPath(ctx, team, "", .{}), .{
        .name = inv.get("new-name") orelse inv.arg(1).?,
        .description = inv.get("description"),
        .can_create_org_repo = creates,
        .includes_all_repositories = everything,
        .permission = level,
        .units_map = policy,
    });
    return 0;
}

fn teamDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const org = inv.arg(0).?;
    const name = inv.arg(1).?;
    if (!try parts.agreed(ctx, "Are you sure you want to delete {s}/{s}?", .{ org, name })) {
        try ctx.out.writeAll("Team not deleted.\n");
        return 0;
    }
    _ = try client.call(.DELETE, try teamPath(ctx, try teamNamed(ctx, &client, org, name), "", .{}), .{});
    try ctx.out.writeAll("Team deleted.\n");
    return 0;
}

fn teamPage(ctx: *Ctx, inv: *const Invocation, comptime what: []const u8, show: *const fn (*Ctx, []const json.Value) anyerror!void) !u8 {
    const page = try parts.page(ctx, inv);
    var client = try common.server(ctx, inv);
    const team = try teamNamed(ctx, &client, inv.arg(0).?, inv.arg(1).?);
    const found = try parts.list(&client, try std.fmt.allocPrint(ctx.alloc, "/teams/{d}/" ++ what ++ "?page={d}&limit=20", .{ shape.int(team, "id"), page }));
    try show(ctx, found.items);
    if (found.items.len == 0) try ctx.err.writeAll("No results.\n") else try pageOf(ctx.err, page, found.total);
    return 0;
}

fn teamRepoList(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamPage(ctx, inv, "repos", parts.repositories);
}

fn teamMemberList(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamPage(ctx, inv, "members", people);
}

fn teamRepo(ctx: *Ctx, inv: *const Invocation, method: api.Client.Method, comptime said: []const u8) !u8 {
    var client = try common.server(ctx, inv);
    const org = inv.arg(0).?;
    const team = try teamNamed(ctx, &client, org, inv.arg(1).?);
    _ = try client.call(method, try teamPath(ctx, team, "/repos/{s}/{s}", .{ org, inv.arg(2).? }), .{});
    try ctx.out.print(said ++ " team {s}\n", .{ org, inv.arg(2).?, inv.arg(1).? });
    return 0;
}

fn teamRepoAdd(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamRepo(ctx, inv, .PUT, "Added {s}/{s} to");
}

fn teamRepoRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamRepo(ctx, inv, .DELETE, "Removed {s}/{s} from");
}

fn teamMember(ctx: *Ctx, inv: *const Invocation, method: api.Client.Method, comptime said: []const u8) !u8 {
    var client = try common.server(ctx, inv);
    const team = try teamNamed(ctx, &client, inv.arg(0).?, inv.arg(1).?);
    _ = try client.call(method, try teamPath(ctx, team, "/members/{s}", .{inv.arg(2).?}), .{});
    try ctx.out.print(said ++ " team {s}\n", .{ inv.arg(2).?, inv.arg(1).? });
    return 0;
}

fn teamMemberAdd(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamMember(ctx, inv, .PUT, "Added {s} to");
}

fn teamMemberRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    return teamMember(ctx, inv, .DELETE, "Removed {s} from");
}

test nameProblem {
    for ([_][]const u8{ "a", "a-b", "a.b_c", "9x" }) |name| try std.testing.expectEqual(null, nameProblem(name));
    for ([_][]const u8{ "", "-a", "a-", "a--b", "a b", "é" }) |name| try std.testing.expect(nameProblem(name) != null);
}
