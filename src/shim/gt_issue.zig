//! gt's issues, other than reading them.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const state_flags = &common.write_flags ++ &[_][]const u8{"comment"};

pub const answers = [_]Tool.Answer{
    .{ .path = "issue close", .takes = state_flags, .run = close },
    .{ .path = "issue reopen", .takes = state_flags, .run = reopen },
};

pub const refusals = [_]Tool.Refusal{};

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "closed", "Closed");
}

fn reopen(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "open", "Reopened");
}

fn setState(ctx: *Ctx, inv: *const Invocation, state: []const u8, past: []const u8) !u8 {
    var chosen = try common.references(ctx, inv, inv.positionals);
    var batch = try common.Batch.init(ctx, inv, chosen.numbers.len);
    for (chosen.numbers) |n| {
        const label = try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n});
        try batch.add(label, changeState(ctx, inv, &chosen.place, n, state, past));
    }
    return batch.finish(shapes.issue_fields);
}

fn changeState(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64, state: []const u8, past: []const u8) !json.Value {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}", .{n});
    const current = try t.client.getValue(path);
    const noun = common.noun(current);
    const title = try common.titled(ctx, t.repo, n, current);
    const merged = shape.on(current, "pull_request.merged");
    const now = if (merged) "merged" else shape.text(current, "state");
    if (std.mem.eql(u8, now, state) or (merged and std.mem.eql(u8, state, "closed"))) {
        try common.warn(ctx, "{c}{s} {s} is already {s}", .{ std.ascii.toUpper(noun[0]), noun[1..], title, now });
        return current;
    }
    if (merged) return ctx.fail("pull request {s} is already merged; it cannot be reopened", .{title});
    const posted = try common.leaveComment(ctx, inv, t, n);
    const item = t.client.sendValue(.PATCH, path, .{ .state = state }) catch |e| {
        try posted.withdraw(ctx, t);
        return e;
    };
    try common.done(ctx, inv, "{s} {s} {s}", .{ past, noun, title });
    return item;
}
