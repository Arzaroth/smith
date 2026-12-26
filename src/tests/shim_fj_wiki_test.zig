const std = @import("std");
const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

test "fj wiki lists the pages and prints one" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/wiki/page/how-to.-", .body = "{\"title\":\"how-to\",\"content_base64\":\"aGkK\"}" },
        .{ .path = "/api/v1/repos/o/r/wiki/pages", .query = "page=1&limit=50", .raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: 52\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]" },
        .{ .path = "/api/v1/repos/o/r/wiki/pages", .query = "page=2&limit=50", .body = "[{\"title\":\"Home\"},{\"title\":\"A Page\"}]" },
        .{ .path = "/api/v1/repos/o/r/wiki/page/A%20Page", .body = "{\"title\":\"A Page\",\"content_base64\":\"aGkK\"}" },
        .{ .path = "/api/v1/repos/o/r/wiki/page/Bad", .body = "{\"title\":\"Bad\",\"content_base64\":\"/w==\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "wiki", "contents", "-r", "o/r" });
    try h.expectOut("Home\n");
    try h.expectOut("A Page\n");
    try fj.run(&h, 0, &.{ "wiki", "view", "A Page", "-r", "o/r" });
    try testing.expectEqualStrings("A Page\n\n> hi\n\n", h.stdout());
    try fj.run(&h, 0, &.{ "wiki", "view", "how-to", "-r", "o/r" });
    try h.expectOut("how-to\n");
    try fj.run(&h, 1, &.{ "wiki", "view", "Bad", "-r", "o/r" });
    try h.expectErr("not utf-8");
}

test "fj wiki clone puts the wiki beside its repository's name" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.git(&.{ "init", "--bare", "server.wiki.git" });
    const a = h.arena.allocator();
    h.mock.routes = &.{.{ .path = "/api/v1/repos/o/r", .body = try std.fmt.allocPrint(a,
        \\{{"full_name":"o/r","name":"r","owner":{{"login":"o"}},"has_wiki":true,"clone_url":"{s}","ssh_url":"no"}}
    , .{try h.slashPath("server.git")}) }};
    h.mock.used = try a.alloc(u32, 1);
    h.mock.used[0] = 0;
    try fj.run(&h, 0, &.{ "wiki", "clone", "-r", "o/r" });
    try h.tmp.dir.access(testing.io, "r-wiki/.git", .{});
    try fj.run(&h, 0, &.{ "wiki", "clone", "-r", "o/r", "-p", "there" });
    try h.tmp.dir.access(testing.io, "there/.git", .{});
}
