const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const tags = "/api/v1/repos/o/r/tags";
const light =
    \\{"name":"v1","id":"0123456789abcdef","message":"the commit's","commit":{"sha":"0123456789abcdef"},"tarball_url":"T","zipball_url":"Z"}
;
const annotated =
    \\{"name":"v2","id":"ffff","message":"Second\nbody\n","commit":{"sha":"0123456789abcdef"}}
;

test "tag list, view, create and delete" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = tags, .body = "[" ++ light ++ "," ++ annotated ++ "]" },
        .{ .path = tags ++ "/v1", .body = light },
        .{ .path = tags ++ "/v2", .body = annotated },
        .{ .method = .POST, .path = tags, .status = 201, .body = annotated },
        .{ .method = .DELETE, .path = tags ++ "/v1", .status = 204 },
        .{ .method = .DELETE, .path = tags ++ "/v2", .status = 409 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "tag", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("v1\t0123456789\t\nv2\t0123456789\tSecond\n", h.stdout());
    try h.expectRun(0, &.{ "tag", "view", "v2", "-R", "o/r" });
    try h.expectOut("Second\nbody\n");
    try h.expectRun(0, &.{ "tag", "create", "v2", "-m", "Second", "--target", "main", "-R", "o/r", "--json" });
    try std.testing.expectEqualStrings("{\"tag_name\":\"v2\",\"target\":\"main\",\"message\":\"Second\"}", h.mock.lastBody(.POST, tags).?);
    try h.expectOut("\"ffff\"");
    try h.expectRun(1, &.{ "tag", "delete", "v1", "-R", "o/r" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, tags ++ "/v1"));
    try h.expectRun(0, &.{ "tag", "delete", "v1", "-y", "-R", "o/r" });
    try h.expectRun(1, &.{ "tag", "delete", "v2", "-y", "-R", "o/r" });
    try h.expectErr("belongs to a release");
}
