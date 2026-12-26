const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const Tool = @import("../shim/Tool.zig");
const command = @import("../cmd/stack.zig").command;
const Str = []const u8;

fn adapt(comptime sub: cli.Command) Tool.Answer {
    const takes = comptime blk: {
        var flags: [sub.flags.len]Str = undefined;
        for (sub.flags, 0..) |f, i| flags[i] = f.long;
        break :blk flags;
    };
    return .{ .path = "stack " ++ sub.name, .takes = &takes, .run = struct {
        fn run(ctx: *Ctx, inv: *const Tool.Invocation) anyerror!u8 {
            var args: cli.Args = .{ .positionals = inv.positionals, .names = &.{}, .values = &.{} };
            for (inv.names, inv.values) |name, value| {
                for (sub.flags) |f| {
                    if (!std.mem.eql(u8, name, f.long)) continue;
                    if (f.value != null or inv.on(name)) args = try args.with(ctx.alloc, name, value);
                    break;
                }
            }
            return sub.run.?(ctx, &args);
        }
    }.run };
}
pub const answers = blk: {
    var result: [command.subs.len]Tool.Answer = undefined;
    for (command.subs, 0..) |sub, i| result[i] = adapt(sub);
    break :blk result;
};
