const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const repo = "/api/v1/repos/o/r";
const pulls = repo ++ "/pulls";
const head_sha = "1111111111111111111111111111111111111111";
const settings = "{\"full_name\":\"o/r\",\"default_branch\":\"main\",\"default_merge_style\":\"merge\",\"allow_merge_commits\":true,\"allow_squash_merge\":true}";

fn pull(comptime number: []const u8, comptime title: []const u8, comptime rest: []const u8) []const u8 {
    return "{\"id\":2" ++ number ++ ",\"number\":" ++ number ++ ",\"title\":\"" ++ title ++ "\",\"user\":{\"login\":\"alice\"}," ++
        "\"html_url\":\"http://forge.test/o/r/pulls/" ++ number ++ "\",\"merge_base\":\"old\"," ++
        "\"head\":{\"label\":\"topic\",\"ref\":\"topic\",\"sha\":\"" ++ head_sha ++ "\",\"repo\":{\"full_name\":\"o/r\",\"permissions\":{\"push\":true}}}," ++
        "\"base\":{\"label\":\"main\",\"ref\":\"main\",\"sha\":\"base\",\"repo\":{\"full_name\":\"o/r\"}}" ++ rest ++ "}";
}

const open = pull("1", "One", ",\"state\":\"open\"");
const second = pull("2", "Two", ",\"state\":\"open\"");
const closed = pull("1", "One", ",\"state\":\"closed\"");
const merged = pull("1", "One", ",\"state\":\"closed\",\"merged\":true");
const draft = pull("1", "WIP: One", ",\"state\":\"open\",\"draft\":true");
const own_ref = "[{\"ref\":\"refs/pull/1/head\",\"object\":{\"sha\":\"" ++ head_sha ++ "\"}}]";

test "gt pr close takes a number, a URL or a branch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls, .query = "state=open", .body = "[" ++ open ++ "," ++ second ++ "]", .times = 1 },
        .{ .path = pulls, .query = "state=open", .body = "[" ++ open ++ "]" },
        .{ .path = pulls ++ "/1", .body = open },
        .{ .method = .PATCH, .path = pulls ++ "/1", .body = closed },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "close", "topic" });
    try h.expectErr("several open pull requests in o/r (#1, #2)");
    for ([_][]const u8{ "topic", "o:topic", "1", "#1", "o/r#1" }) |arg| {
        try gt.run(&h, 0, &.{ "pr", "close", arg, "--json", "number,state" });
        try expectEqualStrings("{\"number\":1,\"state\":\"closed\"}\n", h.stdout());
    }
    try expectEqualStrings("{\"milestone\":0,\"state\":\"closed\"}", h.mock.lastBody(.PATCH, pulls ++ "/1").?);
    try gt.run(&h, 2, &.{ "pr", "close", "a/b/c#x" });
    try gt.run(&h, 2, &.{ "pr", "close", " " });
}

test "gt pr close --delete-branch keeps a head that has more commits" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .method = .PATCH, .path = pulls ++ "/1", .body = closed },
        .{ .path = repo ++ "/git/refs/pull/1/head", .body = "[{\"object\":{\"sha\":\"2222\"}}]", .times = 1 },
        .{ .path = repo ++ "/git/refs/pull/1/head", .body = own_ref },
        .{ .path = pulls, .query = "state=open", .body = "[]" },
        .{ .method = .DELETE, .path = repo ++ "/branches/topic", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "close", "1", "-d", "--json", "head_remote_deleted" });
    try expectEqualStrings("{\"head_remote_deleted\":false}\n", h.stdout());
    try h.expectErr("Kept remote and local branch topic: it has commits that are not in pull request #1");
    try expectEqual(0, h.mock.count(.DELETE, repo ++ "/branches/topic"));
    try gt.run(&h, 0, &.{ "pr", "close", "1", "-d", "--json", "head_remote_deleted" });
    try expectEqualStrings("{\"head_remote_deleted\":true}\n", h.stdout());
}

test "gt pr close and reopen leave a merged pull request alone" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = pulls ++ "/1", .body = merged }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "close", "1" });
    try gt.run(&h, 1, &.{ "pr", "reopen", "1" });
    try h.expectErr("is already merged; it cannot be reopened");
}

