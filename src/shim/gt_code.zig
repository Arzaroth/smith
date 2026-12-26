//! What gt's commands about repositories, branches, tags, commits and
//! releases share.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

/// Compile-time check that a command prints every field gt documents.
pub fn covers(comptime path: []const u8, comptime fields: []const Field) void {
    @setEvalBranchQuota(400_000);
    const recorded: surface.Surface = @import("gt.zon");
    for (recorded.find(path).?.json) |name| if (!shape.has(fields, name)) @compileError(path ++ " lacks " ++ name);
}

/// Whether git would take `name` as a branch or tag.
pub fn validRef(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, "@") or name[0] == '-' or name[0] == '/' or name[name.len - 1] == '/' or name[name.len - 1] == '.') return false;
    for ([_][]const u8{ "..", "@{", "//" }) |bad| if (std.mem.indexOf(u8, name, bad) != null) return false;
    if (std.mem.indexOfAny(u8, name, " ~^:?*[\\") != null) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    var parts = std.mem.splitScalar(u8, name, '/');
    while (parts.next()) |part| if (std.mem.startsWith(u8, part, ".") or std.mem.endsWith(u8, part, ".lock")) return false;
    return true;
}

pub fn requireRefs(ctx: *Ctx, kind: []const u8, names: []const []const u8) !void {
    for (names) |name| if (!validRef(name)) return common.usage(ctx, "invalid {s} name \"{s}\"", .{ kind, name });
}

pub fn requireDistinct(ctx: *Ctx, kind: []const u8, names: []const []const u8) !void {
    for (names, 0..) |name, i| if (surface.contains(names[0..i], name)) return common.usage(ctx, "{s} {s} is selected more than once", .{ kind, name });
}

pub fn requireText(ctx: *Ctx, kind: []const u8, args: []const []const u8) !void {
    for (args) |arg| if (blank(arg)) return common.usage(ctx, "{s} cannot be empty", .{kind});
}

pub fn blank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\r\n").len == 0;
}

/// A flag that may be left out but not left blank.
pub fn notBlank(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8) !?[]const u8 {
    const value = inv.get(flag) orelse return null;
    if (blank(value)) return common.usage(ctx, "--" ++ flag ++ " cannot be empty", .{});
    return value;
}

/// The names of a flag that repeats or lists with commas; none for `""`.
pub fn separated(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, flag) or v.len == 0) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |one| {
            if (blank(one)) return common.usage(ctx, "--{s} has an empty name", .{flag});
            try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

/// Every value of a flag that repeats, commas and all.
pub fn repeated(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, flag)) try all.append(ctx.alloc, v);
    return all.items;
}

pub fn whole(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8) !?i64 {
    const text = inv.get(flag) orelse return null;
    return std.fmt.parseInt(i64, text, 10) catch common.usage(ctx, "--" ++ flag ++ " takes a number, not \"{s}\"", .{text});
}

/// The flag's value, `""` when it is left out.
pub fn given(inv: *const Invocation, flag: []const u8) []const u8 {
    return inv.get(flag) orelse "";
}

/// A name in a URL's path, its slashes kept.
pub fn escapePath(alloc: Allocator, s: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, alloc, try api.escape(alloc, s), "%2F", "/");
}

/// A flag of true or false, or null when it is not given.
pub fn switched(inv: *const Invocation, flag: []const u8) ?bool {
    return if (inv.given(flag)) inv.on(flag) else null;
}

pub fn fullSha(s: []const u8) bool {
    if (s.len != 40 and s.len != 64) return false;
    for (s) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

pub fn shortSha(s: []const u8) []const u8 {
    return s[0..@min(s.len, 10)];
}

pub fn localCommit(ctx: *Ctx, rev: []const u8) !?[]const u8 {
    const spec = try std.fmt.allocPrint(ctx.alloc, "{s}^{{commit}}", .{rev});
    const sha = try git.capture(ctx, &.{ "rev-parse", "--verify", "--quiet", "--end-of-options", spec }) orelse return null;
    return if (fullSha(sha)) sha else null;
}

pub fn localRef(ctx: *Ctx, ref: []const u8) !bool {
    return try git.capture(ctx, &.{ "rev-parse", "--verify", "--quiet", "--end-of-options", ref }) != null;
}

/// The remote of the clone here that is this repository, if there is one.
pub fn remoteOf(ctx: *Ctx, r: repo.Repo) !?[]const u8 {
    return repo.remoteFor(ctx, r.host, r.owner, r.name);
}

/// What the server knows a ref of the clone as: a branch it has keeps its
/// name, anything else becomes the commit it is here.
pub fn serverRef(ctx: *Ctx, t: *target.Place, ref: []const u8) ![]const u8 {
    if (fullSha(ref) or try remoteOf(ctx, t.repo) == null) return ref;
    const sha = try localCommit(ctx, ref) orelse return ref;
    if (std.mem.eql(u8, ref, "HEAD")) return sha;
    return if (try exists(t, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, ref)}))) ref else sha;
}

