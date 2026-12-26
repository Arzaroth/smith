const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const tags = "/api/v1/repos/o/r/tags";
const rules = "/api/v1/repos/o/r/tag_protections";
const annotated =
    \\{"name":"v2","id":"ffff","message":"Second\n","commit":{"sha":"abcd"}}
;

test "tag view reads the tag object only when a field needs it" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = tags ++ "/v2", .body = annotated },
        .{ .path = tags ++ "/v1", .body = "{\"name\":\"v1\",\"id\":\"abcd\",\"message\":\"the commit's\",\"commit\":{\"sha\":\"abcd\"}}" },
        .{ .path = "/api/v1/repos/o/r/git/tags/ffff", .body = "{\"tagger\":{\"name\":\"Ann\",\"email\":\"a@x\",\"date\":\"2026-01-02T03:04:05Z\"},\"verification\":{\"verified\":true,\"reason\":\"ok\"}}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "tag", "view", "v2", "--json", "annotated,message" });
    try std.testing.expectEqualStrings("{\"annotated\":true,\"message\":\"Second\\n\"}\n", h.stdout());
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/repos/o/r/git/tags/ffff"));
    try gt.run(&h, 0, &.{ "tag", "view", "v2", "--json", "tagger,tagged_at,verified" });
    try std.testing.expectEqualStrings("{\"tagged_at\":\"2026-01-02T03:04:05Z\",\"tagger\":\"Ann\",\"verified\":true}\n", h.stdout());
    try gt.run(&h, 0, &.{ "tag", "view", "v1", "--json", "annotated,message,tagger" });
    try std.testing.expectEqualStrings("{\"annotated\":false,\"message\":\"\",\"tagger\":null}\n", h.stdout());
}

test "tag delete goes on past a failure, and names the release that holds a tag" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .DELETE, .path = tags ++ "/held", .status = 409 },
        .{ .method = .DELETE, .path = tags ++ "/free", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "tag", "delete", "held", "free" });
    try gt.run(&h, 1, &.{ "tag", "delete", "held", "free", "--yes" });
    try h.expectErr("gt release delete held --delete-tag");
    try std.testing.expectEqual(1, h.mock.count(.DELETE, tags ++ "/free"));
}

test "tag protect edits the rule a pattern has, and warns of who was left out" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = rules, .body = "[{\"id\":3,\"name_pattern\":\"v*\"},{\"id\":4,\"name_pattern\":\"v*\"}]" },
        .{ .method = .PATCH, .path = rules ++ "/3", .body = "{\"whitelist_usernames\":[\"ann\"]}" },
        .{ .method = .POST, .path = rules, .status = 201, .body = "{\"id\":5,\"name_pattern\":\"x\",\"whitelist_usernames\":[]}" },
        .{ .method = .DELETE, .path = rules ++ "/3", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "tag", "protect", "v*", "--allow-user", "ann" });
    try std.testing.expectEqualStrings("{\"whitelist_usernames\":[\"ann\"]}", h.mock.lastBody(.PATCH, rules ++ "/3").?);
    try gt.run(&h, 0, &.{ "tag", "protect", "x", "--allow-user", "bo" });
    try h.expectErr("leaves out bo");
    try gt.run(&h, 2, &.{ "tag", "protect", "x", "--allow-user", "" });
    try gt.run(&h, 2, &.{ "tag", "protect", "x" });
    try gt.run(&h, 1, &.{ "tag", "unprotect", "v*", "none", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, rules ++ "/3"));
}
