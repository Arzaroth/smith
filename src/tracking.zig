const std = @import("std");
const api = @import("api.zig");
const Ctx = @import("Ctx.zig");

pub fn spent(raw: []const u8) ?i64 {
    var total: f64 = 0;
    var i: usize = 0;
    while (i < raw.len) {
        if (std.ascii.isWhitespace(raw[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < raw.len and (std.ascii.isDigit(raw[i]) or raw[i] == '.')) i += 1;
        if (start == i or i == raw.len) return null;
        const n = std.fmt.parseFloat(f64, raw[start..i]) catch return null;
        total += n * switch (raw[i]) {
            'h' => @as(f64, 3600),
            'm' => @as(f64, 60),
            's' => @as(f64, 1),
            else => return null,
        };
        i += 1;
    }
    return if (total > 0 and total <= 9223372036 and total == @floor(total)) @intFromFloat(total) else null;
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
