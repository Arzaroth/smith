//! gt's organizations and teams.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const accounts = @import("gt_accounts.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const org_fields = [_][]const u8{ "description", "full-name", "location", "repo-admins-can-change-team-access", "visibility", "website" };
const team_fields = [_][]const u8{ "all-repositories", "can-create-repo", "description", "name", "permission", "unit" };

pub const answers = [_]Tool.Answer{
    .{ .path = "org view", .takes = &accounts.item_flags, .run = orgView },
    .{ .path = "org create", .takes = &(accounts.item_flags ++ org_fields), .run = orgCreate },
    .{ .path = "org edit", .takes = &(accounts.item_flags ++ org_fields), .run = orgEdit },
    .{ .path = "org delete", .takes = &accounts.delete_flags, .run = orgDelete },
    .{ .path = "org member list", .takes = &(common.page_flags ++ [_][]const u8{"public"}), .run = memberList },
    .{ .path = "org member publicize", .takes = &accounts.login_flags, .run = memberPublicize },
    .{ .path = "org member conceal", .takes = &accounts.login_flags, .run = memberConceal },
    .{ .path = "org member remove", .takes = &accounts.delete_flags, .run = memberRemove },
    .{ .path = "team list", .takes = &common.page_flags, .run = teamList },
    .{ .path = "team view", .takes = &accounts.item_flags, .run = teamView },
    .{ .path = "team create", .takes = &(accounts.item_flags ++ team_fields), .run = teamCreate },
    .{ .path = "team edit", .takes = &(accounts.item_flags ++ team_fields ++ [_][]const u8{"unit-replace"}), .run = teamEdit },
    .{ .path = "team delete", .takes = &(accounts.delete_flags ++ [_][]const u8{"force"}), .run = teamDelete },
    .{ .path = "team member list", .takes = &common.page_flags, .run = teamMemberList },
    .{ .path = "team member add", .takes = &accounts.login_flags, .run = teamMemberAdd },
    .{ .path = "team member remove", .takes = &accounts.delete_flags, .run = teamMemberRemove },
    .{ .path = "team repo list", .takes = &common.page_flags, .run = teamRepoList },
    .{ .path = "team repo add", .takes = &accounts.login_flags, .run = teamRepoAdd },
    .{ .path = "team repo remove", .takes = &accounts.delete_flags, .run = teamRepoRemove },
};

pub const refusals = [_]Tool.Refusal{};

const member_fields = shape.sorted(&.{
    .{ .name = "full_name" },
    .{ .name = "id", .as = .int },
    .{ .name = "username", .from = "login" },
    .{ .name = "visibility", .from = "gt_visibility", .as = .text_or_null },
});

/// `gt_org` is the name the team was found under: lists leave it out.
const team_shape = shape.sorted(&.{
    .{ .name = "access", .as = .{ .with = effectiveAccess } },
    .{ .name = "all_repositories", .from = "includes_all_repositories", .as = .boolean },
    .{ .name = "can_create_repo", .from = "can_create_org_repo", .as = .boolean },
    .{ .name = "description" },
    .{ .name = "id", .as = .int },
    .{ .name = "name" },
    .{ .name = "organization", .from = "gt_org" },
    .{ .name = "permission" },
    .{ .name = "units", .as = .{ .with = sortedUnits } },
});

fn orgPath(ctx: *Ctx, org: []const u8, comptime suffix: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "/orgs/{s}" ++ suffix, .{try api.escape(ctx.alloc, org)} ++ args);
}

fn orgView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    var client = try target.server(ctx, inv);
    return p.one(try client.getValue(try orgPath(ctx, inv.arg(0).?, "", .{})), shapes.organization_fields);
}

