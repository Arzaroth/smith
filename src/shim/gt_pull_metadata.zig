//! Names in gt's flags turned into what the API takes: labels, milestones,
//! assignees and reviewers. Each is checked before anything changes.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const pulls = @import("gt_pull_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

/// The names a flag lists, `@me` left as it is. An empty one is a mistake,
/// but an empty list is not.
pub fn names(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8, comptime kind: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, flag) or v.len == 0) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const one = std.mem.trim(u8, part, " \t");
            if (one.len == 0) return common.usage(ctx, kind ++ " names cannot be empty", .{});
            try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

pub fn hasName(list: []const []const u8, name: []const u8) bool {
    for (list) |one| if (eqlIgnoreCase(one, name)) return true;
    return false;
}

pub fn expandMe(ctx: *Ctx, client: *api.Client, list: []const []const u8) ![]const []const u8 {
    const out = try ctx.alloc.dupe([]const u8, list);
    for (out) |*name| if (std.mem.eql(u8, name.*, "@me")) {
        name.* = try target.me(ctx, client);
    };
    return out;
}

/// Fails on a user the server does not know, before anything is written.
pub fn checkUsers(ctx: *Ctx, client: *api.Client, list: []const []const u8) !void {
    for (list, 0..) |name, i| {
        if (hasName(list[0..i], name) or std.mem.indexOfScalar(u8, name, '@') != null) continue;
        const path = try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{try api.escape(ctx.alloc, name)});
        const r = try client.raw(.GET, path, .{});
        if (r.status == 404) return ctx.fail("user \"{s}\" was not found", .{name});
        if (!r.ok() and r.status != 403) return client.failStatus(.GET, path, r);
    }
}

/// Labels by name, the repository's and its organization's. `repo:` and
/// `org:` choose between two of the same name.
pub fn labels(ctx: *Ctx, t: *target.Place, wanted: []const []const u8) ![]const i64 {
    var ids: std.ArrayList(i64) = .empty;
    if (wanted.len == 0) return ids.items;
    const own = try t.client.listValues(try t.repo.path(ctx.alloc, "/labels", .{}), pulls.everything, null);
    const path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{t.repo.owner});
    const shared: []const json.Value = if ((try t.client.raw(.GET, path, .{})).ok()) try t.client.listValues(path, pulls.everything, null) else &.{};
    for (wanted) |name| {
        var found: ?json.Value = null;
        var count: usize = 0;
        inline for (.{ "", "repo:", "org:" }) |prefix| {
            if (count == 0 and std.mem.startsWith(u8, name, prefix)) {
                const bare = name[prefix.len..];
                inline for (.{ true, false }) |exact| if (count == 0) {
                    for ([_][]const json.Value{ if (prefix.len == 4) &.{} else own, if (prefix.len == 5) &.{} else shared }) |list| for (list) |l| {
                        const title = shape.text(l, "name");
                        if (!(if (exact) std.mem.eql(u8, title, bare) else eqlIgnoreCase(title, bare))) continue;
                        found = l;
                        count += 1;
                    };
                };
            }
        }
        const label = found orelse return ctx.fail("label \"{s}\" was not found in {s}/{s}", .{ name, t.repo.owner, t.repo.name });
        if (count > 1) return ctx.fail("several labels are named \"{s}\"; write repo:{s} or org:{s}", .{ name, name, name });
        const id = shape.int(label, "id");
        if (std.mem.indexOfScalar(i64, ids.items, id) == null) try ids.append(ctx.alloc, id);
    }
    return ids.items;
}

pub fn checkMilestone(ctx: *Ctx, inv: *const Invocation) !void {
    const n = std.fmt.parseInt(i64, inv.get("milestone") orelse return, 10) catch return;
    if (n < 0) return common.usage(ctx, "--milestone must be a milestone title or a positive ID", .{});
}