pub fn exists(t: *target.Place, path: []const u8) !bool {
    const r = try t.client.raw(.GET, path, .{});
    if (r.status == 404) return false;
    if (!r.ok()) return t.client.failStatus(.GET, path, r);
    return true;
}

/// The JSON at `path`, or null when there is nothing there.
pub fn find(t: *target.Place, path: []const u8) !?json.Value {
    const r = try t.client.raw(.GET, path, .{});
    if (r.status == 404) return null;
    if (!r.ok()) return t.client.failStatus(.GET, path, r);
    return try t.client.parseValue(r.body);
}

pub fn requireCommit(ctx: *Ctx, t: *target.Place, ref: []const u8) !void {
    var q = try common.Query.init(ctx, "{s}", .{try t.repo.path(ctx.alloc, "/commits?limit=1&page=1", .{})});
    try q.add("sha", ref);
    const r = try t.client.raw(.GET, q.path.items, .{});
    if (r.status == 404) return ctx.fail("no branch, tag or commit \"{s}\" in {s}", .{ ref, try t.repo.fullName(ctx.alloc) });
    if (!r.ok()) return t.client.failStatus(.GET, q.path.items, r);
}

pub const People = struct { users: []const []const u8, teams: []const []const u8 };

/// Users, and teams of the repository's owner as `ORG/TEAM`.
pub fn people(ctx: *Ctx, r: repo.Repo, list: []const []const u8) !People {
    var users: std.ArrayList([]const u8) = .empty;
    var teams: std.ArrayList([]const u8) = .empty;
    for (list) |name| {
        const slash = std.mem.indexOfScalar(u8, name, '/') orelse {
            try users.append(ctx.alloc, name);
            continue;
        };
        if (!std.ascii.eqlIgnoreCase(name[0..slash], r.owner)) return common.usage(ctx, "team {s} is not in {s}, the owner of the repository", .{ name, r.owner });
        try teams.append(ctx.alloc, name[slash + 1 ..]);
    }
    return .{ .users = users.items, .teams = teams.items };
}

/// Those of `wanted` that the array at `path` lacks.
pub fn missing(alloc: Allocator, wanted: []const []const u8, item: json.Value, path: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    next: for (wanted) |name| {
        for (shape.elements(item, path)) |v| if (v == .string and std.ascii.eqlIgnoreCase(v.string, name)) continue :next;
        try out.append(alloc, name);
    }
    return out.items;
}

/// The array at `path`, empty when the API leaves it out.
pub fn listAt(comptime path: []const u8) shape.As {
    return .{ .with = struct {
        fn get(alloc: Allocator, v: json.Value) Allocator.Error!json.Value {
            const found = shape.at(v, path);
            return if (found == .array) found else .{ .array = .init(alloc) };
        }
    }.get };
}

pub const absent_list = listAt("");

pub const never: shape.As = .{ .with = struct {
    fn get(_: Allocator, _: json.Value) Allocator.Error!json.Value {
        return .{ .bool = false };
    }
}.get };

pub fn quantity(ctx: *Ctx, args: []const []const u8, singular: []const u8, plural: []const u8) ![]const u8 {
    if (args.len == 1) return std.fmt.allocPrint(ctx.alloc, "{s} {s}", .{ singular, args[0] });
    return std.fmt.allocPrint(ctx.alloc, "{d} {s} ({s})", .{ args.len, plural, try std.mem.join(ctx.alloc, ", ", args) });
}

/// A shell pattern as gt reads it: `*` and `?` stop at a slash, `[a-c]` and
/// `[^x]` are classes, `\` escapes. Null when the pattern is malformed.
pub fn matches(pattern: []const u8, name: []const u8) ?bool {
    if (!wellFormed(pattern)) return null;
    return matchFrom(pattern, name);
}

