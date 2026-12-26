const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const repo = "/api/v1/repos/o/r";
const issue = repo ++ "/issues/1";
const pull = repo ++ "/issues/2";
const issue_body = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"open\",\"is_locked\":false,\"pin_order\":0,\"pull_request\":null}";
const pull_issue = "{\"id\":10,\"number\":2,\"title\":\"Two\",\"state\":\"open\",\"pull_request\":{\"merged\":false}}";
const comments =
    \\[{"id":4,"body":"mine","user":{"login":"me"},"html_url":"c4","issue_url":"http://x/o/r/issues/1","created_at":"2026-01-02T03:04:05Z"},
    \\ {"id":5,"body":"theirs","user":{"login":"bob"},"html_url":"c5","issue_url":"http://x/o/r/issues/1","created_at":"2026-01-02T03:04:05Z"}]
;

test "gt issue comment --edit-last changes the caller's last comment, and posts one when there is none" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = issue_body },
        .{ .path = issue ++ "/comments", .body = comments },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"Me\"}" },
        .{ .method = .PATCH, .path = repo ++ "/issues/comments/4", .body = "{\"id\":4,\"body\":\"new\",\"html_url\":\"c4\"}" },
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":6,\"body\":\"first\",\"html_url\":\"c6\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "comment", "1", "--edit-last", "--body", "new" });
    try std.testing.expectEqualStrings("", h.stdout());
    try std.testing.expectEqualStrings("{\"body\":\"new\"}", h.mock.lastBody(.PATCH, repo ++ "/issues/comments/4").?);
    try gt.run(&h, 1, &.{ "issue", "comment", "1", "--edit-last", "--body", "new", "--sudo", "carol" });
    try gt.run(&h, 0, &.{ "issue", "comment", "1", "--edit-last", "--create-if-none", "--body", "first", "--sudo", "carol" });
    try std.testing.expectEqualStrings("c6\n", h.stdout());
}

test "gt comment refuses what it cannot do before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "issue", "comment", "1" },
        &.{ "issue", "comment", "1", "--body", " " },
        &.{ "issue", "comment", "1", "--body", "a", "--editor" },
        &.{ "issue", "comment", "1", "--body", "a", "--create-if-none" },
        &.{ "issue", "comment", "1", "--delete-last" },
        &.{ "issue", "comment", "1", "--delete-last", "--yes", "--json", "id" },
        &.{ "pr", "comment", "-R", "o/r", "--body", "a" },
        &.{ "issue", "comment", "edit", "x", "--body", "a" },
        &.{ "issue", "attachment", "edit", "1", "2" },
        &.{ "issue", "attachment", "download", "1", "2", "-O", "-", "--clobber" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt pr comment refuses an issue, which the server would comment on" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue, .body = issue_body }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "comment", "1", "--body", "x" });
    try h.expectErr("is an issue, not a pull request");
}

test "gt pr comment finds the open pull request of a branch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/pulls", .body =
        \\[{"number":3,"head":{"ref":"feat","repo":{"full_name":"bob/r"}}},{"number":2,"head":{"ref":"feat","repo":{"full_name":"o/r"}}}]
        },
        .{ .path = pull, .body = pull_issue },
        .{ .method = .POST, .path = pull ++ "/comments", .status = 201, .body = "{\"id\":6,\"html_url\":\"c6\",\"issue_url\":\"\",\"pull_request_url\":\"http://x/o/r/pulls/2\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "comment", "o:feat", "--body", "x", "--json", "id,issue_number" });
    try std.testing.expectEqualStrings("{\"id\":6,\"issue_number\":2}\n", h.stdout());
    try gt.run(&h, 1, &.{ "pr", "comment", "feat", "--body", "x" });
    try h.expectErr("several open pull requests");
}

test "gt issue comment --attachment says which files were not attached" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = issue_body },
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":6,\"html_url\":\"c6\"}" },
        .{ .method = .POST, .path = repo ++ "/issues/comments/6/assets", .status = 422, .body = "{\"message\":\"no\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.tmp.dir.writeFile(h.ctx.io, .{ .sub_path = "note.txt", .data = "hi" });
    h.ctx.cwd = try h.path("");
    try gt.run(&h, 1, &.{ "issue", "comment", "1", "--body", "x", "--attachment", "note.txt" });
    try std.testing.expectEqualStrings("c6\n", h.stdout());
    try h.expectErr("the comment was created, but note.txt was not attached");
}