pub const NewOrg = struct {
    username: []const u8,
    full_name: ?[]const u8,
    description: ?[]const u8,
    website: ?[]const u8,
    location: ?[]const u8,
    visibility: []const u8,
    repo_admin_change_team_access: bool,

    pub fn init(ctx: *Ctx, inv: *const Invocation, name: []const u8) !NewOrg {
        return .{
            .username = name,
            .full_name = accounts.filled(inv, "full-name"),
            .description = accounts.filled(inv, "description"),
            .website = accounts.filled(inv, "website"),
            .location = accounts.filled(inv, "location"),
            .visibility = try visibility(ctx, inv),
            .repo_admin_change_team_access = inv.on("repo-admins-can-change-team-access"),
        };
    }

    /// Creates it at `path` and prints its page.
    pub fn create(org: NewOrg, ctx: *Ctx, inv: *const Invocation, client: *api.Client, p: *const common.Printer, path: []const u8, for_user: bool) !u8 {
        var made = try client.sendValue(.POST, path, org);
        // The admins' endpoint drops this.
        if (for_user and org.repo_admin_change_team_access and !shape.on(made, "repo_admin_change_team_access")) {
            errdefer ctx.err.print("organization {s} was created, but its repositories' admins cannot change team access\n", .{org.username}) catch {};
            made = try client.sendValue(.PATCH, try orgPath(ctx, org.username, "", .{}), .{ .repo_admin_change_team_access = true });
        }
        try common.done(ctx, inv, "Created organization {s}", .{org.username});
        return accounts.created(p, made, shapes.organization_fields, try accounts.page(ctx, client, &.{org.username}));
    }
};

pub fn visibility(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    return common.choice(ctx, inv, "visibility", &.{ "public", "limited", "private" });
}

fn orgCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    const org = try NewOrg.init(ctx, inv, std.mem.trim(u8, inv.arg(0).?, " \t\r\n"));
    var client = try target.server(ctx, inv);
    return org.create(ctx, inv, &client, &p, "/orgs", false);
}

fn orgEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    const name = std.mem.trim(u8, inv.arg(0).?, " \t\r\n");
    const by_admins = "repo-admins-can-change-team-access";
    const Edit = struct { full_name: ?[]const u8, description: ?[]const u8, website: ?[]const u8, location: ?[]const u8, visibility: ?[]const u8, repo_admin_change_team_access: ?bool };
    const edit: Edit = .{
        .full_name = inv.get("full-name"),
        .description = inv.get("description"),
        .website = inv.get("website"),
        .location = inv.get("location"),
        .visibility = if (inv.given("visibility")) try visibility(ctx, inv) else null,
        .repo_admin_change_team_access = if (inv.given(by_admins)) inv.on(by_admins) else null,
    };
    for (org_fields) |f| {
        if (inv.given(f)) break;
    } else return common.usage(ctx, "nothing to edit: pass one of --{s}", .{comptime joinFlags(&org_fields)});
    var client = try target.server(ctx, inv);
    const org = try client.sendValue(.PATCH, try orgPath(ctx, name, "", .{}), edit);
    try common.done(ctx, inv, "Edited organization {s}", .{name});
    return accounts.changed(&p, org, shapes.organization_fields);
}

fn joinFlags(comptime names: []const []const u8) []const u8 {
    comptime {
        var all: []const u8 = names[0];
        for (names[1..]) |n| all = all ++ ", --" ++ n;
        return all;
    }
}

fn orgDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    try accounts.named(ctx, inv, &.{"organization name"});
    var client = try target.server(ctx, inv);
    const path = try orgPath(ctx, std.mem.trim(u8, inv.arg(0).?, " \t\r\n"), "", .{});
    const built = try shape.build(ctx.alloc, shapes.organization_fields, try client.getValue(path), &.{"name"});
    const name = built.get("name").?.string;
    if (!std.ascii.eqlIgnoreCase(name, std.mem.trim(u8, inv.arg(0).?, " \t\r\n"))) return ctx.fail("unexpected organization name", .{});
    const list = try client.getValue(try orgPath(ctx, name, "/repos?limit=1", .{}));
    if (list != .array) return ctx.fail("cannot verify the repositories of {s}", .{name});
    if (list.array.items.len > 0) return ctx.fail("organization {s} still owns repositories; transfer or delete them first", .{name});
    try accounts.confirmTyped(ctx, inv, name, "Delete organization {s} and its teams?", .{name});
    _ = try client.call(.DELETE, path, .{});
    try common.done(ctx, inv, "Deleted organization {s}", .{name});
    return 0;
}

/// Admins get every member from the public list too, so for them each
/// membership is looked up.
const PublicOnly = struct {
    client: *api.Client,
    org: []const u8,
    admin: bool,

    pub fn keep(f: PublicOnly, member: json.Value) !bool {
        return !f.admin or try f.public(shape.text(member, "login"));
    }

    fn public(f: PublicOnly, user: []const u8) !bool {
        return isPublic(f.client, f.org, user);
    }
};

fn isPublic(client: *api.Client, org: []const u8, user: []const u8) !bool {
    const ctx = client.ctx;
    return accounts.exists(client, try orgPath(ctx, org, "/public_members/{s}", .{try api.escape(ctx.alloc, user)}));
}

