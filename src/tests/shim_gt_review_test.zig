const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const pull = "/api/v1/repos/o/r/pulls/3";
const base = pull ++ "/reviews";
const pr = "{\"number\":3,\"state\":\"open\",\"user\":{\"login\":\"alice\"},\"head\":{\"sha\":\"abc\"}}";
const approval = "{\"id\":12,\"state\":\"APPROVED\",\"user\":{\"login\":\"alice\"},\"comments_count\":1}";
const draft = "{\"id\":15,\"state\":\"PENDING\",\"user\":{\"login\":\"me\"},\"body\":\"my draft\",\"comments_count\":1}";
const posted = "{\"id\":15,\"state\":\"COMMENT\",\"user\":{\"login\":\"me\"},\"body\":\"my draft\"}";
const entry = "{\"id\":34,\"pull_request_review_id\":12,\"user\":{\"login\":\"bob\"},\"path\":\"a.zig\",\"position\":3,\"body\":\"why?\"}";

test "gt pr review protects drafts and requires a single review type" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pull, .body = pr },
        .{ .path = base, .body = "[" ++ approval ++ "," ++ draft ++ "]" },
        .{ .path = base ++ "/12", .body = approval },
        .{ .path = base ++ "/15", .body = draft },
        .{ .path = base ++ "/17", .body = "{\"id\":17,\"state\":\"PENDING\",\"user\":{\"login\":\"alice\"}}" },
        .{ .path = base ++ "/15", .method = .POST, .body = posted },
        .{ .path = base, .method = .POST, .body = approval },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "pr", "review", "3", "--approve", "--comment" });
    try gt.run(&h, 2, &.{ "pr", "review", "create", "3", "--approve" });
    try gt.run(&h, 1, &.{ "pr", "review", "submit", "3", "17", "--approve" });
    try gt.run(&h, 1, &.{ "pr", "review", "submit", "3", "12", "--approve" });
    try std.testing.expectEqual(0, h.mock.count(.POST, base));
    try gt.run(&h, 0, &.{ "pr", "review", "submit", "3", "--comment", "--json", "author,body,state" });
    try std.testing.expectEqualStrings("{\"author\":\"me\",\"body\":\"my draft\",\"state\":\"COMMENT\"}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"event\":\"COMMENT\",\"body\":\"my draft\"}", h.mock.lastBody(.POST, base ++ "/15").?);
    try gt.run(&h, 0, &.{ "pr", "review", "3", "--approve", "-y", "--json", "id" });
    try std.testing.expectEqual(1, h.mock.count(.POST, base));
}

test "gt pr review comments omit drafts and replies stay on the selected line" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = base, .body = "[" ++ approval ++ "," ++ draft ++ "]" },
        .{ .path = base ++ "/12/comments", .body = "[" ++ entry ++ "]" },
        .{ .path = "/swagger.v1.json", .body = "{\"paths\":{}}" },
        .{ .path = base ++ "/12/comments", .method = .POST, .body = entry },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "review", "list", "3", "--json", "id", "--limit", "1" });
    try std.testing.expectEqualStrings("[{\"id\":12}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "pr", "review", "comments", "3", "--json", "author,id,line,path,review_id" });
    try std.testing.expectEqualStrings("[{\"author\":\"bob\",\"id\":34,\"line\":3,\"path\":\"a.zig\",\"review_id\":12}]\n", h.stdout());
    try std.testing.expectEqual(0, h.mock.count(.GET, base ++ "/15/comments"));
    try gt.run(&h, 1, &.{ "pr", "review", "reply", "3", "35", "-b", "no" });
    try std.testing.expectEqual(0, h.mock.count(.POST, base ++ "/12/comments"));
    try gt.run(&h, 0, &.{ "pr", "review", "reply", "3", "34", "-b", "ok" });
    try std.testing.expectEqualStrings("{\"path\":\"a.zig\",\"body\":\"ok\",\"new_position\":3,\"old_position\":0}", h.mock.lastBody(.POST, base ++ "/12/comments").?);
}

test "gt pr review checks inline comments against the selected side of the diff" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pull, .body = pr },
        .{ .path = pull ++ ".diff", .body = "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1,2 @@\n-a\n+b\n+c\n" },
        .{ .path = base, .body = "[]" },
        .{ .path = base, .method = .POST, .body = draft },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const argv = &[_][]const u8{ "pr", "review", "3", "--pending", "--comments-file", "inline.json" };
    for ([_][]const u8{ "{}", "[{\"path\":\"a\",\"body\":\"x\",\"old_position\":2}]", "[{\"path\":\"a\",\"body\":\"x\",\"new_position\":1,\"old_position\":1}]" }) |invalid| {
        try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "inline.json", .data = invalid });
        try gt.run(&h, 2, argv);
        try gt.run(&h, 2, argv ++ &[_][]const u8{ "--commit", "abc" });
    }
    try std.testing.expectEqual(0, h.mock.count(.POST, base));
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "inline.json", .data = "[{\"path\":\"a\",\"body\":\"x\",\"new_position\":2}]" });
    try gt.run(&h, 2, argv ++ &[_][]const u8{ "--commit", "def" });
    try gt.run(&h, 0, argv);
    try std.testing.expectEqual(1, h.mock.count(.POST, base));
}