test "gt pr ready changes the title only when the state differs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = draft },
        .{ .method = .PATCH, .path = pulls ++ "/1", .body = open },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "ready", "1", "--undo" });
    try h.expectErr("is already a draft");
    try expectEqual(0, h.mock.count(.PATCH, pulls ++ "/1"));
    try gt.run(&h, 0, &.{ "pr", "ready", "1", "--json", "draft,title" });
    try expectEqualStrings("{\"draft\":false,\"title\":\"One\"}\n", h.stdout());
    try expectEqualStrings("{\"milestone\":0,\"title\":\"One\"}", h.mock.lastBody(.PATCH, pulls ++ "/1").?);
}

test "gt pr delete needs --yes without a terminal" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .method = .DELETE, .path = repo ++ "/issues/1", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "pr", "delete", "1" });
    try expectEqual(0, h.mock.count(.DELETE, repo ++ "/issues/1"));
    try gt.run(&h, 0, &.{ "pr", "delete", "1", "--yes" });
    try expectEqual(1, h.mock.count(.DELETE, repo ++ "/issues/1"));
}

test "gt pr update-branch names a conflict and an update there is no need for" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .path = repo, .body = settings },
        .{ .method = .POST, .path = pulls ++ "/1/update", .status = 409, .body = "{}", .times = 1 },
        .{ .method = .POST, .path = pulls ++ "/1/update", .status = 500, .body = "{\"message\":\"HeadBranch of PR 1 is up to date\"}", .times = 1 },
        .{ .method = .POST, .path = pulls ++ "/1/update", .body = "" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "update-branch", "1" });
    try h.expectErr("its head branch topic conflicts with main");
    try gt.run(&h, 0, &.{ "pr", "update-branch", "1" });
    try h.expectErr("already up to date with main");
    try gt.run(&h, 0, &.{ "pr", "update-branch", "1", "--json", "number" });
    try expectEqualStrings("{\"number\":1}\n", h.stdout());
    try gt.run(&h, 1, &.{ "pr", "update-branch", "1", "--rebase" });
    try h.expectErr("rebase updates are disabled in o/r");
}

test "gt pr merge sends the method, message and head it was shown" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open, .times = 1 },
        .{ .path = pulls ++ "/1", .body = merged },
        .{ .path = repo, .body = settings },
        .{ .method = .POST, .path = pulls ++ "/1/merge", .body = "" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "merge", "1", "--squash", "-t", "Subject", "-b", "Body", "--yes", "--json", "merged" });
    try expectEqualStrings("{\"merged\":true}\n", h.stdout());
    try expectEqualStrings("{\"Do\":\"squash\",\"MergeTitleField\":\"Subject\",\"MergeMessageField\":\"Body\",\"delete_branch_after_merge\":false,\"force_merge\":false,\"head_commit_id\":\"" ++ head_sha ++ "\",\"merge_when_checks_succeed\":false}", h.mock.lastBody(.POST, pulls ++ "/1/merge").?);
    try gt.run(&h, 0, &.{ "pr", "merge", "1", "--yes" });
    try h.expectErr("is already merged");
}

test "gt pr merge exits 6 when the head is not the expected one" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .path = repo, .body = settings },
        .{ .method = .POST, .path = pulls ++ "/1/merge", .status = 409, .body = "{\"message\":\"head out of date\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 6, &.{ "pr", "merge", "1", "--match-head-commit", "2222222", "--yes" });
    try expectEqual(0, h.mock.count(.POST, pulls ++ "/1/merge"));
    try gt.run(&h, 6, &.{ "pr", "merge", "1", "--match-head-commit", "1111111", "--yes" });
}

test "gt pr merge refuses combinations before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "pr", "merge", "1", "--merge", "--squash" },
        &.{ "pr", "merge", "1", "--rebase", "-t", "x" },
        &.{ "pr", "merge", "1", "--auto", "--admin" },
        &.{ "pr", "merge", "1", "--disable-auto", "--auto" },
        &.{ "pr", "merge", "1", "--commit", "1234567" },
        &.{ "pr", "merge", "1", "--method", "manually-merged" },
        &.{ "pr", "merge", "1", "--match-head-commit", "xyz" },
    }) |argv| try gt.run(&h, 2, argv);
    try expectEqual(0, h.mock.requests.items.len);
}

test "gt pr merge --disable-auto cancels what was scheduled" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .method = .DELETE, .path = pulls ++ "/1/merge", .status = 204, .times = 1 },
        .{ .method = .DELETE, .path = pulls ++ "/1/merge", .status = 404 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "merge", "1", "--disable-auto" });
    try expectEqualStrings("", h.stderr());
    try gt.run(&h, 0, &.{ "pr", "merge", "1", "--disable-auto" });
    try h.expectErr("No merge is scheduled");
}

