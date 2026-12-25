//! fj's issues and milestones.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const common = @import("fj_common.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "issue close", .takes = &.{ "host", "remote", "with-msg" }, .run = close },
};

pub const refusals = [_]Tool.Refusal{};

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    var i = try common.issue(ctx, inv, inv.arg(0).?);
    if (try render.typed(ctx, inv, "with-msg", "")) |body| {
        _ = try i.client.sendValue(.POST, try i.repo.path(ctx.alloc, "/issues/{d}/comments", .{i.number}), .{ .body = body });
    }
    const closed = try i.client.sendValue(.PATCH, try i.repo.path(ctx.alloc, "/issues/{d}", .{i.number}), .{ .state = "closed" });
    try ctx.out.print("Closed issue #{d}: \"{s}\"\n", .{ i.number, try render.line(ctx, closed, "title") });
    return 0;
}
