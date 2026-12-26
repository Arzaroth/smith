const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const runners = "/api/v1/repos/o/r/actions/runners";
const idle = "{\"id\":3,\"name\":\"box\",\"status\":\"idle\",\"labels\":[\"docker\"],\"ephemeral\":false}";

test "gt runner list and view tell a runner at work from one that waits" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runners, .body = "[" ++ idle ++ ",{\"id\":4,\"name\":\"b\",\"status\":\"active\",\"labels\":null}]" },
        .{ .path = runners ++ "/3", .body = idle },
        .{ .path = "/api/v1/admin/actions/runners", .query = "visible=true", .body = "[]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "runner", "list", "--json", "id,status,busy,labels" });
    try std.testing.expectEqualStrings("[{\"busy\":false,\"id\":3,\"labels\":[\"docker\"],\"status\":\"online\"},{\"busy\":true,\"id\":4,\"labels\":[],\"status\":\"online\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "runner", "list", "--disabled", "--json", "id" });
    try std.testing.expectEqualStrings("[]\n", h.stdout());
    try gt.run(&h, 0, &.{ "runner", "view", "#3", "--json", "disabled,ephemeral,name,runner_group_id" });
    try std.testing.expectEqualStrings("{\"disabled\":false,\"ephemeral\":false,\"name\":\"box\",\"runner_group_id\":0}\n", h.stdout());
    try gt.run(&h, 0, &.{ "runner", "list", "--global" });
}

test "gt runner delete asks first and token prints only the token" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runners ++ "/3", .body = idle },
        .{ .method = .DELETE, .path = runners ++ "/3", .status = 204 },
        .{ .path = "/api/v1/user/actions/runners/registration-token", .body = "{\"token\":\"tok\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "runner", "delete", "3" });
    try h.expectErr("confirmation required to delete runner 3 (box) from o/r");
    try gt.run(&h, 0, &.{ "runner", "delete", "3", "--dry-run" });
    try h.expectOut("would send DELETE");
    try std.testing.expectEqual(0, h.mock.count(.DELETE, runners ++ "/3"));
    try gt.run(&h, 0, &.{ "runner", "delete", "3", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, runners ++ "/3"));
    try gt.run(&h, 0, &.{ "runner", "token", "--account" });
    try std.testing.expectEqualStrings("tok\n", h.stdout());
}

test "gt runner refuses mixed scopes and filters before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "runner", "list", "--org", "a", "--global" },
        &.{ "runner", "list", "--account", "-R", "o/r" },
        &.{ "runner", "list", "--org", " " },
        &.{ "runner", "list", "--disabled", "--enabled" },
        &.{ "runner", "list", "--group", "1" },
        &.{ "runner", "list", "--group", "1", "--enabled", "--org", "a" },
        &.{ "runner", "view", "box" },
        &.{ "runner", "view", "0" },
    }) |argv| try gt.run(&h, 2, argv);
    try gt.run(&h, 1, &.{ "runner", "list", "--group", "1", "--org", "a" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "runner deletion labels keep the server supplied name on one line" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runners ++ "/3", .body = "{\"id\":3,\"name\":\"box\\n\\u001b[0m\"}" },
        .{ .method = .DELETE, .path = runners ++ "/3", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "runner", "delete", "3" });
    try h.expectErr("runner 3 (box ?[0m)");
    try h.expectRun(0, &.{ "runner", "delete", "3", "-R", "o/r", "--yes" });
    try h.expectErr("runner 3 (box ?[0m)");
}