const statuses = repo ++ "/commits/" ++ head_sha ++ "/statuses";
const pending = "[{\"id\":2,\"context\":\"build\",\"status\":\"pending\"},{\"id\":1,\"context\":\"lint\",\"status\":\"success\"}]";
const passed = "[{\"id\":3,\"context\":\"build\",\"status\":\"success\"},{\"id\":1,\"context\":\"lint\",\"status\":\"success\"}]";

test "gt pr checks exits 8 while pending and --watch waits for the end" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .path = statuses, .body = pending, .times = 2 },
        .{ .path = statuses, .body = passed },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 8, &.{ "pr", "checks", "1", "--json", "name,state" });
    try expectEqualStrings("[{\"name\":\"build\",\"state\":\"pending\"},{\"name\":\"lint\",\"state\":\"success\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "pr", "checks", "1", "--watch", "--interval", "1s", "--json", "state" });
    try expectEqualStrings("[{\"state\":\"success\"},{\"state\":\"success\"}]\n", h.stdout());
    try gt.run(&h, 2, &.{ "pr", "checks", "1", "--interval", "1s" });
}

test "gt pr diff narrows and summarizes" {
    const text = "diff --git a/a.zig b/a.zig\nindex 1..2 100644\n--- a/a.zig\n+++ b/a.zig\n@@ -1 +1,2 @@\n-x\n+y\n+z\ndiff --git a/docs/b.md b/docs/b.md\nnew file mode 100644\n--- /dev/null\n+++ b/docs/b.md\n@@ -0,0 +1 @@\n+b\n";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1.diff", .body = text },
        .{ .path = pulls ++ "/1.patch", .body = "From x\n" },
        .{ .path = pulls ++ "/1/files", .body = "[{\"filename\":\"a.zig\"},{\"filename\":\"docs/b.md\"}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "diff", "1" });
    try expectEqualStrings(text, h.stdout());
    try gt.run(&h, 0, &.{ "pr", "diff", "1", "--name-only" });
    try expectEqualStrings("a.zig\ndocs/b.md\n", h.stdout());
    try gt.run(&h, 0, &.{ "pr", "diff", "1", "--name-status" });
    try expectEqualStrings("M\ta.zig\nA\tdocs/b.md\n", h.stdout());
    try gt.run(&h, 0, &.{ "pr", "diff", "1", "--patch" });
    try expectEqualStrings("From x\n", h.stdout());
    try gt.run(&h, 2, &.{ "pr", "diff", "1", "--patch", "--stat" });
}

test "gt pr create sends everything it was given and prints the URL" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = settings },
        .{ .path = repo ++ "/labels", .body = "[{\"id\":5,\"name\":\"bug\"}]" },
        .{ .path = repo ++ "/milestones", .body = "[{\"id\":7,\"title\":\"v1\"}]" },
        .{ .path = "/api/v1/users/bob", .body = "{\"login\":\"bob\"}" },
        .{ .path = "/api/v1/users/me", .body = "{\"login\":\"me\"}" },
        .{ .method = .POST, .path = pulls, .status = 201, .body = open },
        .{ .method = .POST, .path = pulls ++ "/1/requested_reviewers", .status = 201, .body = "[]" },
        .{ .path = pulls ++ "/1", .body = open },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "create", "--head", "topic", "--title", "One", "-b", "Text", "--draft", "-l", "bug", "-m", "v1", "-a", "@me", "-r", "bob" });
    try expectEqualStrings("http://forge.test/o/r/pulls/1\n", h.stdout());
    const sent = h.mock.lastBody(.POST, pulls).?;
    for ([_][]const u8{ "\"title\":\"WIP: One\"", "\"body\":\"Text\"", "\"head\":\"topic\"", "\"base\":\"main\"", "\"labels\":[5]", "\"milestone\":7", "\"assignees\":[\"me\"]" }) |part| {
        if (std.mem.indexOf(u8, sent, part) == null) {
            std.debug.print("{s} is not in {s}\n", .{ part, sent });
            return error.TestExpectedField;
        }
    }
    try expectEqualStrings("{\"reviewers\":[\"bob\"]}", h.mock.lastBody(.POST, pulls ++ "/1/requested_reviewers").?);
}

test "gt pr create fails before writing when a name is unknown" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = settings },
        .{ .path = repo ++ "/labels", .body = "[]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "pr", "create", "--head", "topic", "--title", "One", "-l", "nosuch" });
    try gt.run(&h, 1, &.{ "pr", "create", "--head", "topic", "--title", "One", "--project", "Board" });
    try h.expectErr("project assignment is unavailable");
    try gt.run(&h, 2, &.{ "pr", "create", "--head", "topic", "--title", "" });
    try gt.run(&h, 2, &.{ "pr", "create" });
    try expectEqual(0, h.mock.count(.POST, pulls));
}

