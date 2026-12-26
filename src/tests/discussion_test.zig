const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const repo = "/api/v1/repos/owner/repo";
const issue = repo ++ "/issues/1";
const open = "{\"number\":1,\"title\":\"One\",\"state\":\"open\",\"html_url\":\"u\",\"is_locked\":false,\"pin_order\":0}";
const pull = "{\"number\":2,\"title\":\"Two\",\"state\":\"open\",\"html_url\":\"u\",\"is_locked\":true,\"pin_order\":1,\"head\":{\"ref\":\"f\",\"sha\":\"a\"},\"base\":{\"ref\":\"main\",\"sha\":\"b\"}}";

test "lock and pin change what is not so already" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .path = repo ++ "/pulls/2", .body = pull },
        .{ .method = .PUT, .path = issue ++ "/lock", .status = 204 },
        .{ .method = .POST, .path = issue ++ "/pin", .status = 204 },
        .{ .method = .DELETE, .path = repo ++ "/issues/2/pin", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "issue", "lock", "1", "-r", "Spam", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("{\"reason\":\"Spam\"}", h.mock.lastBody(.PUT, issue ++ "/lock").?);
    try h.expectRun(0, &.{ "issue", "pin", "1", "-R", "owner/repo" });
    try h.expectErr("Pinned issue #1 (One)");
    try h.expectRun(0, &.{ "issue", "unlock", "1", "-R", "owner/repo" });
    try h.expectErr("is not locked");
    try h.expectRun(0, &.{ "pr", "lock", "2", "-R", "owner/repo" });
    try h.expectErr("is already locked");
    try h.expectRun(0, &.{ "pr", "unpin", "2", "-R", "owner/repo" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, repo ++ "/issues/2/pin"));
}

test "comments are listed, changed and deleted by ID" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .path = issue ++ "/comments", .body = "[{\"id\":4,\"body\":\"Hello\\nthere\",\"user\":{\"login\":\"bob\"},\"created_at\":\"2026-09-29T09:00:00Z\"}]" },
        .{ .path = repo ++ "/issues/comments/4", .body = "{\"id\":4,\"body\":\"Hello\",\"pull_request_url\":\"\"}" },
        .{ .method = .PATCH, .path = repo ++ "/issues/comments/4", .body = "{}" },
        .{ .method = .DELETE, .path = repo ++ "/issues/comments/4", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "issue", "list-comments", "1", "-R", "owner/repo" });
    try h.expectOut("4\tbob\tHello");
    try h.expectRun(0, &.{ "issue", "edit-comment", "4", "-b", "New", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("{\"body\":\"New\"}", h.mock.lastBody(.PATCH, repo ++ "/issues/comments/4").?);
    try h.expectRun(1, &.{ "issue", "edit-comment", "4", "-R", "owner/repo" });
    try h.expectRun(1, &.{ "pr", "delete-comment", "4", "--yes", "-R", "owner/repo" });
    try h.expectErr("is not on a pull request");
    try h.expectRun(0, &.{ "issue", "delete-comment", "4", "--yes", "-R", "owner/repo" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, repo ++ "/issues/comments/4"));
}

test "timeline words what happened" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .path = issue ++ "/timeline", .body =
        \\[{"type":"label","body":"","label":{"name":"bug"},"user":{"login":"bob"},"created_at":"2026-09-29T09:00:00Z"},
        \\ {"type":"assignees","body":"","assignee":{"login":"eve"},"user":{"login":"bob"},"created_at":"2026-09-29T09:00:00Z"},
        \\ {"type":"close","body":"","user":{"login":"bob"},"created_at":"2026-09-29T09:00:00Z"}]
        },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "issue", "timeline", "1", "-R", "owner/repo" });
    try h.expectOut("removed label \"bug\"");
    try h.expectOut("assigned eve");
    try h.expectOut("close");
}

