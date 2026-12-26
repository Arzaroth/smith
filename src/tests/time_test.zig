const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const base = "/api/v1/repos/o/r/issues/3";

test "time entries and stopwatches use smith repository resolution and raw JSON" {
    var h: Harness = undefined;
    const entry = "{\"id\":12,\"time\":90,\"user_name\":\"alice\"}";
    try h.init(&.{
        .{ .path = base ++ "/times", .method = .POST, .body = entry },
        .{ .path = base ++ "/times", .query = "user=alice", .body = "[" ++ entry ++ "]" },
        .{ .path = "/api/v1/user/times", .body = "[" ++ entry ++ "]" },
        .{ .path = base ++ "/times/12", .method = .DELETE, .status = 204 },
        .{ .path = base ++ "/stopwatch/start", .method = .POST, .status = 204 },
        .{ .path = base ++ "/stopwatch/stop", .method = .POST, .status = 204 },
        .{ .path = base ++ "/stopwatch/delete", .method = .DELETE, .status = 204 },
        .{ .path = "/api/v1/user/stopwatches", .body = "[{\"repo_owner_name\":\"o\",\"repo_name\":\"r\",\"issue_index\":3,\"seconds\":42}]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "time", "create", "#3", "1m30s", "-R", "o/r", "--json" });
    try h.expectOut("\"time\": 90");
    try std.testing.expectEqualStrings("{\"time\":90}", h.mock.lastBody(.POST, base ++ "/times").?);
    try h.expectRun(0, &.{ "time", "list", "3", "--user", "alice", "-R", "o/r" });
    try h.expectOut("alice");
    try h.expectRun(0, &.{ "time", "list", "--mine" });
    try h.expectOut("90s");
    try h.expectRun(1, &.{ "time", "list", "--mine", "-R", "o/r" });
    try h.expectRun(1, &.{ "time", "delete", "3", "12", "-R", "o/r" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, base ++ "/times/12"));
    try h.expectRun(0, &.{ "time", "delete", "3", "12", "-R", "o/r", "--yes" });
    try h.expectRun(0, &.{ "time", "start", "3", "-R", "o/r" });
    try h.expectRun(0, &.{ "time", "status" });
    try h.expectOut("o/r#3");
    try h.expectRun(0, &.{ "time", "stop", "3", "-R", "o/r" });
    try h.expectRun(0, &.{ "time", "cancel", "3", "-R", "o/r", "--yes" });
}