test "gt pr edit preserves the host in --repo when a selection names only the repository" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 4, &.{ "pr", "edit", "o/r#1", "-R", "elsewhere.invalid/o/r", "--title", "Renamed" });
    try gt.run(&h, 2, &.{ "pr", "edit", "https://third.invalid/o/r/pulls/1", "-R", "elsewhere.invalid/o/r", "--title", "Renamed" });
    try expectEqual(0, h.mock.requests.items.len);
}

test "gt pr create requires every push URL to name the intended repository" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/o/r", .body = "{\"ssh_url\":\"ssh://git@127.0.0.1:2222/o/r.git\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "o", "r");
    const tool = @import("../shim/Tool.zig").byName("gt").?;
    const inv = try @import("../shim/surface.zig").parse(h.ctx.alloc, tool.grammar, &.{ "pr", "create" }, h.ctx.err);
    var place = try @import("../shim/gt_target.zig").repository(&h.ctx, &inv, null);
    const clone: @import("../shim/gt_pull_git.zig") = .{ .ctx = &h.ctx, .place = &place };
    try clone.checkPush("origin", "o/r");
    try h.git(&.{ "-C", "work", "config", "--add", "remote.origin.pushurl", try std.fmt.allocPrint(h.ctx.alloc, "{s}/o/r.git", .{try h.base()}) });
    try h.git(&.{ "-C", "work", "config", "--add", "remote.origin.pushurl", "https://other.invalid/o/r.git" });
    try std.testing.expectError(error.Reported, clone.checkPush("origin", "o/r"));
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", "http://127.0.0.1/o/r.git" });
    try std.testing.expectError(error.Reported, clone.checkPush("origin", "o/r"));
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", try std.fmt.allocPrint(h.ctx.alloc, "{s}/other/o/r.git", .{try h.base()}) });
    try std.testing.expectError(error.Reported, clone.checkPush("origin", "o/r"));
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", "ssh://git@127.0.0.1:2223/o/r.git" });
    try std.testing.expectError(error.Reported, clone.checkPush("origin", "o/r"));
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", "ssh://git@127.0.0.1:2222/o/r.git" });
    try clone.checkPush("origin", "o/r");
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", "../elsewhere" });
    try std.testing.expectError(error.Reported, clone.checkPush("origin", "o/r"));
}

test "gt pr checks watch refreshes protection when the base changes under an unchanged head" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open, .times = 1 },
        .{ .path = pulls ++ "/1", .body = "{\"number\":1,\"head\":{\"sha\":\"" ++ head_sha ++ "\"},\"base\":{\"ref\":\"stable\"}}" },
        .{ .path = repo ++ "/branches/main", .body = "{\"enable_status_check\":true,\"status_check_contexts\":[\"build\"]}" },
        .{ .path = repo ++ "/branches/stable", .body = "{\"enable_status_check\":true,\"status_check_contexts\":[\"lint\"]}" },
        .{ .path = statuses, .body = passed },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "pr", "checks", "1", "--watch", "--required", "--interval", "1s", "--timeout", "6s", "--json", "name" });
    try expectEqualStrings("[{\"name\":\"lint\"}]\n", h.stdout());
    try expectEqual(1, h.mock.count(.GET, repo ++ "/branches/main"));
    try expectEqual(1, h.mock.count(.GET, repo ++ "/branches/stable"));
}

test "gt pr checks uses the last partial interval when the timeout precedes the next poll" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls ++ "/1", .body = open },
        .{ .path = statuses, .body = pending, .times = 1 },
        .{ .path = statuses, .body = passed },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const start = std.Io.Clock.awake.now(h.ctx.io);
    try gt.run(&h, 1, &.{ "pr", "checks", "1", "--watch", "--timeout", "1s" });
    try h.expectErr("timed out after 1s");
    try std.testing.expect(start.durationTo(std.Io.Clock.awake.now(h.ctx.io)).toMilliseconds() >= 950);
    try expectEqual(1, h.mock.count(.GET, statuses));
}

test "gt pr create refuses AGit identities that the push cannot enforce" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "pr", "create", "--agit", "--head", "alice:topic", "--base", "main", "--title", "One" });
    try h.expectErr("without an owner");
    try gt.run(&h, 2, &.{ "pr", "create", "--agit", "--head", "topic", "--sudo", "alice", "--title", "One" });
    try h.expectErr("cannot impersonate");
    try expectEqual(0, h.mock.requests.items.len);
}

