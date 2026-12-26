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

test "gt api omits private headers on redirects and refuses multiline credentials" {
    var storage: Harness.Mock = undefined;
    try storage.start(std.testing.io, &.{.{ .path = "/asset", .body = "{}" }});
    defer storage.stop();
    var buf: [128]u8 = undefined;
    const url = try std.fmt.bufPrint(&buf, "http://127.0.0.1:{d}/asset", .{storage.port});
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/files", .status = 302, .location = url }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "api", "files", "--sudo", "bob", "-H", "Cookie: example", "-H", "X-Api-Key: example" });
    const first_request = h.mock.requests.items[0];
    const redirected = storage.requests.items[0];
    for ([_][]const u8{ "Cookie", "X-Api-Key", "sudo" }) |name| {
        try std.testing.expect(first_request.header(name) != null);
        try std.testing.expect(redirected.header(name) == null);
    }
    try gt.run(&h, 2, &.{ "api", "files", "--sudo", "bob\r\nx: y" });
    try h.env.put("GITEA_TOKEN", "a\nb");
    try gt.run(&h, 4, &.{ "api", "files" });
    try std.testing.expectEqual(1, h.mock.requests.items.len);
}

test "gt api redacts debug, dry-run and included headers without losing pagination" {
    const raw = "HTTP/1.1 200 OK\r\nSet-Cookie: private\r\nLink: <https://x/a?page=2&sig=private>; rel=\"next\", <https://x/a?token=private&page=1>; rel=\"prev\"\r\nX-Total-Count: 2\r\nConnection: close\r\nContent-Length: 2\r\n\r\n[]";
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/files", .raw = raw }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "api", "files?%74oken=private", "--debug", "--include" });
    try h.expectErr("page=2&sig=REDACTED");
    try h.expectErr("token=REDACTED&page=1");
    try h.expectErr("X-Total-Count: 2");
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "private") == null);
    try gt.run(&h, 0, &.{ "api", "hooks?api_key=private", "--dry-run", "-f", "config[url]=https://x/private" });
    try h.expectOut("api_key=REDACTED");
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "private") == null);
}

test "gt api refuses pagination cycles and page number overflow" {
    const back = "HTTP/1.1 200 OK\r\nLink: <http://root.test" ++ issues ++ "?page=1>; rel=\"next\"\r\nConnection: close\r\nContent-Length: 2\r\n\r\n[]";
    const count = "HTTP/1.1 200 OK\r\nX-Total-Count: 2\r\nConnection: close\r\nContent-Length: 3\r\n\r\n[1]";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issues, .raw = first, .times = 1 },
        .{ .path = issues, .raw = back, .times = 1 },
        .{ .path = issues, .raw = count },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "api", "repos/o/r/issues?page=1", "--paginate" });
    try h.expectErr("repeats");
    try std.testing.expectEqual(2, h.mock.requests.items.len);
    try gt.run(&h, 1, &.{ "api", "repos/o/r/issues?page=18446744073709551615", "--paginate" });
    try h.expectErr("overflow");
}

test "gt api redacts header references and filters the dry run once" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/x", .raw = "HTTP/1.1 200 OK\r\nLink: <//name:private@host/path?page=1#private>; rel=\"next\"\r\nLocation: /ok#private\r\nConnection: close\r\nContent-Length: 2\r\n\r\n{}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "api", "x", "--include" });
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "private") == null);
    try h.expectErr("//host/path?page=1");
    try gt.run(&h, 0, &.{ "api", "x", "-X", "POST", "--dry-run", "--jq", ".requests[].method" });
    try h.expectOut("POST");
    try gt.run(&h, 2, &.{ "api", "x", "-X", "POST", "--sudo=" });
    try std.testing.expectEqual(0, h.mock.count(.POST, "/api/v1/x"));
}
