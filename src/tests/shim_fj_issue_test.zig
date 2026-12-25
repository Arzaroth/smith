const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

test "fj issue close comments first and prints what it closed" {
    var h: Harness = undefined;
    const issue = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4}" },
        .{ .method = .PATCH, .path = issue, .body = "{\"number\":7,\"title\":\"One\",\"state\":\"closed\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "close", "o/r#7", "-w", "all done" });
    try std.testing.expectEqualStrings("Closed issue #7: \"One\"\n", h.stdout());
    try std.testing.expectEqualStrings("{\"body\":\"all done\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try fj.run(&h, 2, &.{ "issue", "close", "o/r#x" });
}