test "attachments are listed, downloaded, uploaded and deleted" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .path = issue ++ "/assets", .body = "[{\"id\":7,\"name\":\"a.txt\",\"size\":2,\"browser_download_url\":\"BASE/attachments/x\"},{\"id\":8,\"name\":\"b.png\",\"browser_download_url\":\"BASE/attachments/y\"}]" },
        .{ .path = "/attachments/x", .body = "hi" },
        .{ .method = .POST, .path = issue ++ "/assets", .status = 201, .body = "{\"id\":9,\"name\":\"a.txt\",\"browser_download_url\":\"http://f/9\"}" },
        .{ .method = .DELETE, .path = issue ++ "/assets/8", .status = 204 },
    }, .{});
    defer h.deinit();
    const a = h.arena.allocator();
    const routes = try a.dupe(Harness.Mock.Route, h.mock.routes);
    routes[1].body = try std.mem.replaceOwned(u8, a, routes[1].body, "BASE", try h.base());
    h.mock.routes = routes;
    const dir = try h.path("down");
    try h.expectRun(0, &.{ "issue", "attachment", "list", "1", "-R", "owner/repo" });
    try h.expectOut("7\ta.txt\t2 B");
    try h.expectRun(0, &.{ "issue", "attachment", "download", "1", "-p", "*.txt", "-D", dir, "-R", "owner/repo" });
    try h.expectRun(0, &.{ "issue", "attachment", "upload", "1", try h.path("down/a.txt"), "-R", "owner/repo" });
    try h.expectOut("http://f/9");
    try h.expectRun(0, &.{ "issue", "attachment", "delete", "1", "b.png", "--yes", "-R", "owner/repo" });
    try h.expectRun(1, &.{ "issue", "attachment", "delete", "1", "c.png", "--yes", "-R", "owner/repo" });
}

test "dependencies go both ways and across repositories" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .path = issue ++ "/dependencies", .body = "[{\"number\":3,\"title\":\"Three\",\"state\":\"open\",\"repository\":{\"full_name\":\"owner/repo\"}}]" },
        .{ .path = issue ++ "/blocks", .body = "[{\"number\":4,\"title\":\"Four\",\"state\":\"closed\",\"repository\":{\"full_name\":\"o/other\"}}]" },
        .{ .method = .POST, .path = issue ++ "/dependencies", .status = 201, .body = "{}" },
        .{ .method = .DELETE, .path = issue ++ "/blocks", .body = "{}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "issue", "dependency", "list", "1", "-R", "owner/repo" });
    try h.expectOut("Blocked by\t#3\topen\tThree\nBlocks\to/other#4\tclosed\tFour\n");
    try h.expectRun(0, &.{ "issue", "dependency", "add", "1", "--blocked-by", "3", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("{\"index\":3,\"owner\":\"owner\",\"repo\":\"repo\"}", h.mock.lastBody(.POST, issue ++ "/dependencies").?);
    try h.expectRun(0, &.{ "issue", "dependency", "remove", "1", "--blocks", "o/other#4", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("{\"index\":4,\"owner\":\"o\",\"repo\":\"other\"}", h.mock.lastBody(.DELETE, issue ++ "/blocks").?);
    try h.expectRun(1, &.{ "issue", "dependency", "add", "1", "-R", "owner/repo" });
}

test "discussion refuses another repository and validates every dependency before writing" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = open },
        .{ .method = .DELETE, .path = issue ++ "/dependencies", .body = "{}" },
    }, .{});
    defer h.deinit();
    const wrong = try std.fmt.allocPrint(h.ctx.alloc, "{s}/other/repo/pulls/1", .{try h.base()});
    try h.expectRun(1, &.{ "pr", "lock", wrong, "-R", "owner/repo" });
    try h.expectRun(1, &.{ "issue", "lock", "https://other.invalid/owner/repo/issues/1", "-R", "owner/repo" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try h.expectRun(1, &.{ "issue", "dependency", "remove", "1", "--blocked-by", "2", "--blocks", "https://other.invalid/owner/repo/issues/3", "-R", "owner/repo" });
    try h.expectErr("another server");
    try std.testing.expectEqual(0, h.mock.count(.DELETE, issue ++ "/dependencies"));
}
