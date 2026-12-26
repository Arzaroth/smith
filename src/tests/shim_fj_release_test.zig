const std = @import("std");
const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Mock = @import("../testing/Mock.zig");
const fj = @import("shim_fj.zig");

const first =
    \\{"id":7,"name":"One","tag_name":"v1","author":{"login":"ann"},"created_at":"2026-03-04T10:00:00Z","body":"words\n",
    \\"html_url":"https://h/o/r/releases/tag/v1","assets":[{"id":70,"name":"a.txt","browser_download_url":"https://h/a.txt"}]}
;
const list = "[" ++ first ++
    \\,{"id":8,"name":"Two","tag_name":"v2","draft":true},{"id":9,"name":"Three","tag_name":"v3","prerelease":true}]
;

fn start(h: *Harness, routes: []const Mock.Route) !void {
    try h.init(routes, .{});
    errdefer h.deinit();
    try fj.setUp(h);
}

test "fj release list leaves drafts and prereleases out until asked" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/releases", .query = "draft=false", .body = "[" ++ first ++ "]" },
        .{ .path = "/api/v1/repos/o/r/releases", .body = list },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "release", "list", "-r", "o/r" });
    try testing.expect(std.mem.indexOf(u8, h.stdout(), "Two") == null);
    try fj.run(&h, 0, &.{ "release", "list", "-r", "o/r", "-d", "-p" });
    try h.expectOut("One \n");
    try h.expectOut("Two ");
    try h.expectOut("Three ");
}

test "fj release view prints the day, the words and the assets" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/releases/tags/v1", .body = first },
        .{ .path = "/api/v1/repos/o/r/releases", .body = list },
    });
    defer h.deinit();
    const wanted = "One\nBy ann on March 4, 2026\n\n> words\n\n\n3 assets\n- a.txt\n- source.zip\n- source.tar.gz\n";
    try fj.run(&h, 0, &.{ "release", "view", "v1", "-t", "-r", "o/r" });
    try testing.expectEqualStrings(wanted, h.stdout());
    try fj.run(&h, 0, &.{ "release", "view", "One", "-r", "o/r" });
    try testing.expectEqualStrings(wanted, h.stdout());
    try fj.run(&h, 1, &.{ "release", "view", "None", "-r", "o/r" });
}

test "fj release create reads its files before it creates anything" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .POST, .path = "/api/v1/repos/o/r/tags", .status = 201, .body = "{\"name\":\"v1\"}" },
        .{ .method = .POST, .path = "/api/v1/repos/o/r/releases", .status = 201, .body = first },
        .{ .method = .POST, .path = "/api/v1/repos/o/r/releases/7/assets", .query = "name=b.txt", .status = 201, .body = "{\"id\":71,\"name\":\"b.txt\"}" },
    });
    defer h.deinit();
    try fj.run(&h, 1, &.{ "release", "create", "One", "-T", "v1", "-b", "words", "-a", "missing.txt", "-r", "o/r" });
    try fj.run(&h, 1, &.{ "release", "create", "One", "-T", "v1", "-b", "words", "-a", ".:directory", "-r", "o/r" });
    try testing.expectEqual(0, h.mock.requests.items.len);
    try h.tmp.dir.writeFile(testing.io, .{ .sub_path = "a.txt", .data = "contents" });
    try fj.run(&h, 0, &.{ "release", "create", "One", "-T", "v1", "-b", "words", "-a", "a.txt:b.txt", "-r", "o/r" });
    const sent = h.mock.lastBody(.POST, "/api/v1/repos/o/r/releases").?;
    for ([_][]const u8{ "\"name\":\"One\"", "\"tag_name\":\"v1\"", "\"body\":\"words\"" }) |part| try testing.expect(std.mem.indexOf(u8, sent, part) != null);
    try testing.expectEqual(1, h.mock.count(.POST, "/api/v1/repos/o/r/tags"));
    try testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, "/api/v1/repos/o/r/releases/7/assets").?, "contents") != null);
}

