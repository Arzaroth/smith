const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const repo = "/api/v1/repos/o/r";
const commit =
    \\{"sha":"0123456789012345678901234567890123456789","html_url":"http://x/c","author":{"login":"ann"},"commit":{"message":"m\n","author":{"name":"Ann","email":"a@x","date":"2026-01-02T03:04:05Z"}},"files":[{"filename":"a.txt"}],"parents":[{"sha":"p"}]}
;
const sha = "0123456789012345678901234567890123456789";

test "commit list asks for the details its fields need, and an empty repository has none" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/commits", .query = "sha=dev&stat=false&files=true&verification=false", .body = "[" ++ commit ++ "]" },
        .{ .path = "/api/v1/repos/o/hollow/commits", .status = 409, .body = "{\"message\":\"Git Repository is empty.\"}" },
        .{ .path = repo ++ "/commits", .query = "path=gone", .status = 404 },
        .{ .path = repo ++ "/commits", .query = "sha=nope", .status = 404 },
        .{ .path = repo ++ "/commits", .body = "[]" },
        .{ .path = repo, .body = "{}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "commit", "list", "dev", "--json", "files,author_login,committer_login" });
    try std.testing.expectEqualStrings("[{\"author_login\":\"ann\",\"committer_login\":null,\"files\":[\"a.txt\"]}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "commit", "list", "--repo", "o/hollow", "--json", "sha" });
    try std.testing.expectEqualStrings("[]\n", h.stdout());
    try std.testing.expectEqualStrings("", h.stderr());
    try gt.run(&h, 0, &.{ "commit", "list", "--path", "gone", "--json", "sha" });
    try std.testing.expectEqualStrings("[]\n", h.stdout());
    try gt.run(&h, 1, &.{ "commit", "list", "nope", "--json", "sha" });
    try gt.run(&h, 1, &.{ "commit", "list", "nope", "--path", "gone", "--json", "sha" });
}

test "commit diff summarizes and narrows the server's diff" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/git/commits/dev", .body = commit },
        .{ .path = repo ++ "/git/commits/" ++ sha ++ ".diff", .body = "diff --git a/a b/a\nnew file mode 100644\n--- /dev/null\n+++ b/a\n@@ -0,0 +1 @@\n+x\ndiff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +0,0 @@\n-y\n", .content_type = "text/plain" },
        .{ .path = repo ++ "/git/commits/" ++ sha ++ ".patch", .body = "From x\n", .content_type = "text/plain" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "commit", "diff", "dev", "--name-status" });
    try std.testing.expectEqualStrings("A\ta\nM\tb\n", h.stdout());
    try gt.run(&h, 0, &.{ "commit", "diff", "dev", "--exclude", "a" });
    try std.testing.expectEqualStrings("diff --git a/b b/b\n--- a/b\n+++ b/b\n@@ -1 +0,0 @@\n-y\n", h.stdout());
    try gt.run(&h, 0, &.{ "commit", "diff", "dev", "--patch" });
    try std.testing.expectEqualStrings("From x\n", h.stdout());
    try gt.run(&h, 2, &.{ "commit", "diff", "dev", "--patch", "--stat" });
}

test "commit status keeps the last report of each check and exits as they came out" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/git/commits/dev", .body = commit },
        .{ .path = repo ++ "/commits/" ++ sha ++ "/statuses", .body = "[{\"id\":1,\"context\":\"b\",\"status\":\"failure\"},{\"id\":3,\"context\":\"b\",\"status\":\"pending\",\"target_url\":\"/o/r/actions\"},{\"id\":2,\"context\":\"a\",\"status\":\"success\"}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 8, &.{ "commit", "status", "dev", "--json", "name,state,url" });
    const want = try std.fmt.allocPrint(h.arena.allocator(), "[{{\"name\":\"a\",\"state\":\"success\",\"url\":\"\"}},{{\"name\":\"b\",\"state\":\"pending\",\"url\":\"{s}/o/r/actions\"}}]\n", .{try h.base()});
    try std.testing.expectEqualStrings(want, h.stdout());
}

test "commit compare takes either form and refuses two dots" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = repo ++ "/compare/a...b", .body = "{\"total_commits\":1,\"commits\":[" ++ commit ++ "]}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "commit", "compare", "a...b", "--json", "base,head,total_commits,merge_base_commit" });
    try std.testing.expectEqualStrings("{\"base\":\"a\",\"head\":\"b\",\"merge_base_commit\":null,\"total_commits\":1}\n", h.stdout());
    try gt.run(&h, 0, &.{ "commit", "compare", "a", "b" });
    for ([_][]const u8{ "a", "a..b", "a...", "...b" }) |bad| try gt.run(&h, 2, &.{ "commit", "compare", bad });
}

test "commit compare and status reject malformed JSON rows" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/compare/a...b", .body = "null" },
        .{ .path = repo ++ "/git/commits/dev", .body = commit },
        .{ .path = repo ++ "/commits/" ++ sha ++ "/statuses", .body = "[null]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "commit", "compare", "a...b" });
    try gt.run(&h, 1, &.{ "commit", "status", "dev" });
}
