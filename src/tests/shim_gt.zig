//! What the tests of the gt stand-in share.
const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const tool = @import("../shim/Tool.zig").byName("gt").?;

pub fn run(h: *Harness, code: u8, argv: []const []const u8) !void {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const got = tool.run(&h.ctx, argv);
    if (got == code) return;
    std.debug.print("gt exited {d}, expected {d}\nstdout:\n{s}\nstderr:\n{s}\n", .{ got, code, h.stdout(), h.stderr() });
    return error.TestUnexpectedExitCode;
}

/// Names the mock as the instance and `o/r` as the repository.
pub fn setUp(h: *Harness) !void {
    try h.env.put("GITEA_CLI_HOST", try h.base());
    try h.env.put("GITEA_CLI_REPO", "o/r");
}
