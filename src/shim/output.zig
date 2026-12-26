//! gt's machine output: `--json` and `--csv` pick fields, `--jq` and
//! `--template` format them. One item prints as an object, several as an array,
//! with its keys sorted as gt's are.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const surface = @import("surface.zig");

pub const flags = [_][]const u8{ "json", "csv", "jq", "template" };

pub const Output = struct {
    fields: []const []const u8,
    csv: bool,

    pub fn wants(o: *const Output, field: []const u8) bool {
        return surface.contains(o.fields, field);
    }

    /// `items` hold at least the wanted fields; `one` prints without the array.
    pub fn write(o: *const Output, ctx: *Ctx, items: []const std.json.ObjectMap, one: bool) !void {
        if (o.csv) return o.writeCsv(ctx, items);
        var list: std.json.Array = .init(ctx.alloc);
        for (items) |item| {
            var picked: std.json.ObjectMap = .empty;
            for (o.fields) |f| try picked.put(ctx.alloc, f, item.get(f) orelse .null);
            try list.append(.{ .object = picked });
        }
        const value: std.json.Value = if (one) list.items[0] else .{ .array = list };
        if (ctx.jq != null or ctx.template != null) return api.printJson(ctx, value);
        try std.json.Stringify.value(value, .{ .whitespace = if (ctx.stdout_tty) .indent_2 else .minified }, ctx.out);
        try ctx.out.writeByte('\n');
    }

    fn writeCsv(o: *const Output, ctx: *Ctx, items: []const std.json.ObjectMap) !void {
        for (o.fields, 0..) |f, i| try cell(ctx, i, f);
        try ctx.out.writeByte('\n');
        for (items) |item| {
            for (o.fields, 0..) |f, i| try cell(ctx, i, switch (item.get(f) orelse .null) {
                .null => "",
                .string => |s| s,
                else => |v| try std.json.Stringify.valueAlloc(ctx.alloc, v, .{}),
            });
            try ctx.out.writeByte('\n');
        }
    }
};

fn cell(ctx: *Ctx, i: usize, s: []const u8) !void {
    const w = ctx.out;
    if (i > 0) try w.writeByte(',');
    const quoted = std.mem.indexOfAny(u8, s, ",\"\r\n") != null or (s.len > 0 and s[0] == ' ');
    if (!quoted) return w.writeAll(s);
    try w.writeByte('"');
    for (s) |ch| try w.writeAll(if (ch == '"') "\"\"" else &.{ch});
    try w.writeByte('"');
}

/// What the machine output flags ask for; null for text.
pub fn wanted(ctx: *Ctx, inv: *const surface.Invocation) !?Output {
    const known = inv.command.?.json;
    if (inv.native != null) return if (inv.given("json")) .{ .fields = known, .csv = false } else null;
    ctx.jq = inv.get("jq");
    ctx.template = if (surface.contains(inv.command.?.inherits, "template")) inv.get("template") else null;
    const csv = inv.get("csv");
    if (csv != null and (inv.given("json") or ctx.jq != null or ctx.template != null)) return usage(ctx, "--csv cannot be combined with --json, --jq or --template", .{});
    if (ctx.jq != null and ctx.template != null) return usage(ctx, "--jq cannot be combined with --template", .{});
    const list = csv orelse inv.get("json") orelse return if (ctx.jq != null or ctx.template != null) .{ .fields = known, .csv = false } else null;

    var fields: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, list, ", ");
    while (it.next()) |f| {
        if (!surface.contains(known, f)) return usage(ctx, "unknown field \"{s}\"; the fields are {s}", .{ f, try std.mem.join(ctx.alloc, ", ", known) });
        if (!surface.contains(fields.items, f)) try fields.append(ctx.alloc, f);
    }
    if (fields.items.len == 0) return usage(ctx, "name the fields to print: {s}", .{try std.mem.join(ctx.alloc, ", ", known)});
    if (csv == null) std.mem.sort([]const u8, fields.items, {}, before);
    return .{ .fields = fields.items, .csv = csv != null };
}

fn before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}
