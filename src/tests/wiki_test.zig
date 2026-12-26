const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const wiki = "/api/v1/repos/o/r/wiki";
const commit = "{\"sha\":\"0123456789abcdef\",\"message\":\"Add it\\n\",\"author\":{\"name\":\"ann\",\"date\":\"2026-09-29T11:00:00Z\"}}";
const page = "{\"title\":\"How to\",\"html_url\":\"http://h/o/r/wiki/How-to\",\"content_base64\":\"aGk=\",\"last_commit\":" ++ commit ++ "}";

test "wiki list, view and history" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = wiki ++ "/pages", .body = "[{\"title\":\"How to\",\"last_commit\":" ++ commit ++ "}]" },
        .{ .path = wiki ++ "/page/How%20to", .body = page },
        .{ .path = wiki ++ "/page/How-to", .body = page },
        .{ .path = wiki ++ "/revisions/How%20to", .body = "{\"commits\":[" ++ commit ++ "],\"count\":1}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "wiki", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("How to\tann\t2026-09-29T11:00:00Z\n", h.stdout());
    for ([_][]const u8{ "How to", "How-to" }) |name| {
        try h.expectRun(0, &.{ "wiki", "view", name, "-R", "o/r" });
        try std.testing.expectEqualStrings("hi\n", h.stdout());
    }
    try h.expectRun(0, &.{ "wiki", "history", "How to", "-R", "o/r" });
    try std.testing.expectEqualStrings("0123456789\tAdd it\tann\t2026-09-29T11:00:00Z\n", h.stdout());
}

test "wiki changes: a page is found by its title only, and a rename overwrites nothing" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r", .body = "{\"has_wiki\":true}" },
        .{ .method = .POST, .path = wiki ++ "/new", .status = 201, .body = page },
        .{ .path = wiki ++ "/page/How%20to", .body = page },
        .{ .path = wiki ++ "/page/How-to", .body = page },
        .{ .path = wiki ++ "/page/Taken", .body = "{\"title\":\"Taken\"}" },
        .{ .method = .PATCH, .path = wiki ++ "/page/How%20to", .body = page },
        .{ .method = .DELETE, .path = wiki ++ "/page/How%20to", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "wiki", "create", "How to", "-b", "hi", "-m", "why", "-R", "o/r" });
    try std.testing.expectEqualStrings("http://h/o/r/wiki/How-to\n", h.stdout());
    try std.testing.expectEqualStrings("{\"title\":\"How to\",\"content_base64\":\"aGk=\",\"message\":\"why\"}", h.mock.lastBody(.POST, wiki ++ "/new").?);
    try h.expectRun(1, &.{ "wiki", "create", "How to", "-R", "o/r" });
    try h.expectRun(0, &.{ "wiki", "edit", "How to", "-t", "New", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"title\":\"New\",\"content_base64\":\"aGk=\",\"message\":\"\"}", h.mock.lastBody(.PATCH, wiki ++ "/page/How%20to").?);
    try h.expectRun(1, &.{ "wiki", "edit", "How to", "-t", "Taken", "-R", "o/r" });
    try h.expectErr("already a wiki page \"Taken\"");
    try h.expectRun(1, &.{ "wiki", "delete", "How-to", "--yes", "-R", "o/r" });
    try h.expectErr("did you mean \"How to\"?");
    try h.expectRun(1, &.{ "wiki", "delete", "How to", "-R", "o/r" });
    try h.expectRun(0, &.{ "wiki", "delete", "How to", "--yes", "-R", "o/r" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, wiki ++ "/page/How%20to"));
    try h.expectRun(1, &.{ "wiki", "view", "Nope", "-R", "o/r" });
    try h.expectErr("no wiki page \"Nope\" in o/r");
}

test "a wiki without pages lists none, a disabled one is an error" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r", .body = "{\"has_wiki\":true}" },
        .{ .path = "/api/v1/repos/o/off", .body = "{\"has_wiki\":false}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "wiki", "list", "-R", "o/r" });
    try h.expectErr("No wiki pages in o/r");
    try h.expectRun(1, &.{ "wiki", "list", "-R", "o/off" });
    try h.expectErr("the wiki of o/off is disabled");
}