fn memberList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    const org = inv.arg(0).?;
    var client = try target.server(ctx, inv);
    const told = p.out == null or p.wants("visibility");
    const only = inv.on("public");
    const admin = (told or only) and shape.on(try client.getValue("/user"), "is_admin");
    const everyone = try orgPath(ctx, org, "/members", .{});
    const publics = try orgPath(ctx, org, "/public_members", .{});
    const found = if (only) try p.fetch(&client, publics, PublicOnly{ .client = &client, .org = org, .admin = admin }) else try p.fetch(&client, everyone, null);
    const members = try ctx.alloc.dupe(json.Value, found);
    if (told and members.len > 0) {
        const listed: []const json.Value = if (only or admin) &.{} else try client.listValues(publics, std.math.maxInt(u32), null);
        for (members) |*m| {
            const user = shape.text(m.*, "login");
            const shown = only or (if (admin) try isPublic(&client, org, user) else for (listed) |l| {
                if (shape.int(l, "id") == shape.int(m.*, "id")) break true;
            } else false);
            try m.object.put(ctx.alloc, "gt_visibility", shapes.string(if (shown) "public" else "concealed"));
        }
    }
    return p.list(members, member_fields, &.{ "username", "full_name", "visibility" });
}

/// Asked about someone else by an outsider, Forgejo redirects to the public
/// members, whose answer says nothing about a concealed membership.
fn isMember(ctx: *Ctx, client: *api.Client, org: []const u8, user: []const u8) !bool {
    const me = try target.me(ctx, client);
    const mine = try orgPath(ctx, org, "/members/{s}", .{try api.escape(ctx.alloc, me)});
    if (!std.ascii.eqlIgnoreCase(me, user) and !try accounts.exists(client, mine) and !shape.on(try client.getValue("/user"), "is_admin")) {
        _ = try client.getValue(try orgPath(ctx, org, "", .{}));
        return ctx.fail("only members of {s} can check its memberships", .{org});
    }
    if (try accounts.exists(client, try orgPath(ctx, org, "/members/{s}", .{try api.escape(ctx.alloc, user)}))) return true;
    _ = try client.getValue(try orgPath(ctx, org, "", .{}));
    _ = try client.getValue(try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{try api.escape(ctx.alloc, user)}));
    return false;
}

fn memberPublicize(ctx: *Ctx, inv: *const Invocation) !u8 {
    return memberVisibility(ctx, inv, true);
}

fn memberConceal(ctx: *Ctx, inv: *const Invocation) !u8 {
    return memberVisibility(ctx, inv, false);
}

fn memberVisibility(ctx: *Ctx, inv: *const Invocation, public: bool) !u8 {
    try accounts.named(ctx, inv, &.{ "organization name", "username" });
    const org = inv.arg(0).?;
    const user = inv.arg(1).?;
    const word = if (public) "public" else "concealed";
    var client = try target.server(ctx, inv);
    if (!try isMember(ctx, &client, org, user)) return ctx.fail("{s} is not a member of {s}", .{ user, org });
    if (try isPublic(&client, org, user) == public) {
        try common.warn(ctx, "{s}'s membership of {s} is already {s}", .{ user, org, word });
        return 0;
    }
    const path = try orgPath(ctx, org, "/public_members/{s}", .{try api.escape(ctx.alloc, user)});
    _ = try client.call(if (public) .PUT else .DELETE, path, .{});
    try common.done(ctx, inv, "{s}'s membership of {s} is now {s}", .{ user, org, word });
    return 0;
}

fn memberRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    try accounts.named(ctx, inv, &.{ "organization name", "username" });
    const org = inv.arg(0).?;
    const user = inv.arg(1).?;
    var client = try target.server(ctx, inv);
    if (!try isMember(ctx, &client, org, user)) {
        try common.warn(ctx, "{s} is not a member of {s}", .{ user, org });
        return 0;
    }
    try common.confirm(ctx, inv, "Remove {s} from organization {s} and its teams?", .{ user, org });
    _ = try client.call(.DELETE, try orgPath(ctx, org, "/members/{s}", .{try api.escape(ctx.alloc, user)}), .{});
    try common.done(ctx, inv, "Removed {s} from organization {s}", .{ user, org });
    return 0;
}

