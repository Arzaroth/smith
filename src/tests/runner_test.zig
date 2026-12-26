const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const runners = "/api/v1/repos/o/r/actions/runners";
const busy = "{\"id\":2,\"name\":\"box\",\"status\":\"active\",\"version\":\"v12\",\"labels\":[\"docker\",\"arm\"],\"ephemeral\":true}";

test "runners: list, view, delete after a yes, and the registration token" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runners, .body = "[" ++ busy ++ ",{\"id\":1,\"name\":\"old\",\"status\":\"offline\",\"labels\":null}]" },
        .{ .path = runners ++ "/2", .body = busy },
        .{ .method = .DELETE, .path = runners ++ "/2", .status = 204 },
        .{ .path = "/api/v1/orgs/team/actions/runners/registration-token", .body = "{\"token\":\"tok\"}" },
        .{ .path = "/api/v1/admin/actions/runners", .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "runner", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("2\tbox\tactive\tdocker, arm\n1\told\toffline\t\n", h.stdout());
    try h.expectRun(0, &.{ "runner", "view", "2", "-R", "o/r" });
    try std.testing.expectEqualStrings("box\nactive · runner 2 · ephemeral\nLabels: docker, arm\nVersion: v12\n", h.stdout());
    try h.expectRun(1, &.{ "runner", "delete", "2", "-R", "o/r" });
    try h.expectRun(0, &.{ "runner", "delete", "2", "-R", "o/r", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, runners ++ "/2"));
    try h.expectRun(0, &.{ "runner", "token", "--org", "team" });
    try std.testing.expectEqualStrings("tok\n", h.stdout());
    try h.expectRun(0, &.{ "runner", "list", "--global" });
    try h.expectErr("No runners in the instance");
    try h.expectRun(1, &.{ "runner", "list", "--global", "--user" });
    try h.expectRun(1, &.{ "runner", "view", "box", "-R", "o/r" });
}