test "gt attachment download will not write outside the directory" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue ++ "/assets/3", .body = "{\"id\":3,\"name\":\"../evil\",\"uuid\":\"abc\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "issue", "attachment", "download", "1", "3" });
    try h.expectErr("as a file name");
}

test "gt issue lock sends Forgejo's name for the reason and leaves a locked issue alone" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = issue_body },
        .{ .path = pull, .body = "{\"number\":2,\"title\":\"Two\",\"is_locked\":true}" },
        .{ .method = .PUT, .path = issue ++ "/lock", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "lock", "1", "2", "--reason", "Spam", "--json", "number,locked" });
    try std.testing.expectEqualStrings("[{\"locked\":true,\"number\":1},{\"locked\":true,\"number\":2}]\n", h.stdout());
    try std.testing.expectEqualStrings("{\"reason\":\"Spam\"}", h.mock.lastBody(.PUT, issue ++ "/lock").?);
    try std.testing.expectEqual(0, h.mock.count(.PUT, pull ++ "/lock"));
}

test "gt timeline hides issues the account cannot read" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue ++ "/timeline", .body =
        \\[{"id":1,"type":"add_dependency","dependent_issue":{"number":7,"repository":{"full_name":"secret/x"}}},
        \\ {"id":2,"type":"add_dependency","dependent_issue":{"number":8,"repository":{"full_name":"o/r"}}},
        \\ {"id":3,"type":"modified_deadline","body":"2027-01-02|2027-01-01"},
        \\ {"id":4,"type":"label","body":"1","label":{"name":"bug"}}]
        },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "timeline", "1", "--json", "id,dependent_issue,old_deadline,label_added" });
    try std.testing.expectEqualStrings(
        \\[{"dependent_issue":null,"id":1,"label_added":null,"old_deadline":null},{"dependent_issue":"o/r#8","id":2,"label_added":null,"old_deadline":null},{"dependent_issue":null,"id":3,"label_added":null,"old_deadline":"2027-01-01"},{"dependent_issue":null,"id":4,"label_added":true,"old_deadline":null}]
        \\
    , h.stdout());
    try gt.run(&h, 0, &.{ "issue", "timeline", "1" });
    try h.expectOut("added label \"bug\"");
}

test "gt pr comment verifies the recorded base server and only falls through on a missing record" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo ++ "/pulls/7", .status = 500, .body = "{\"message\":\"lookup failed\"}", .times = 1 },
        .{ .path = repo ++ "/pulls/7", .status = 404, .body = "{}" },
        .{ .path = repo ++ "/pulls", .body = "[{\"number\":2,\"head\":{\"ref\":\"main\",\"repo\":{\"full_name\":\"o/r\"}}}]" },
        .{ .path = pull, .body = pull_issue },
        .{ .method = .POST, .path = pull ++ "/comments", .status = 201, .body = "{\"id\":6,\"html_url\":\"c6\",\"pull_request_url\":\"http://x/o/r/pulls/2\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "remote", "add", "mirror", "https://other.invalid/o/r.git" });
    try h.git(&.{ "-C", "work", "config", "branch.main.gitea-cli-pr", "7" });
    try h.git(&.{ "-C", "work", "config", "branch.main.gitea-cli-base-remote", "mirror" });
    const args = &.{ "pr", "comment", "--remote", "origin", "--body", "x" };
    try gt.run(&h, 0, args);
    try std.testing.expectEqual(0, h.mock.count(.GET, repo ++ "/pulls/7"));
    try h.git(&.{ "-C", "work", "config", "branch.main.gitea-cli-base-remote", "origin" });
    try gt.run(&h, 1, args);
    try h.expectErr("lookup failed");
    try std.testing.expectEqual(1, h.mock.count(.POST, pull ++ "/comments"));
    try gt.run(&h, 0, args);
    try std.testing.expectEqual(2, h.mock.count(.POST, pull ++ "/comments"));
    try std.testing.expectEqual(0, h.mock.count(.POST, repo ++ "/issues/7/comments"));
}