fn wellFormed(pattern: []const u8) bool {
    var i: usize = 0;
    while (i < pattern.len) switch (pattern[i]) {
        '\\' => {
            if (i + 1 == pattern.len) return false;
            i += 2;
        },
        '[' => i = (classAt(pattern, i, 0) orelse return false).end,
        else => i += 1,
    };
    return true;
}

fn classAt(pattern: []const u8, start: usize, c: u8) ?struct { end: usize, hit: bool } {
    var i = start + 1;
    const negated = i < pattern.len and pattern[i] == '^';
    if (negated) i += 1;
    var hit = false;
    var ranges: usize = 0;
    while (true) : (ranges += 1) {
        if (i >= pattern.len) return null;
        if (pattern[i] == ']' and ranges > 0) return .{ .end = i + 1, .hit = hit != negated };
        const low = member(pattern, &i) orelse return null;
        var high = low;
        if (i < pattern.len and pattern[i] == '-') {
            i += 1;
            high = member(pattern, &i) orelse return null;
        }
        if (low <= c and c <= high) hit = true;
    }
}

fn member(pattern: []const u8, i: *usize) ?u8 {
    if (i.* >= pattern.len or pattern[i.*] == '-' or pattern[i.*] == ']') return null;
    if (pattern[i.*] == '\\') i.* += 1;
    if (i.* >= pattern.len) return null;
    defer i.* += 1;
    return pattern[i.*];
}

fn matchFrom(pattern: []const u8, name: []const u8) bool {
    if (pattern.len == 0) return name.len == 0;
    if (pattern[0] == '*') {
        for (0..name.len + 1) |i| {
            if (matchFrom(pattern[1..], name[i..])) return true;
            if (i < name.len and name[i] == '/') return false;
        }
        return false;
    }
    if (name.len == 0) return false;
    return switch (pattern[0]) {
        '?' => name[0] != '/' and matchFrom(pattern[1..], name[1..]),
        '[' => class: {
            const found = classAt(pattern, 0, name[0]).?;
            break :class found.hit and matchFrom(pattern[found.end..], name[1..]);
        },
        '\\' => pattern[1] == name[0] and matchFrom(pattern[2..], name[1..]),
        else => pattern[0] == name[0] and matchFrom(pattern[1..], name[1..]),
    };
}

test matches {
    for ([_][2][]const u8{ .{ "*.tar.gz", "a.tar.gz" }, .{ "a[0-9]?", "a5x" }, .{ "[^a]b", "cb" }, .{ "\\*", "*" }, .{ "*", "" }, .{ "a*b*c", "axbxbxc" } }) |c| try std.testing.expect(matches(c[0], c[1]).?);
    for ([_][2][]const u8{ .{ "*.zip", "a.tar" }, .{ "[a-c]", "d" }, .{ "*", "a/b" }, .{ "a", "" } }) |c| try std.testing.expect(!matches(c[0], c[1]).?);
    for ([_][]const u8{ "[", "[a", "[]", "a\\", "[a-]" }) |bad| try std.testing.expectEqual(null, matches(bad, "a"));
}

/// Whether a name from the server can be a file here: one plain component.
pub fn fileName(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    if (std.mem.indexOfAny(u8, name, "/\\") != null) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f) return false;
    // U+200B to U+202E and U+2060 to U+206F reorder or hide what follows.
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, name, i, "\xe2")) |at| : (i = at + 1) {
        if (at + 2 >= name.len) break;
        const point = (@as(u21, name[at + 1] & 0x3f) << 6) | (name[at + 2] & 0x3f) | 0x2000;
        if ((point >= 0x200b and point <= 0x202e) or (point >= 0x2060 and point <= 0x206f)) return false;
    }
    return true;
}

test validRef {
    for ([_][]const u8{ "main", "feat/x", "v1.0", "a@b" }) |ok| try std.testing.expect(validRef(ok));
    for ([_][]const u8{ "", "@", "-x", "/x", "x/", "x.", "a..b", "a@{b", "a//b", "a b", "a~", "a^", "a:b", "a?", "a*", "a[", "a\\b", "a\tb", ".x", "a/.b", "a.lock", "a.lock/b" }) |bad|
        try std.testing.expect(!validRef(bad));
}