const units = [_][]const u8{ "repo.code", "repo.issues", "repo.pulls", "repo.releases", "repo.wiki", "repo.projects", "repo.packages", "repo.actions" };
/// Trackers and wikis elsewhere: there is nothing to write.
const external_units = [_][]const u8{ "repo.ext_issues", "repo.ext_wiki" };
const levels = [_][]const u8{ "none", "read", "write" };

fn unitLevels(unit: []const u8) []const []const u8 {
    return if (surface.contains(&units, unit)) &levels else if (surface.contains(&external_units, unit)) levels[0..2] else &.{};
}

fn unitPolicy(alloc: Allocator, level: []const u8) !json.ObjectMap {
    var policy: json.ObjectMap = .empty;
    for (units) |u| try policy.put(alloc, u, shapes.string(level));
    for (external_units) |u| try policy.put(alloc, u, shapes.string("read"));
    return policy;
}

fn manages(permission: []const u8) bool {
    return std.mem.eql(u8, permission, "owner") or std.mem.eql(u8, permission, "admin");
}

/// A team's own permission is the least each unit gets.
fn unitLevel(team: json.Value, unit: []const u8) usize {
    var level: usize = 0;
    const map = shape.at(team, "units_map");
    const own = if (map == .object) map.object.get(unit) orelse .null else .null;
    for ([_][]const u8{ if (own == .string) own.string else "", shape.text(team, "permission") }) |have| {
        for (levels, 0..) |l, i| if (std.mem.eql(u8, l, have)) {
            level = @max(level, i);
        };
    }
    return level;
}

fn effectiveAccess(alloc: Allocator, team: json.Value) Allocator.Error!json.Value {
    const permission = shape.text(team, "permission");
    if (manages(permission)) return shapes.string(permission);
    var granted: std.ArrayList([]const u8) = .empty;
    var level: usize = 0;
    for (units) |u| {
        const l = unitLevel(team, u);
        if (l == 0) continue;
        if (level != 0 and l != level) return shapes.string("custom");
        level = l;
        try granted.append(alloc, u["repo.".len..]);
    }
    if (level == 0 or granted.items.len == units.len) return shapes.string(levels[level]);
    return shapes.string(try std.fmt.allocPrint(alloc, "{s} ({s})", .{ levels[level], try std.mem.join(alloc, ", ", granted.items) }));
}

fn sortedUnits(alloc: Allocator, team: json.Value) Allocator.Error!json.Value {
    const map = shape.at(team, "units_map");
    return if (map == .object) Tool.sortKeys(alloc, map) else .{ .object = .empty };
}

fn access(ctx: *Ctx, team: json.Value) ![]const u8 {
    return (try effectiveAccess(ctx.alloc, team)).string;
}

fn slug(ctx: *Ctx, team: json.Value) ![]const u8 {
    const org = shape.text(team, "gt_org");
    const name = shape.text(team, "name");
    return if (org.len == 0) name else std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ org, name });
}

fn teamPage(ctx: *Ctx, client: *const api.Client, team: json.Value) ![]const u8 {
    return accounts.page(ctx, client, &.{ "org", shape.text(team, "gt_org"), "teams", try std.ascii.allocLowerString(ctx.alloc, shape.text(team, "name")) });
}

fn within(ctx: *Ctx, team: json.Value, org: []const u8) !json.Value {
    var t = team;
    if (t == .object) try t.object.put(ctx.alloc, "gt_org", shapes.string(org));
    return t;
}

