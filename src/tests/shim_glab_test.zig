const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const Tool = @import("../shim/Tool.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const root = "/api/v1/repos/o/r";
const pr = root ++ "/pulls/7";
const pull =
    \\{"id":91,"number":7,"title":"Fix","state":"open","html_url":"url","head":{"ref":"fix","sha":"abcdef1234"},"base":{"ref":"main","sha":"1234567890"},"user":{"login":"dev"}}
;
const issue = root ++ "/issues/4";
const ticket =
    \\{"id":44,"number":4,"title":"Bug","state":"open","html_url":"link","user":{"login":"me"}}
;

fn body(h: *Harness, method: std.http.Method, path: []const u8, needle: []const u8) !void {
    const data = h.mock.lastBody(method, path) orelse return error.MissingRequest;
    if (std.mem.indexOf(u8, data, needle) == null) {
        std.debug.print("expected {s} in {s}\n", .{ needle, data });
        return error.WrongPayload;
    }
}

test "glab is opt-in and shares its grammar across entry points" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try equal(Tool.byName("glab").?, Tool.called("/bin/glab.exe").?);
    try h.expectRun(0, &.{ "glab", "--version" });
    try h.expectOut("glab 1.141.0");
    try h.expectRun(0, &.{ "shim", "run", "glab", "--", "mr", "new", "--help" });
    try h.expectOut("-d, --description");
    try h.expectOut("-b, --target-branch");
    try h.expectRun(0, &.{ "pr", "create", "--help" });
    try h.expectOut("--draft");
    try h.expectRun(1, &.{ "glab", "mr", "create", "--create-source-branch", "-R", "o/r" });
    try h.expectErr("--create-source-branch");
    try h.expectRun(1, &.{ "glab", "mr", "note", "resolve", "1" });
    try h.expectErr("cannot resolve");
    try equal(0, h.mock.requests.items.len);
}

test "glab mr create interprets -b and -d before creating a pull and requesting reviewers" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = root ++ "/pulls", .status = 201, .body = pull },
        .{ .method = .POST, .path = pr ++ "/requested_reviewers", .status = 201, .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "glab", "mr", "-R", "o/r", "new", "-sfix", "-b", "main", "-t", "Fix", "-d", "details", "--reviewer", "dev", "--yes" });
    try h.expectOut("url\n");
    try body(&h, .POST, root ++ "/pulls", "\"base\":\"main\"");
    try body(&h, .POST, root ++ "/pulls", "\"body\":\"details\"");
    try body(&h, .POST, root ++ "/pulls", "\"title\":\"Fix\"");
    try body(&h, .POST, pr ++ "/requested_reviewers", "[\"dev\"]");
}

test "glab mr list filters before paging and keeps glab field names" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/pulls", .query = "state=all", .body = "[{\"state\":\"closed\",\"number\":1}," ++ pull ++ "]" },
        .{ .path = pr, .body = pull },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "glab", "mr", "ls", "-R", "o/r", "-A", "-P1", "--author", "dev", "-Fjson" });
    try h.expectOut("\"iid\":7");
    try h.expectOut("\"source_branch\":\"fix\"");
    try h.expectOut("\"username\":\"dev\"");
    try h.expectOut("\"state\":\"opened\"");
    try expect(std.mem.indexOf(u8, h.stdout(), "\"iid\":1") == null);
    try h.expectRun(0, &.{ "glab", "mr", "show", "!7", "-R", "o/r", "-F", "json" });
    try h.expectOut("\"web_url\":\"url\"");
}

test "glab mr merge guards the head and uses -m for the commit message" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/commits/abcdef1234/status", .body = "{\"total_count\":1,\"state\":\"pending\"}" },
        .{ .path = pr ++ "/merge", .method = .POST, .status = 201 },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "glab", "mr", "merge", "7", "-R", "o/r", "--sha", "badbeef", "-y" });
    try equal(0, h.mock.count(.POST, pr ++ "/merge"));
    try h.expectRun(0, &.{ "glab", "mr", "merge", "7", "-R", "o/r", "--sha", "abcdef1", "-m", "Fix\nDetails", "-sdy" });
    try body(&h, .POST, pr ++ "/merge", "\"Do\":\"squash\"");
    try body(&h, .POST, pr ++ "/merge", "\"MergeTitleField\":\"Fix\"");
    try body(&h, .POST, pr ++ "/merge", "\"MergeMessageField\":\"Details\"");
    try body(&h, .POST, pr ++ "/merge", "\"head_commit_id\":\"abcdef1234\"");
    try body(&h, .POST, pr ++ "/merge", "\"merge_when_checks_succeed\":true");
    try body(&h, .POST, pr ++ "/merge", "\"delete_branch_after_merge\":true");
}

