const std = @import("std");
const api = @import("api.zig");
const Ctx = @import("Ctx.zig");

pub fn spent(raw: []const u8) ?i64 {
    const scale = 1_000_000_000;
    var total: u128 = 0;
    var i: usize = 0;
    while (i < raw.len) {
        if (std.ascii.isWhitespace(raw[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < raw.len and (std.ascii.isDigit(raw[i]) or raw[i] == '.')) i += 1;
        if (start == i or i == raw.len) return null;
        const literal = raw[start..i];
        const whole = std.mem.sliceTo(literal, '.');
        const fraction = if (whole.len == literal.len) "" else std.mem.trimEnd(u8, literal[whole.len + 1 ..], "0");
        if (literal.len == 1 and literal[0] == '.' or fraction.len > 9) return null;
        const seconds = if (whole.len == 0) 0 else std.fmt.parseInt(u64, whole, 10) catch return null;
        var nanos: u128 = seconds;
        for (0..9) |j| {
            const digit = if (j < fraction.len) fraction[j] else '0';
            if (!std.ascii.isDigit(digit)) return null;
            nanos = nanos * 10 + (digit - '0');
        }
        total += nanos * switch (raw[i]) {
            'h' => @as(u128, 3600),
            'm' => @as(u128, 60),
            's' => @as(u128, 1),
            else => return null,
        };
        if (total > 9223372036 * scale) return null;
        i += 1;
    }
    return if (total > 0 and total % scale == 0) @intCast(total / scale) else null;
}

pub fn record(ctx: *Ctx, client: *api.Client, base: []const u8, seconds: i64) !std.json.Value {
    return client.sendValue(.POST, try std.mem.concat(ctx.alloc, u8, &.{ base, "/times" }), .{ .time = seconds });
}

pub const Action = enum { start, stop, cancel, reset, delete };

pub fn apply(ctx: *Ctx, client: *api.Client, base: []const u8, action: Action, id: ?i64) !void {
    const suffix: []const u8 = switch (action) {
        .start => "/stopwatch/start",
        .stop => "/stopwatch/stop",
        .cancel => "/stopwatch/delete",
        .reset => "/times",
        .delete => try std.fmt.allocPrint(ctx.alloc, "/times/{d}", .{id orelse return error.Usage}),
    };
    _ = try client.call(if (action == .start or action == .stop) .POST else .DELETE, try std.mem.concat(ctx.alloc, u8, &.{ base, suffix }), .{});
}