const Ref = struct {
    org: []const u8 = "",
    name: []const u8 = "",
    id: i64 = 0,

    fn number(raw: []const u8) ?i64 {
        for (raw) |c| if (!std.ascii.isDigit(c)) return null;
        const id = std.fmt.parseInt(i64, raw, 10) catch return null;
        return if (id > 0) id else null;
    }

    /// `ORG/TEAM`, the team by name or ID, or a team's ID alone.
    fn parse(ctx: *Ctx, given: []const u8) !Ref {
        const raw = std.mem.trim(u8, given, " \t\r\n");
        if (std.mem.indexOfScalar(u8, raw, '/')) |i| {
            const name = raw[i + 1 ..];
            if (i > 0 and name.len > 0 and std.mem.indexOfScalar(u8, name, '/') == null) return .{ .org = raw[0..i], .name = name };
        } else if (number(if (std.mem.startsWith(u8, raw, "#")) raw[1..] else raw)) |id| return .{ .id = id };
        return common.usage(ctx, "invalid team \"{s}\": use ORG/TEAM or a team ID", .{raw});
    }

    fn find(ref: Ref, ctx: *Ctx, client: *api.Client) !json.Value {
        if (ref.org.len == 0) {
            const team = try byId(ctx, client, ref.id);
            const org = shape.at(team, "organization");
            return within(ctx, team, if (org == .object) (try shapes.organizationName(ctx.alloc, org)).string else "");
        }
        const id = number(ref.name);
        const all = try client.listValues(try orgPath(ctx, ref.org, "/teams/search{s}{s}", .{ if (id == null) "?q=" else "", if (id == null) try api.escape(ctx.alloc, ref.name) else "" }), std.math.maxInt(u32), "data");
        if (id) |n| for (all) |t| if (shape.int(t, "id") == n) {
            for (all) |other| if (shape.int(other, "id") != n and std.mem.eql(u8, shape.text(other, "name"), ref.name))
                return common.usage(ctx, "ambiguous team {s}/{s}: use a team ID alone", .{ ref.org, ref.name });
            return within(ctx, t, ref.org);
        };
        for (all) |t| if (std.mem.eql(u8, shape.text(t, "name"), ref.name)) return within(ctx, t, ref.org);
        for (all) |t| if (std.ascii.eqlIgnoreCase(shape.text(t, "name"), ref.name)) return within(ctx, t, ref.org);
        return ctx.fail("{s} has no team \"{s}\"", .{ ref.org, ref.name });
    }
};

fn byId(_: *Ctx, client: *api.Client, id: i64) !json.Value {
    return client.getValue(try std.fmt.allocPrint(client.ctx.alloc, "/teams/{d}", .{id}));
}

const Found = struct {
    client: api.Client,
    team: json.Value,
    slug: []const u8,
    id: i64,

    fn path(f: *const Found, ctx: *Ctx, comptime suffix: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(ctx.alloc, "/teams/{d}" ++ suffix, .{f.id} ++ args);
    }

    fn owners(f: *const Found) bool {
        return std.mem.eql(u8, shape.text(f.team, "permission"), "owner");
    }
};

fn teamNamed(ctx: *Ctx, inv: *const Invocation) !Found {
    try accounts.named(ctx, inv, &.{ "team name", "user or repository" });
    const ref = try Ref.parse(ctx, inv.arg(0).?);
    var client = try target.server(ctx, inv);
    const team = try ref.find(ctx, &client);
    return .{ .client = client, .team = team, .slug = try slug(ctx, team), .id = shape.int(team, "id") };
}

fn teamList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    const org = inv.arg(0).?;
    var client = try target.server(ctx, inv);
    const teams = try ctx.alloc.dupe(json.Value, try p.fetch(&client, try orgPath(ctx, org, "/teams", .{}), null));
    for (teams) |*t| t.* = try within(ctx, t.*, org);
    return p.list(teams, team_shape, &.{ "id", "name", "access" });
}

fn teamView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const f = try teamNamed(ctx, inv);
    return p.one(f.team, team_shape);
}

/// What `--unit` and `--permission` come to; null when units stay as they are.
fn policyAsked(ctx: *Ctx, inv: *const Invocation, permission: []const u8, whole: bool) !?json.ObjectMap {
    const given = inv.given("unit");
    var asked: json.ObjectMap = .empty;
    for (try common.listed(ctx, inv, "unit")) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return common.usage(ctx, "--unit takes UNIT=ACCESS, not \"{s}\"", .{pair});
        const allowed = unitLevels(pair[0..eq]);
        if (allowed.len == 0) return common.usage(ctx, "unknown unit \"{s}\"; the units are {s}", .{ pair[0..eq], try std.mem.join(ctx.alloc, ", ", &(units ++ external_units)) });
        if (!surface.contains(allowed, pair[eq + 1 ..])) return common.usage(ctx, "--unit {s} takes {s}, not \"{s}\"", .{ pair[0..eq], try std.mem.join(ctx.alloc, ", ", allowed), pair[eq + 1 ..] });
        try asked.put(ctx.alloc, pair[0..eq], shapes.string(pair[eq + 1 ..]));
    }
    if (given and asked.count() == 0) return common.usage(ctx, "--unit takes UNIT=ACCESS, such as repo.code=write", .{});
    const admin = std.mem.eql(u8, permission, "admin");
    if (given and admin) return common.usage(ctx, "--unit cannot restrict --permission admin", .{});
    if (admin or !(given or whole)) return null;
    var policy: json.ObjectMap = if (whole and permission.len > 0) try unitPolicy(ctx.alloc, permission) else .empty;
    for (asked.keys(), asked.values()) |k, v| try policy.put(ctx.alloc, k, v);
    return policy;
}

