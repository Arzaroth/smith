const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const issues = "/api/v1/repos/o/r/issues";
const second = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: 2\r\nLink: <http://root.test" ++ issues ++ "?page=1>; rel=\"prev\"\r\nConnection: close\r\nContent-Length: 9\r\n\r\n[{\"n\":2}]";
const first = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: 2\r\nLink: <http://root.test" ++ issues ++ "?page=2>; rel=\"next\"\r\nConnection: close\r\nContent-Length: 9\r\n\r\n[{\"n\":1}]";

test "gt api prints each page on its line, or all of them as one array" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issues, .raw = first, .times = 1 },
        .{ .path = issues, .raw = second, .times = 1 },
        .{ .path = issues, .raw = first, .times = 1 },
        .{ .path = issues, .raw = second, .times = 1 },
        .{ .path = issues, .raw = first },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "api", "repos/{owner}/{repo}/issues", "--paginate" });
    try std.testing.expectEqualStrings("[{\"n\":1}]\n[{\"n\":2}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "api", "repos/{owner}/{repo}/issues", "--paginate", "--slurp" });
    try std.testing.expectEqualStrings("[[{\"n\":1}],[{\"n\":2}]]\n", h.stdout());
    try gt.run(&h, 0, &.{ "api", "repos/{owner}/{repo}/issues", "--paginate", "--max-pages", "1" });
    try std.testing.expectEqualStrings("[{\"n\":1}]\n", h.stdout());
    try h.expectErr("Stopped after 1 page as --max-pages asks");
}

test "gt api builds nested fields" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = issues, .status = 201, .body = "{}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "api", issues[1..], "-f", "c[u]=x", "-F", "c[n]=1", "-F", "l[]=2", "-F", "l[]=[3]", "-f", "e[]", "-f", "o[][a]=1", "-f", "o[][b]=2", "-f", "o[][a]=3" });
    try std.testing.expectEqualStrings("{\"c\":{\"u\":\"x\",\"n\":1},\"l\":[2,[3]],\"e\":[],\"o\":[{\"a\":\"1\",\"b\":\"2\"},{\"a\":\"3\"}]}", h.mock.lastBody(.POST, issues).?);
    for ([_][]const u8{ "a[=1", "a]=1", "[a]=1", "a[b]c=1" }) |field| try gt.run(&h, 2, &.{ "api", "x", "-f", field });
}

test "gt api saves an answer to a new file only" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const file = try h.path("user.json");
    try gt.run(&h, 0, &.{ "api", "user", "--output-file", file });
    try std.testing.expectEqualStrings("", h.stdout());
    try gt.run(&h, 2, &.{ "api", "user", "--output-file", file });
    try std.testing.expectEqualStrings("{\"login\":\"me\"}\n", try h.tmp.dir.readFileAlloc(std.testing.io, "user.json", h.ctx.alloc, .limited(100)));
    try std.testing.expectEqual(1, h.mock.requests.items.len);
}

test "gt api validates literal targets and nested nulls before writing" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 4, &.{ "api", "-R", "other.invalid/o/r", "-X", "DELETE", "repos/o/r/issues/1" });
    for ([_][]const u8{ "config=null", "config[key]=null" }) |field|
        try gt.run(&h, 2, &.{ "api", "x", "-F", field, "-f", "config[key]=value" });
    try h.env.put("GITEA_CLI_REPO", "other.invalid/o/r");
    try gt.run(&h, 4, &.{ "api", "-X", "DELETE", "repos/o/r/issues/1" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}
