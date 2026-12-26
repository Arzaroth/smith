//! What the tests of the fj stand-in share.
const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const tool = @import("../shim/Tool.zig").byName("fj").?;

pub fn run(h: *Harness, code: u8, argv: []const []const u8) !void {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const got = tool.run(&h.ctx, argv);
    if (got == code) return;
    std.debug.print("fj exited {d}, expected {d}\nstdout:\n{s}\nstderr:\n{s}\n", .{ got, code, h.stdout(), h.stderr() });
    return error.TestUnexpectedExitCode;
}

/// Names the mock as the server when nothing else does.
pub fn setUp(h: *Harness) !void {
    try h.env.put("FJ_FALLBACK_HOST", try h.base());
}