fn permissionOf(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    return common.choice(ctx, inv, "permission", &.{ "read", "write", "admin" });
}

fn teamCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{ "organization name", "team name" });
    const first = inv.arg(0).?;
    const slash = std.mem.indexOfScalar(u8, first, '/');
    const org = std.mem.trim(u8, first[0 .. slash orelse first.len], " \t\r\n");
    if (org.len == 0) return common.usage(ctx, "the organization name cannot be empty", .{});
    var name: ?[]const u8 = null;
    for ([_]?[]const u8{ if (slash) |i| first[i + 1 ..] else null, inv.arg(1), inv.get("name") }) |given| {
        if (given == null) continue;
        if (name != null) return common.usage(ctx, "name the team once: ORG/NAME, a second argument or --name", .{});
        name = given;
    }
    const permission = try permissionOf(ctx, inv);
    const policy = try policyAsked(ctx, inv, permission, inv.given("permission") or !inv.given("unit"));
    const title = try accounts.required(ctx, name, "--name", "Team name");
    const description = accounts.filled(inv, "description");
    if (title.len > 255 or description != null and description.?.len > 255) return ctx.fail("a team's name and description take up to 255 bytes", .{});
    var client = try target.server(ctx, inv);
    const team = try within(ctx, try client.sendValue(.POST, try orgPath(ctx, org, "/teams", .{}), .{
        .name = title,
        .description = description,
        .permission = permission,
        .can_create_org_repo = inv.on("can-create-repo"),
        .includes_all_repositories = inv.on("all-repositories"),
        .units_map = @as(?json.Value, if (policy) |u| .{ .object = u } else null),
    }), org);
    try common.done(ctx, inv, "Created team {s} (ID {d}) with {s} access", .{ try slug(ctx, team), shape.int(team, "id"), try access(ctx, team) });
    return accounts.created(&p, team, team_shape, try teamPage(ctx, &client, team));
}

const TeamEdit = struct {
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    permission: ?[]const u8 = null,
    can_create_org_repo: ?bool = null,
    includes_all_repositories: ?bool = null,
    units_map: ?json.Value = null,
};

fn teamEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"team name"});
    _ = try Ref.parse(ctx, inv.arg(0).?);
    if (inv.on("unit-replace") and !inv.given("unit")) return common.usage(ctx, "--unit-replace requires --unit", .{});
    const wanted = if (inv.given("permission")) try permissionOf(ctx, inv) else "";
    const policy = try policyAsked(ctx, inv, wanted, wanted.len > 0);
    if (inv.get("name")) |n| if (accounts.blank(n)) return common.usage(ctx, "the team name cannot be empty", .{});
    for (team_fields) |f| {
        if (inv.given(f)) break;
    } else return common.usage(ctx, "nothing to edit: pass one of --{s}", .{comptime joinFlags(&team_fields)});
    var edit: TeamEdit = .{
        .name = inv.get("name"),
        .description = inv.get("description"),
        .permission = if (wanted.len > 0) wanted else null,
        .can_create_org_repo = if (inv.given("can-create-repo")) inv.on("can-create-repo") else null,
        .includes_all_repositories = if (inv.given("all-repositories")) inv.on("all-repositories") else null,
        .units_map = if (policy) |u| .{ .object = u } else null,
    };
    for ([_]?[]const u8{ edit.name, edit.description }) |v| if (v != null and v.?.len > 255) return common.usage(ctx, "--name and --description take up to 255 bytes", .{});

    var f = try teamNamed(ctx, inv);
    if (f.owners()) {
        for ([_][]const u8{ "permission", "unit", "can-create-repo", "all-repositories" }) |flag| if (inv.given(flag)) return common.usage(ctx, "team {s} is the owners' team, whose access is fixed; drop --{s}", .{ f.slug, flag });
        if (edit.name) |n| if (!std.mem.eql(u8, n, shape.text(f.team, "name"))) return common.usage(ctx, "team {s} is the owners' team, which keeps its name", .{f.slug});
    }
    const replace = inv.on("unit-replace") or wanted.len > 0;
    if (policy != null and !replace and std.mem.eql(u8, shape.text(f.team, "permission"), "admin")) return common.usage(ctx, "team {s} administers its repositories, which --unit cannot restrict; pass --permission read or write, or --unit-replace", .{f.slug});

    const path = try f.path(ctx, "", .{});
    // Without a permission beside it, the API takes access to all repositories
    // for a change of permission too.
    const keeps_permission = edit.includes_all_repositories != null and wanted.len == 0;
    if (keeps_permission or (policy != null and !replace)) {
        const now = try byId(ctx, &f.client, f.id);
        const has = shape.text(now, "permission");
        if (keeps_permission and !std.mem.eql(u8, has, "none")) edit.permission = has;
        const current = shape.at(now, "units_map");
        const some = current == .object and current.object.count() > 0;
        if (policy == null) {
            edit.units_map = if (some) current else null;
        } else if (!replace) {
            var merged: json.ObjectMap = if (some) try current.object.clone(ctx.alloc) else if (std.mem.eql(u8, has, "read") or std.mem.eql(u8, has, "write")) try unitPolicy(ctx.alloc, has) else .empty;
            for (policy.?.keys(), policy.?.values()) |k, v| try merged.put(ctx.alloc, k, v);
            edit.units_map = .{ .object = merged };
        }
    }
    const team = try within(ctx, try f.client.sendValue(.PATCH, path, edit), shape.text(f.team, "gt_org"));
    const got = shape.text(team, "permission");
    if (wanted.len > 0 and got.len > 0 and std.mem.eql(u8, got, "admin") != std.mem.eql(u8, wanted, "admin")) {
        return ctx.fail("team {s} was edited, but the server left its access at {s}, not {s}", .{ f.slug, try access(ctx, team), wanted });
    }
    try common.done(ctx, inv, "Edited team {s} (ID {d})", .{ try slug(ctx, team), f.id });
    return accounts.changed(&p, team, team_shape);
}

