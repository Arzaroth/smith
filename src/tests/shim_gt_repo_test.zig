const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const git = @import("../git.zig");
const repo = "/api/v1/repos/o/r";

test "gt repo set-default saves the verified instance and repository in this clone" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = repo, .body = "{\"full_name\":\"o/r\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "set-default", "o/r" });
    try h.clone("proj", "o", "r");
    try gt.run(&h, 0, &.{ "repo", "set-default", "o/r" });
    try gt.run(&h, 0, &.{ "repo", "set-default", "--view" });
    try std.testing.expectEqualStrings(try std.mem.concat(h.ctx.alloc, u8, &.{ try h.base(), "/o/r\n" }), h.stdout());
    try gt.run(&h, 2, &.{ "repo", "set-default", "--unset", "o/r" });
    try gt.run(&h, 0, &.{ "repo", "set-default", "--unset" });
    try std.testing.expect(try git.capture(&h.ctx, &.{ "config", "--local", "--get", "gt.repository" }) == null);
}

test "gt repo deploy-key checks ownership and requires confirmation" {
    const key = repo ++ "/keys/12";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = key, .body = "{\"id\":12,\"repository\":{\"full_name\":\"o/other\"}}", .times = 1 },
        .{ .path = key, .body = "{\"id\":12}" },
        .{ .method = .DELETE, .path = key, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "repo", "deploy-key", "delete", "12", "--yes" });
    try gt.run(&h, 2, &.{ "repo", "deploy-key", "delete", "12" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, key));
    try gt.run(&h, 0, &.{ "repo", "deploy-key", "delete", "12", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, key));
}