test "gt pr review targets, dismissals and deletion check IDs and confirmation" {
    var h: Harness = undefined;
    const requested = pull ++ "/requested_reviewers";
    try h.init(&.{
        .{ .path = pull, .body = pr },
        .{ .path = requested, .method = .POST, .status = 201 },
        .{ .path = requested, .method = .DELETE, .status = 204 },
        .{ .path = base ++ "/12", .body = approval },
        .{ .path = base ++ "/12/dismissals", .method = .POST, .body = approval },
        .{ .path = base ++ "/12", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "pr", "review", "request", "3", "-r", "other/team" });
    try gt.run(&h, 0, &.{ "pr", "review", "request", "3", "-r", "bob", "--json", "number" });
    try std.testing.expectEqualStrings("{\"reviewers\":[\"bob\"]}", h.mock.lastBody(.POST, requested).?);
    try gt.run(&h, 0, &.{ "pr", "review", "cancel-request", "3", "-r", "bob" });
    try gt.run(&h, 0, &.{ "pr", "review", "view", "3", "12", "--json", "id" });
    try gt.run(&h, 2, &.{ "pr", "review", "dismiss", "3", "12", "-b", "stale" });
    try gt.run(&h, 0, &.{ "pr", "review", "dismiss", "3", "12", "-b", "stale", "-y" });
    try gt.run(&h, 0, &.{ "pr", "review", "delete", "3", "12", "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, base ++ "/12"));
    try gt.run(&h, 0, &.{ "pr", "review", "delete", "3", "12", "-y" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, base ++ "/12"));
}

const replies = pull ++ "/comments/34/replies";
const conversation = "/api/v1/repos/o/r/pulls/comments/34/";
const thread_api =
    \\{"paths":{
    \\  "/repos/{owner}/{repo}/pulls/{index}/comments/{id}/replies":{"post":{}},
    \\  "/repos/{owner}/{repo}/pulls/comments/{id}/resolve":{"post":{}},
    \\  "/repos/{owner}/{repo}/pulls/comments/{id}/unresolve":{"post":{}}
    \\}}
;

test "gt pr review uses threaded replies and resolves only comments belonging to the selected PR" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/swagger.v1.json", .body = thread_api },
        .{ .path = base, .body = "[" ++ approval ++ "]" },
        .{ .path = base ++ "/12/comments", .body = "[" ++ entry ++ "]" },
        .{ .path = replies, .method = .POST, .body = "{\"id\":80,\"body\":\"yes\"}" },
        .{ .path = conversation ++ "resolve", .method = .POST, .status = 204 },
        .{ .path = conversation ++ "unresolve", .method = .POST, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "review", "reply", "3", "34", "-b", "yes", "--json", "id,body" });
    try std.testing.expectEqualStrings("{\"body\":\"yes\",\"id\":80}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"body\":\"yes\"}", h.mock.lastBody(.POST, replies).?);
    try gt.run(&h, 1, &.{ "pr", "review", "resolve", "3", "35" });
    try std.testing.expectEqual(0, h.mock.count(.POST, "/api/v1/repos/o/r/pulls/comments/35/resolve"));
    try gt.run(&h, 0, &.{ "pr", "review", "resolve", "3", "34", "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.POST, conversation ++ "resolve"));
    try gt.run(&h, 0, &.{ "pr", "review", "resolve", "3", "34" });
    try gt.run(&h, 2, &.{ "pr", "review", "unresolve", "3_4" });
    try gt.run(&h, 0, &.{ "pr", "review", "unresolve", "#34" });
    try std.testing.expectEqual(1, h.mock.count(.POST, conversation ++ "resolve"));
    try std.testing.expectEqual(1, h.mock.count(.POST, conversation ++ "unresolve"));
}

test "gt pr review never retries a failed threaded reply as a new comment" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/version", .body = "{\"version\":\"18.0.0+gitea-1.22.0\"}" },
        .{ .path = "/swagger.v1.json", .status = 404, .body = "{}" },
        .{ .path = base, .body = "[" ++ approval ++ "]" },
        .{ .path = base ++ "/12/comments", .body = "[" ++ entry ++ "]" },
        .{ .path = replies, .method = .POST, .status = 404, .body = "{}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "review", "reply", "3", "34", "-b", "ok" });
    try std.testing.expectEqual(1, h.mock.count(.POST, replies));
    try std.testing.expectEqual(0, h.mock.count(.POST, base ++ "/12/comments"));
}