pub fn milestone(ctx: *Ctx, t: *target.Place, wanted: []const u8) !i64 {
    if (std.fmt.parseInt(u64, wanted, 10)) |id| {
        const path = try t.repo.path(ctx.alloc, "/milestones/{d}", .{id});
        const r = try t.client.raw(.GET, path, .{});
        if (r.ok()) return shape.int(try t.client.parseValue(r.body), "id");
        if (r.status != 404) return t.client.failStatus(.GET, path, r);
    } else |_| {}
    var found: ?i64 = null;
    for (try t.client.listValues(try t.repo.path(ctx.alloc, "/milestones?state=all", .{}), pulls.everything, null)) |m| {
        if (!eqlIgnoreCase(shape.text(m, "title"), wanted)) continue;
        if (found != null) return ctx.fail("several milestones are titled \"{s}\"; use the ID", .{wanted});
        found = shape.int(m, "id");
    }
    return found orelse ctx.fail("milestone \"{s}\" was not found in {s}/{s}", .{ wanted, t.repo.owner, t.repo.name });
}

/// Users, and teams of the organization the repository belongs to.
pub const Reviewers = struct {
    reviewers: ?[]const []const u8 = null,
    team_reviewers: ?[]const []const u8 = null,

    pub fn read(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8) !Reviewers {
        var users: std.ArrayList([]const u8) = .empty;
        var teams: std.ArrayList([]const u8) = .empty;
        for (try names(ctx, inv, flag, "reviewer")) |name| {
            const slash = std.mem.indexOfScalar(u8, name, '/') orelse {
                if (hasName(users.items, name)) return common.usage(ctx, "reviewer {s} is given more than once", .{name});
                try users.append(ctx.alloc, name);
                continue;
            };
            if (slash == 0 or slash + 1 == name.len or std.mem.indexOfScalarPos(u8, name, slash + 1, '/') != null) return common.usage(ctx, "--" ++ flag ++ " \"{s}\" must be a username or ORG/TEAM", .{name});
            if (hasName(teams.items, name)) return common.usage(ctx, "reviewer {s} is given more than once", .{name});
            try teams.append(ctx.alloc, name);
        }
        return .{ .reviewers = if (users.items.len > 0) users.items else null, .team_reviewers = if (teams.items.len > 0) teams.items else null };
    }

    pub fn none(r: Reviewers) bool {
        return r.reviewers == null and r.team_reviewers == null;
    }

    pub fn people(r: Reviewers) []const []const u8 {
        return r.reviewers orelse &.{};
    }

    /// The teams without their organization, which must be the repository's.
    pub fn localTeams(r: *Reviewers, ctx: *Ctx, t: *target.Place, comptime flag: []const u8) !void {
        const teams = r.team_reviewers orelse return;
        const out = try ctx.alloc.dupe([]const u8, teams);
        for (out) |*name| {
            const slash = std.mem.indexOfScalar(u8, name.*, '/').?;
            if (!eqlIgnoreCase(name.*[0..slash], t.repo.owner)) return common.usage(ctx, "--" ++ flag ++ " {s} requires a repository of {s}; teams review only their organization's pull requests", .{ name.*, name.*[0..slash] });
            name.* = name.*[slash + 1 ..];
        }
        r.team_reviewers = out;
    }

    /// Fails on a team the organization lacks, when the account may see its
    /// teams at all.
    pub fn checkTeams(r: Reviewers, ctx: *Ctx, t: *target.Place) !void {
        const teams = r.team_reviewers orelse return;
        const path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/teams", .{t.repo.owner});
        const probe = try t.client.raw(.GET, path, .{});
        if (probe.status == 404) {
            const user = try t.client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{t.repo.owner}), .{});
            const org = try t.client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}", .{t.repo.owner}), .{});
            if (user.ok() and org.status == 404) return ctx.fail("team reviews require an organization repository", .{});
        }
        if (!probe.ok()) return;
        const known = try t.client.listValues(path, pulls.everything, null);
        for (teams) |name| {
            for (known) |team| {
                if (eqlIgnoreCase(shape.text(team, "name"), name)) break;
            } else return ctx.fail("team \"{s}\" is unavailable in organization {s}", .{ name, t.repo.owner });
        }
    }

    pub fn send(r: Reviewers, ctx: *Ctx, t: *target.Place, method: api.Client.Method, n: u64) !void {
        if (r.none()) return;
        try t.client.sendNoContent(method, try t.repo.path(ctx.alloc, "/pulls/{d}/requested_reviewers", .{n}), r);
    }
};

/// Forgejo has no API for projects, so a flag that needs one fails.
pub fn refuseProjects(ctx: *Ctx, inv: *const Invocation, flags: []const []const u8) !void {
    for (flags) |flag| if (inv.given(flag)) return ctx.fail("--{s}: Forgejo has no API for projects; use the web interface", .{flag});
}
