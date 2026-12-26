const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const times = "/api/v1/repos/o/r/issues/3/times";
const watch = "/api/v1/repos/o/r/issues/3/stopwatch";
const record = "{\"id\":12,\"time\":5400,\"user_name\":\"alice\"}";

test "gt time records, totals and stopwatch operations stay scoped to the requested issue" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = times, .body = "[" ++ record ++ "]" },
        .{ .path = times, .method = .POST, .body = record },
        .{ .path = times ++ "/12", .method = .DELETE, .status = 204 },
        .{ .path = times, .method = .DELETE, .status = 204 },
        .{ .path = watch ++ "/delete", .method = .DELETE, .status = 204 },
        .{ .path = watch ++ "/stop", .method = .POST, .status = 204 },
        .{ .path = watch ++ "/start", .method = .POST, .status = 204 },
        .{ .path = "/api/v1/user/stopwatches", .body = "[{\"repo_owner_name\":\"a\",\"repo_name\":\"b\",\"issue_index\":5,\"seconds\":42}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "time", "list", "--mine" });
    try gt.run(&h, 0, &.{ "time", "list", "--issue", "3", "--total" });
    try h.expectOut("Total: 1h30m0s");
    try gt.run(&h, 0, &.{ "time", "list", "--issue", "3", "--json", "issue_number" });
    try h.expectOut("\"issue_number\":3");
    try gt.run(&h, 0, &.{ "time", "status", "--json", "repository,issue_number,seconds" });
    try std.testing.expectEqualStrings("[{\"issue_number\":5,\"repository\":\"a/b\",\"seconds\":42}]\n", h.stdout());
    for ([_][]const u8{ "1d", "-2s", "0.1s", "0m", "10" }) |s| try gt.run(&h, 2, &.{ "time", "create", "3", s });
    try gt.run(&h, 0, &.{ "time", "create", "#3", "1.5h", "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.POST, times));
    try gt.run(&h, 0, &.{ "time", "create", "#3", "1h 30m", "--json", "seconds,user,issue_number,repository" });
    try std.testing.expectEqualStrings("{\"issue_number\":3,\"repository\":\"o/r\",\"seconds\":5400,\"user\":\"alice\"}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"time\":5400}", h.mock.lastBody(.POST, times).?);
    try gt.run(&h, 0, &.{ "time", "create", "3", "1.1h" });
    try std.testing.expectEqualStrings("{\"time\":3960}", h.mock.lastBody(.POST, times).?);
    try gt.run(&h, 2, &.{ "time", "reset", "3" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, times));
    try gt.run(&h, 0, &.{ "time", "delete", "3", "12", "-y" });
    try gt.run(&h, 0, &.{ "time", "reset", "3", "-y" });
    for ([_][]const u8{ "start", "stop" }) |verb| try gt.run(&h, 0, &.{ "time", verb, "3" });
    try gt.run(&h, 0, &.{ "time", "cancel", "3", "-y" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, watch ++ "/delete"));
}
