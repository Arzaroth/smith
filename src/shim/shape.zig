//! The other tool's JSON objects as tables: each field's name, where the API
//! keeps it and what it becomes.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const term = @import("../term.zig");
const surface = @import("surface.zig");

pub const Field = struct {
    name: []const u8,
    /// Dotted path in the API's object; the field's own name when null.
    from: ?[]const u8 = null,
    as: As = .text,
};

pub const As = union(enum) {
    /// "" when the API leaves it out.
    text,
    /// null for a missing or empty string.
    text_or_null,
    int,
    int_or_null,
    boolean,
    positive,
    /// UTC to the second; null when missing or Go's zero time.
    time,
    /// The array as it is; null when missing.
    strings,
    login,
    login_or_null,
    /// One property of each element.
    each: []const u8,
    one: []const Field,
    many: []const Field,
    nothing,
    with: *const fn (Allocator, json.Value) Allocator.Error!json.Value,
};

/// Fields are listed as they print, in alphabetical order.
pub fn sorted(comptime fields: []const Field) []const Field {
    for (fields[1..], fields[0 .. fields.len - 1]) |b, a| if (!std.mem.lessThan(u8, a.name, b.name)) @compileError(b.name ++ " is out of order");
    return fields;
}

pub fn has(fields: []const Field, name: []const u8) bool {
    for (fields) |f| if (std.mem.eql(u8, f.name, name)) return true;
    return false;
}

/// `item` with the wanted fields, or all of them.
pub fn build(alloc: Allocator, fields: []const Field, item: json.Value, wanted: ?[]const []const u8) Allocator.Error!json.ObjectMap {
    var out: json.ObjectMap = .empty;
    for (fields) |f| {
        if (wanted) |w| if (!surface.contains(w, f.name)) continue;
        try out.put(alloc, f.name, try convert(alloc, f.as, if (f.as == .with) item else at(item, f.from orelse f.name)));
    }
    return out;
}

pub fn at(item: json.Value, path: []const u8) json.Value {
    var v = item;
    var it = std.mem.splitScalar(u8, path, '.');
    while (it.next()) |key| v = if (v == .object) v.object.get(key) orelse return .null else return .null;
    return v;
}

pub fn text(item: json.Value, path: []const u8) []const u8 {
    const v = at(item, path);
    return if (v == .string) v.string else "";
}

pub fn int(item: json.Value, path: []const u8) i64 {
    const v = at(item, path);
    return if (v == .integer) v.integer else 0;
}

pub fn on(item: json.Value, path: []const u8) bool {
    const v = at(item, path);
    return v == .bool and v.bool;
}

pub fn elements(item: json.Value, path: []const u8) []const json.Value {
    const v = at(item, path);
    return if (v == .array) v.array.items else &.{};
}

fn convert(alloc: Allocator, as: As, v: json.Value) Allocator.Error!json.Value {
    return switch (as) {
        .text => if (v == .string) v else .{ .string = "" },
        .text_or_null => if (v == .string and v.string.len > 0) v else .null,
        .int => if (v == .integer) v else .{ .integer = 0 },
        .int_or_null => if (v == .integer) v else .null,
        .boolean => .{ .bool = v == .bool and v.bool },
        .positive => .{ .bool = v == .integer and v.integer > 0 },
        .time => time: {
            if (v != .string) break :time .null;
            const seconds = term.parseTime(v.string) orelse break :time .null;
            if (seconds <= -62135596800) break :time .null;
            break :time .{ .string = try timestamp(alloc, seconds) };
        },
        .strings => if (v == .array) v else .null,
        .login => .{ .string = text(v, "login") },
        .login_or_null => if (v == .object) .{ .string = text(v, "login") } else .null,
        .each => |key| each: {
            var list: json.Array = .init(alloc);
            if (v == .array) for (v.array.items) |item| if (item != .null) try list.append(.{ .string = text(item, key) });
            break :each .{ .array = list };
        },
        .one => |fields| if (v == .object) .{ .object = try build(alloc, fields, v, null) } else .null,
        .many => |fields| many: {
            var list: json.Array = .init(alloc);
            if (v == .array) for (v.array.items) |item| if (item != .null) try list.append(.{ .object = try build(alloc, fields, item, null) });
            break :many .{ .array = list };
        },
        .nothing => .null,
        .with => |f| f(alloc, v),
    };
}

pub fn timestamp(alloc: Allocator, seconds: i64) Allocator.Error![]const u8 {
    return @import("../localtime.zig").utc(alloc, std.math.clamp(seconds, -62167219200, 253402300799)) catch |e| switch (e) {
        error.OutOfRange => unreachable,
        else => |err| return err,
    };
}

test build {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const item = try json.parseFromSliceLeaky(json.Value, a,
        \\{"user":{"login":"me"},"due":"0001-01-01T00:00:00Z","at":"2026-01-02T03:04:05+02:00","tags":[{"name":"x"}],"pin":0}
    , .{});
    const fields = comptime sorted(&.{
        .{ .name = "at", .as = .time },
        .{ .name = "author", .from = "user", .as = .login },
        .{ .name = "closer", .as = .login_or_null },
        .{ .name = "due", .as = .time },
        .{ .name = "pinned", .from = "pin", .as = .positive },
        .{ .name = "tags", .as = .{ .each = "name" } },
        .{ .name = "topics", .as = .strings },
    });
    const got = try json.Stringify.valueAlloc(a, json.Value{ .object = try build(a, fields, item, null) }, .{});
    try std.testing.expectEqualStrings(
        \\{"at":"2026-01-02T01:04:05Z","author":"me","closer":null,"due":null,"pinned":false,"tags":["x"],"topics":null}
    , got);
}

test "timestamps before 1970 retain their UTC date" {
    const before = try timestamp(std.testing.allocator, -3600);
    defer std.testing.allocator.free(before);
    try std.testing.expectEqualStrings("1969-12-31T23:00:00Z", before);
}