test "gt pr create does not fill a remote pull request from an unrelated clone" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = settings },
        .{ .method = .POST, .path = pulls, .status = 201, .body = open },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "other", "project");
    try h.git(&.{ "-C", "work", "switch", "-c", "topic" });
    try h.git(&.{ "-C", "work", "commit", "-q", "--allow-empty", "-m", "Unrelated subject", "-m", "Unrelated body" });
    try gt.run(&h, 0, &.{ "pr", "create", "-R", "o/r", "--head", "topic", "--base", "main" });
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, pulls).?, "Unrelated") == null);
}

test "gt pr create stops at a failed existing pull request lookup before asking to push" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = "{\"default_branch\":\"main\",\"permissions\":{\"push\":true}}" },
        .{ .path = repo ++ "/branches/main", .body = "{}" },
        .{ .path = pulls ++ "/main/topic", .status = 500, .body = "{\"message\":\"lookup unavailable\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "switch", "-c", "topic" });
    try h.git(&.{ "-C", "work", "commit", "-q", "--allow-empty", "-m", "Change" });
    try gt.run(&h, 1, &.{ "pr", "create", "--head", "topic", "--base", "main", "--title", "One" });
    try h.expectErr("lookup unavailable");
    try expectEqual(0, h.mock.count(.POST, pulls));
}

test "gt pr close does not fall back to another repository's branch with the same name" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = settings },
        .{ .path = pulls, .query = "state=open", .body = "[" ++ open ++ "]" },
        .{ .path = pulls, .query = "state=closed", .body = "[]" },
        .{ .path = pulls ++ "/1", .body = open },
        .{ .method = .PATCH, .path = pulls ++ "/1", .body = closed },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "alice", "fork");
    try h.git(&.{ "-C", "work", "switch", "-c", "topic" });
    try h.git(&.{ "-C", "work", "config", "branch.topic.pushRemote", "origin" });
    try gt.run(&h, 1, &.{ "pr", "close" });
    try h.expectErr("no open pull request");
    try expectEqual(0, h.mock.count(.PATCH, pulls ++ "/1"));
}

test "gt pr deletion requires the selected base remote to have the branch to switch to" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "alice", "fork");
    try h.git(&.{ "-C", "work", "remote", "add", "upstream", try std.fmt.allocPrint(h.ctx.alloc, "{s}/o/r.git", .{try h.base()}) });
    try h.git(&.{ "-C", "work", "update-ref", "refs/remotes/origin/stable", "HEAD" });
    const tool = @import("../shim/Tool.zig").byName("gt").?;
    const inv = try @import("../shim/surface.zig").parse(h.ctx.alloc, tool.grammar, &.{ "pr", "close" }, h.ctx.err);
    var place = try @import("../shim/gt_target.zig").repository(&h.ctx, &inv, null);
    const Clone = @import("../shim/gt_pull_git.zig");
    const clone: Clone = .{ .ctx = &h.ctx, .place = &place };
    try std.testing.expectError(error.Reported, clone.deleteBranch("main", "stable", "upstream"));
    try expectEqualStrings("main", (try Clone.currentBranch(&h.ctx)).?);
    try std.testing.expect(try clone.commitOf("refs/heads/stable", .{}) == null);
}

test "gt pr deletion keeps a branch tracking another branch of the same repository" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "switch", "-c", "topic" });
    try h.git(&.{ "-C", "work", "config", "branch.topic.remote", "origin" });
    try h.git(&.{ "-C", "work", "config", "branch.topic.merge", "refs/heads/other" });
    const tool = @import("../shim/Tool.zig").byName("gt").?;
    const inv = try @import("../shim/surface.zig").parse(h.ctx.alloc, tool.grammar, &.{ "pr", "close" }, h.ctx.err);
    var place = try @import("../shim/gt_target.zig").repository(&h.ctx, &inv, null);
    const Clone = @import("../shim/gt_pull_git.zig");
    const clone: Clone = .{ .ctx = &h.ctx, .place = &place };
    const tip = (try clone.commitOf("HEAD", .{})).?;
    var item = try place.client.parseValue(try std.mem.replaceOwned(u8, h.ctx.alloc, closed, head_sha, tip));
    const common = @import("../shim/gt_pull_common.zig");
    try common.markHeadGone(&h.ctx, &item);
    try common.deleteHead(&h.ctx, &inv, &place, &item, .{ .local = true });
    try expectEqualStrings("topic", (try Clone.currentBranch(&h.ctx)).?);
}