fn teamDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var f = try teamNamed(ctx, inv);
    if (f.owners()) {
        if (!inv.on("force")) return common.usage(ctx, "team {s} is the owners' team, and deleting it takes away their access; pass --force to delete it", .{f.slug});
        try accounts.confirmTyped(ctx, inv, f.slug, "Delete the owners' team {s}?", .{f.slug});
    } else try common.confirm(ctx, inv, "Delete team {s} (ID {d})?", .{ f.slug, f.id });
    _ = try f.client.call(.DELETE, try f.path(ctx, "", .{}), .{});
    try common.done(ctx, inv, "Deleted team {s} (ID {d})", .{ f.slug, f.id });
    return 0;
}

fn teamMemberList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var f = try teamNamed(ctx, inv);
    return p.list(try p.fetch(&f.client, try f.path(ctx, "/members", .{}), null), member_fields, &.{ "username", "full_name" });
}

fn teamMemberAdd(ctx: *Ctx, inv: *const Invocation) !u8 {
    var f = try teamNamed(ctx, inv);
    return setMembers(ctx, inv, &f, inv.positionals[1..], true);
}

fn setMembers(ctx: *Ctx, inv: *const Invocation, f: *Found, users: []const []const u8, add: bool) !u8 {
    var batch = try common.Batch.init(ctx, inv, users.len);
    for (users) |user| try batch.add(user, setMember(ctx, inv, f, user, add));
    return batch.finish(&.{});
}

fn setMember(ctx: *Ctx, inv: *const Invocation, f: *Found, user: []const u8, add: bool) !json.Value {
    _ = try f.client.call(if (add) .PUT else .DELETE, try f.path(ctx, "/members/{s}", .{try api.escape(ctx.alloc, user)}), .{});
    try common.done(ctx, inv, "{s} {s} {s} team {s}", .{ if (add) "Added" else "Removed", user, if (add) "to" else "from", f.slug });
    return .null;
}

fn teamMemberRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    var f = try teamNamed(ctx, inv);
    var members: std.ArrayList([]const u8) = .empty;
    var code: u8 = 0;
    for (inv.positionals[1..]) |user| {
        const name = try api.escape(ctx.alloc, user);
        if (try accounts.exists(&f.client, try f.path(ctx, "/members/{s}", .{name}))) {
            try members.append(ctx.alloc, user);
        } else if (try accounts.exists(&f.client, try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{name}))) {
            try common.warn(ctx, "{s} is not a member of team {s}", .{ user, f.slug });
        } else {
            try ctx.err.print("there is no user {s}\n", .{user});
            code = 1;
        }
    }
    if (members.items.len == 0) return code;
    try common.confirm(ctx, inv, "Remove {s} from team {s}?", .{ try accounts.joined(ctx, members.items), f.slug });
    return @max(code, try setMembers(ctx, inv, &f, members.items, false));
}

