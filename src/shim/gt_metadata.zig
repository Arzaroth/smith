//! How gt's flags and arguments name labels and milestones.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");

const everything = std.math.maxInt(u32);

pub fn numeric(raw: []const u8) ?i64 {
    if (std.mem.indexOfScalar(u8, raw, '_') != null) return null;
    const n = std.fmt.parseInt(i64, std.mem.trim(u8, raw, " \t"), 10) catch return null;
    return if (n > 0) n else null;
}

/// The one of `items` with this ID, unless `by_name`, else with this `key`,
/// its case ignored only when nothing matches exactly.
pub fn find(ctx: *Ctx, items: []const json.Value, noun: []const u8, key: []const u8, raw: []const u8, by_name: bool) !json.Value {
    const wanted = std.mem.trim(u8, raw, " \t");
    if (!by_name) if (numeric(wanted)) |n| for (items) |item| if (shape.int(item, "id") == n) return item;
    for ([_]*const fn ([]const u8, []const u8) bool{ equal, std.ascii.eqlIgnoreCase }) |same| {
        var found: ?json.Value = null;
        for (items) |item| if (same(shape.text(item, key), wanted)) {
            if (found != null) return ctx.fail("several {s}s are named \"{s}\"; use the ID", .{ noun, wanted });
            found = item;
        };
        if (found) |item| return item;
    }
    return ctx.fail("{s} \"{s}\" was not found", .{ noun, wanted });
}

fn equal(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The one of `items` called `name`, its case ignored; `except` is passed over.
pub fn namesake(items: []const json.Value, key: []const u8, name: []const u8, except: ?json.Value) ?json.Value {
    for (items) |item| {
        if (except) |e| if (shape.int(e, "id") == shape.int(item, "id")) continue;
        if (std.ascii.eqlIgnoreCase(shape.text(item, key), name)) return item;
    }
    return null;
}

pub fn milestones(ctx: *Ctx, t: *target.Place) ![]const json.Value {
    return t.client.listValues(try t.repo.path(ctx.alloc, "/milestones?state=all", .{}), everything, null);
}

pub fn milestone(ctx: *Ctx, t: *target.Place, raw: []const u8, by_name: bool) !json.Value {
    if (!by_name) if (numeric(raw)) |n| {
        const path = try t.repo.path(ctx.alloc, "/milestones/{d}", .{n});
        const r = try t.client.raw(.GET, path, .{});
        if (r.ok()) {
            // Forgejo falls back to a milestone titled like the number.
            const item = try t.client.parseValue(r.body);
            if (shape.int(item, "id") == n) return item;
        } else if (r.status != 404) return t.client.failStatus(.GET, path, r);
    };
    return find(ctx, try milestones(ctx, t), "milestone", "title", raw, by_name);
}

/// The API leaves out a milestone's page.
pub fn milestonePage(ctx: *Ctx, t: *const target.Place, item: *json.Value) !void {
    if (item.* != .object) return;
    try item.object.put(ctx.alloc, "gt_url", shapes.string(try t.repo.webUrl(ctx.alloc, "/milestone/{d}", .{shape.int(item.*, "id")})));
}

pub fn checkLabelChanges(ctx: *Ctx, added: []const i64, removed: []const i64) !void {
    for (added) |id| if (std.mem.indexOfScalar(i64, removed, id) != null)
        return common.usage(ctx, "label {d} is both added and removed", .{id});
}

/// The labels issues of a repository can carry: its own and those of the
/// organization that owns it.
pub const Labels = struct {
    own: []const json.Value,
    shared: []const json.Value,

    pub fn needsShared(names: []const []const u8) bool {
        for (names) |name| if (!std.mem.startsWith(u8, name, "repo:")) return true;
        return false;
    }

    pub fn load(ctx: *Ctx, t: *target.Place, shared: bool) !Labels {
        const own = try t.client.listValues(try t.repo.path(ctx.alloc, "/labels", .{}), everything, null);
        if (!shared) return .{ .own = own, .shared = &.{} };
        const path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{try api.escape(ctx.alloc, t.repo.owner)});
        const org = try t.client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "{s}?limit=1", .{path}), .{});
        if (!org.ok() and org.status != 404) return t.client.failStatus(.GET, path, org);
        return .{
            .own = own,
            .shared = if (org.ok()) try t.client.listValues(path, everything, null) else &.{},
        };
    }

    pub const Match = union(enum) { one: i64, none, several };

    /// `repo:` and `org:` before the name tell apart labels both have.
    pub fn match(l: *const Labels, input: []const u8) Match {
        const in_repo = std.mem.startsWith(u8, input, "repo:");
        const in_org = std.mem.startsWith(u8, input, "org:");
        const name = if (in_repo) input[5..] else if (in_org) input[4..] else input;
        const scopes = [_][]const json.Value{ if (in_org) &.{} else l.own, if (in_repo) &.{} else l.shared };
        for ([_]*const fn ([]const u8, []const u8) bool{ equal, std.ascii.eqlIgnoreCase }) |same| {
            var found: ?i64 = null;
            for (scopes) |scope| for (scope) |label| if (same(shape.text(label, "name"), name)) {
                if (found != null) return .several;
                found = shape.int(label, "id");
            };
            if (found) |id| return .{ .one = id };
        }
        return .none;
    }

    pub fn ids(l: *const Labels, ctx: *Ctx, names: []const []const u8) ![]const i64 {
        var all: std.ArrayList(i64) = .empty;
        for (names) |name| switch (l.match(name)) {
            .one => |id| if (std.mem.indexOfScalar(i64, all.items, id) == null) try all.append(ctx.alloc, id),
            .none => return ctx.fail("label \"{s}\" was not found", .{name}),
            .several => return ctx.fail("several labels are named \"{s}\"; put repo: or org: before the name", .{name}),
        };
        return all.items;
    }
};