test "fj release delete rejects ambiguous names" {
    var h: Harness = undefined;
    try start(&h, &.{.{ .path = "/api/v1/repos/o/r/releases", .body = "[" ++ first ++ ",{\"id\":8,\"name\":\"One\",\"tag_name\":\"v2\"}]" }});
    defer h.deinit();
    try fj.run(&h, 1, &.{ "release", "delete", "One", "-r", "o/r" });
    try h.expectErr("several releases");
    try testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/repos/o/r/releases/7"));
}

test "fj release edit and delete find a release by its name" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/releases", .body = list },
        .{ .method = .PATCH, .path = "/api/v1/repos/o/r/releases/7", .body = first },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/releases/7", .status = 204 },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/releases/7/assets/70", .status = 204 },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/releases/tags/v3", .status = 204 },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "release", "edit", "One", "-n", "Uno", "-p", "true", "-r", "o/r" });
    const sent = h.mock.lastBody(.PATCH, "/api/v1/repos/o/r/releases/7").?;
    try testing.expect(std.mem.indexOf(u8, sent, "\"name\":\"Uno\"") != null);
    try testing.expect(std.mem.indexOf(u8, sent, "\"prerelease\":true") != null);
    try testing.expect(std.mem.indexOf(u8, sent, "draft") == null);
    try fj.run(&h, 0, &.{ "release", "asset", "delete", "One", "a.txt", "-r", "o/r" });
    try testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/repos/o/r/releases/7/assets/70"));
    try fj.run(&h, 0, &.{ "release", "delete", "One", "-r", "o/r" });
    try fj.run(&h, 0, &.{ "release", "delete", "v3", "-t", "-r", "o/r" });
    try testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/repos/o/r/releases/tags/v3"));
}

test "fj release asset download writes the source archive, and over nothing" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/releases", .body = list },
        .{ .path = "/api/v1/repos/o/r/archive/v1.zip", .body = "zipped", .content_type = "application/zip" },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "release", "asset", "download", "One", "source.zip", "-o", "x.zip", "-r", "o/r" });
    try testing.expectEqualStrings("Downloaded source.zip into x.zip\n", h.stdout());
    try testing.expectEqualStrings("zipped", try h.tmp.dir.readFileAlloc(testing.io, "x.zip", h.arena.allocator(), .limited(100)));
    try fj.run(&h, 1, &.{ "release", "asset", "download", "One", "source.zip", "-o", "x.zip", "-r", "o/r" });
    try testing.expectEqual(1, h.mock.count(.GET, "/api/v1/repos/o/r/archive/v1.zip"));
}

test "fj tag creates, lists, shows and deletes" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .POST, .path = "/api/v1/repos/o/r/tags", .status = 201, .body = "{\"name\":\"v1\"}" },
        .{ .path = "/api/v1/repos/o/r/tags", .query = "page=2", .body = "[{\"name\":\"v1\"},{\"name\":\"v0\"}]" },
        .{ .path = "/api/v1/repos/o/r/tags/v1", .body = "{\"name\":\"v1\",\"id\":\"abc\",\"message\":\"words\\n\"}" },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/tags/v1", .status = 204 },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "tag", "create", "v1", "-b", "words", "-B", "dev", "-r", "o/r" });
    try testing.expectEqualStrings("{\"message\":\"words\",\"tag_name\":\"v1\",\"target\":\"dev\"}", h.mock.lastBody(.POST, "/api/v1/repos/o/r/tags").?);
    try fj.run(&h, 0, &.{ "tag", "list", "-p", "2", "-r", "o/r" });
    try testing.expectEqualStrings("v1\nv0\n", h.stdout());
    try fj.run(&h, 0, &.{ "tag", "view", "v1", "-r", "o/r" });
    try testing.expectEqualStrings("v1\nabc\n\n> words\n\n", h.stdout());
    try fj.run(&h, 0, &.{ "tag", "delete", "v1", "-r", "o/r" });
    try testing.expectEqualStrings("deleted tag v1\n", h.stdout());
}