fn teamRepoList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var f = try teamNamed(ctx, inv);
    return p.list(try p.fetch(&f.client, try f.path(ctx, "/repos", .{}), null), shapes.repository_fields, &.{ "full_name", "description" });
}

/// The names of repositories of the team's organization, without the owner.
fn teamRepos(ctx: *Ctx, inv: *const Invocation, f: *const Found) ![]const []const u8 {
    const org = shape.text(f.team, "gt_org");
    var repos: std.ArrayList([]const u8) = .empty;
    for (inv.positionals[1..]) |given| {
        const raw = std.mem.trim(u8, given, " \t\r\n");
        const slash = std.mem.indexOfScalar(u8, raw, '/');
        const owner = if (slash) |i| raw[0..i] else org;
        const name = if (slash) |i| raw[i + 1 ..] else raw;
        if (owner.len == 0 or name.len == 0 or std.mem.indexOfScalar(u8, name, '/') != null) return common.usage(ctx, "invalid repository \"{s}\": use NAME or {s}/NAME", .{ given, org });
        if (!std.ascii.eqlIgnoreCase(owner, org)) return common.usage(ctx, "{s}/{s} does not belong to {s}; a team only gets repositories of its organization", .{ owner, name, org });
        try repos.append(ctx.alloc, name);
    }
    return repos.items;
}

fn teamRepoAdd(ctx: *Ctx, inv: *const Invocation) !u8 {
    var f = try teamNamed(ctx, inv);
    return setRepos(ctx, inv, &f, try teamRepos(ctx, inv, &f), true);
}

fn teamRepoRemove(ctx: *Ctx, inv: *const Invocation) !u8 {
    var f = try teamNamed(ctx, inv);
    const repos = try teamRepos(ctx, inv, &f);
    if (f.owners()) return common.usage(ctx, "team {s} is the owners' team, which has access to every repository", .{f.slug});
    if (shape.on(f.team, "includes_all_repositories")) return common.usage(ctx, "team {s} has access to every repository of its organization; turn that off first: gt team edit {s} --all-repositories=false", .{ f.slug, f.slug });
    try common.confirm(ctx, inv, "Take {s} away from team {s}?", .{ try accounts.joined(ctx, repos), f.slug });
    return setRepos(ctx, inv, &f, repos, false);
}

fn setRepos(ctx: *Ctx, inv: *const Invocation, f: *Found, repos: []const []const u8, add: bool) !u8 {
    var batch = try common.Batch.init(ctx, inv, repos.len);
    for (repos) |name| try batch.add(name, setRepo(ctx, inv, f, name, add));
    return batch.finish(&.{});
}

fn setRepo(ctx: *Ctx, inv: *const Invocation, f: *Found, name: []const u8, add: bool) !json.Value {
    const org = shape.text(f.team, "gt_org");
    const path = try f.path(ctx, "/repos/{s}/{s}", .{ try api.escape(ctx.alloc, org), try api.escape(ctx.alloc, name) });
    _ = try f.client.call(if (add) .PUT else .DELETE, path, .{});
    try common.done(ctx, inv, "Team {s} {s} access to {s}/{s}", .{ f.slug, if (add) "now has" else "no longer has", org, name });
    return .null;
}

test effectiveAccess {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{
        .{ "{\"permission\":\"admin\"}", "admin" },
        .{ "{\"permission\":\"none\"}", "none" },
        .{ "{\"permission\":\"write\"}", "write" },
        .{ "{\"permission\":\"none\",\"units_map\":{\"repo.code\":\"read\",\"repo.wiki\":\"read\"}}", "read (code, wiki)" },
        .{ "{\"permission\":\"read\",\"units_map\":{\"repo.code\":\"write\"}}", "custom" },
        .{ "{\"permission\":\"none\",\"units_map\":{\"repo.ext_wiki\":\"read\"}}", "none" },
    }) |case| {
        const team = try json.parseFromSliceLeaky(json.Value, a, case[0], .{});
        try std.testing.expectEqualStrings(case[1], (try effectiveAccess(a, team)).string);
    }
}
