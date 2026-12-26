const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const wiki = "/api/v1/repos/o/r/wiki";
const page = "{\"title\":\"how-to\",\"html_url\":\"http://h/o/r/wiki/how-to.-\",\"content_base64\":\"aGk=\",\"sidebar\":\"c2lkZQ==\",\"footer\":\"\",\"commit_count\":2,\"last_commit\":{\"sha\":\"abc\",\"author\":{\"name\":\"ann\",\"date\":\"2026-01-02T03:04:05+01:00\"}}}";

test "gt wiki view decodes the page and its sidebar" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = wiki ++ "/page/how-to.-", .body = page }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "wiki", "view", "how-to", "--json", "author,body,commit_count,footer,sha,sidebar,title,updated_at,url" });
    try std.testing.expectEqualStrings("{\"author\":\"ann\",\"body\":\"hi\",\"commit_count\":2,\"footer\":\"\",\"sha\":\"abc\",\"sidebar\":\"side\",\"title\":\"how-to\",\"updated_at\":\"2026-01-02T02:04:05Z\",\"url\":\"http://h/o/r/wiki/how-to.-\"}\n", h.stdout());
}

test "gt wiki create, edit and delete" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = wiki ++ "/new", .status = 201, .body = page },
        .{ .path = wiki ++ "/page/how-to.-", .body = page },
        .{ .method = .PATCH, .path = wiki ++ "/page/how-to.-", .body = page },
        .{ .method = .DELETE, .path = wiki ++ "/page/how-to.-", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "hi";
    try gt.run(&h, 0, &.{ "wiki", "create", "how-to", "-F", "-" });
    try std.testing.expectEqualStrings("http://h/o/r/wiki/how-to.-\n", h.stdout());
    try gt.run(&h, 0, &.{ "wiki", "edit", "how-to", "-b", "bye", "-m", "why" });
    try std.testing.expectEqualStrings("", h.stdout());
    try std.testing.expectEqualStrings("{\"title\":\"how-to\",\"content_base64\":\"Ynll\",\"message\":\"why\"}", h.mock.lastBody(.PATCH, wiki ++ "/page/how-to.-").?);
    try gt.run(&h, 2, &.{ "wiki", "delete", "how-to" });
    try gt.run(&h, 0, &.{ "wiki", "delete", "how-to", "--yes" });
}

test "gt wiki checks its arguments before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "wiki", "create" },
        &.{ "wiki", "create", "x" },
        &.{ "wiki", "create", " ", "-b", "x" },
        &.{ "wiki", "create", "x", "-t", "y", "-b", "x" },
        &.{ "wiki", "create", "x", "-b", "" },
        &.{ "wiki", "create", "-F", "-" },
        &.{ "wiki", "edit", "x" },
        &.{ "wiki", "edit", "x", "-t", "" },
        &.{ "wiki", "edit", "x", "-b", " " },
        &.{ "wiki", "view", "" },
        &.{ "wiki", "revisions", "x", "--page", "0" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt wiki rejects editor and supplied body before reading input" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "body";
    for ([_][]const u8{ "create", "edit" }) |action| {
        try gt.run(&h, 2, &.{ "wiki", action, "How", "--editor", "--body-file", "-" });
        try gt.run(&h, 2, &.{ "wiki", action, "How", "--editor", "--body", "body" });
    }
    try std.testing.expectEqualStrings("body", h.ctx.stdin_data.?);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}