test "glab mr note keeps unique notes and posts inline comments at the selected head" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/issues/7/comments", .body = "[{\"body\":\"already\",\"html_url\":\"here\"}]" },
        .{ .method = .POST, .path = pr ++ "/reviews", .body = "{\"id\":12}" },
        .{ .path = pr ++ "/reviews/12/comments", .body = "[{\"html_url\":\"there\"}]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "glab", "mr", "note", "7", "-R", "o/r", "-m", "already", "--unique" });
    try h.expectOut("here");
    try equal(0, h.mock.count(.POST, root ++ "/issues/7/comments"));
    try h.expectRun(0, &.{ "glab", "mr", "note", "create", "7", "-R", "o/r", "--file", "a", "--line", "8", "-m", "change" });
    try body(&h, .POST, pr ++ "/reviews", "\"new_position\":8");
    try body(&h, .POST, pr ++ "/reviews", "\"commit_id\":\"abcdef1234\"");
    try h.expectOut("there");
}

test "glab issue view and update distinguish issues from pulls" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = ticket },
        .{ .path = issue, .method = .PATCH, .body = ticket },
        .{ .path = root ++ "/issues/7", .body = "{\"pull_request\":{}}" },
        .{ .path = issue ++ "/comments", .method = .POST, .body = "{\"html_url\":\"note\"}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "glab", "issue", "view", "#4", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"iid\":4");
    try h.expectRun(0, &.{ "glab", "issue", "update", "4", "-R", "o/r", "-d", "new", "--due-date", "2026-12-31" });
    try body(&h, .PATCH, issue, "\"body\":\"new\"");
    try body(&h, .PATCH, issue, "2026-12-31");
    try h.expectRun(0, &.{ "glab", "issue", "note", "4", "-R", "o/r", "-m", "hello" });
    try body(&h, .POST, issue ++ "/comments", "\"body\":\"hello\"");
    try h.expectRun(1, &.{ "glab", "issue", "delete", "7", "-R", "o/r" });
    try equal(0, h.mock.count(.DELETE, root ++ "/issues/7"));
}

test "glab ci translates statuses and follows job names in one pipeline" {
    const runs = root ++ "/actions/runs";
    const run = "{\"id\":9,\"status\":\"failure\",\"prettyref\":\"main\",\"event\":\"pull_request\"}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runs, .query = "ref=refs%2Fheads%2Fmain", .body = "{\"workflow_runs\":[" ++ run ++ "]}" },
        .{ .path = runs ++ "/9", .body = run },
        .{ .path = runs ++ "/9/jobs", .body = "[{\"id\":3,\"name\":\"check\",\"status\":\"cancelled\"}]" },
        .{ .path = root ++ "/actions/jobs/3/logs", .body = "done\n" },
        .{ .path = runs ++ "/9/cancel", .method = .POST, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "glab", "pipeline", "list", "-R", "o/r", "--ref", "main", "--status", "failed", "-Fjson" });
    try h.expectOut("\"source\":\"merge_request_event\"");
    try h.expectRun(0, &.{ "glab", "ci", "get", "-R", "o/r", "--pipeline-id", "9", "-Fjson" });
    try h.expectOut("\"status\":\"canceled\"");
    try h.expectRun(0, &.{ "glab", "ci", "trace", "check", "-R", "o/r", "--pipeline-id", "9" });
    try h.expectOut("done");
    try h.expectRun(0, &.{ "glab", "ci", "cancel", "pipeline", "9", "--dry-run", "-R", "o/r" });
    try h.expectOut("/actions/runs/9/cancel");
    try equal(0, h.mock.count(.POST, runs ++ "/9/cancel"));
    try h.expectRun(0, &.{ "glab", "ci", "cancel", "pipeline", "9", "-R", "o/r" });
    try equal(1, h.mock.count(.POST, runs ++ "/9/cancel"));
}
