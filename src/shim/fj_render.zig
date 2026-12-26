//! The parts of fj's text output its commands share, as it prints to a pipe.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const term = @import("../term.zig");
const shape = @import("shape.zig");
const Invocation = @import("surface.zig").Invocation;

/// A body or comment: every line quoted, and a line ending after the last.
/// Blank lines at the end count, all but the last line ending.
pub fn quote(ctx: *Ctx, body: []const u8) !void {
    const clean = try term.clean(ctx.alloc, body, true);
    var lines = std.mem.splitScalar(u8, std.mem.cutSuffix(u8, clean, "\n") orelse clean, '\n');
    if (clean.len == 0) return;
    while (lines.next()) |l| try ctx.out.print("> {s}\n", .{std.mem.trimEnd(u8, l, "\r")});
}

/// Text from the server that belongs on one line.
pub fn line(ctx: *Ctx, item: json.Value, path: []const u8) ![]const u8 {
    return term.clean(ctx.alloc, shape.text(item, path), false);
}

/// Label names, one a line.
pub fn labels(ctx: *Ctx, item: json.Value) !void {
    for (shape.elements(item, "labels")) |l| try ctx.out.print("{s}\n", .{try line(ctx, l, "name")});
}

pub fn archived(ctx: *Ctx, repository: json.Value) !void {
    if (!shape.on(repository, "archived")) return;
    const at = shape.text(repository, "archived_at");
    if (at.len < 10) return ctx.fail("archived_on not present", .{});
    const months = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
    const month = std.fmt.parseInt(usize, at[5..7], 10) catch 0;
    if (month < 1 or month > 12) return ctx.fail("archived_on not present", .{});
    try ctx.out.print("Repo archived since {s} {s}, {s}\nYou may view this repo, but interactions are disabled\n\n", .{ months[month - 1], at[8..10], at[0..4] });
}

/// A flag's text, or the editor's when it is given with none.
pub fn typed(ctx: *Ctx, inv: *const Invocation, flag: []const u8, initial: []const u8) !?[]const u8 {
    if (!inv.given(flag)) return null;
    const text = inv.get(flag).?;
    return if (text.len > 0) text else try ctx.editText("fj.md", initial);
}
