const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const tool = @import("../shim/Tool.zig").byName("gt").?;

fn run(h: *Harness, code: u8, argv: []const []const u8) !void {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const got = tool.run(&h.ctx, argv);
    if (got == code) return;
    std.debug.print("gt exited {d}, expected {d}\nstdout:\n{s}\nstderr:\n{s}\n", .{ got, code, h.stdout(), h.stderr() });
    return error.TestUnexpectedExitCode;
}

fn setUp(h: *Harness) !void {
    try h.env.put("GITEA_CLI_HOST", try h.base());
}

const issue =
    \\{"id":9,"number":3,"title":"Bug","body":"b","state":"open","html_url":"http://x/o/r/issues/3","user":{"login":"bob"},"ref":"",
    \\ "labels":[{"id":1,"name":"bug","color":"ff0000","description":"","exclusive":false,"is_archived":false}],"assignees":null,
    \\ "milestone":{"id":2,"title":"v1","state":"open"},"comments":4,"is_locked":false,"due_date":null,"pull_request":null,
    \\ "created_at":"2026-01-02T03:04:05+01:00","updated_at":"2026-01-02T03:04:05Z"}
;

test "gt issue list sends its filters and prints gt's fields" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/o/r/issues", .body = "[" ++ issue ++ "]" }}, .{});
    defer h.deinit();
    try setUp(&h);
    try run(&h, 0, &.{ "issue", "list", "-R", "o/r", "--author", "@me", "-l", "bug,ui", "--label", "x y", "-m", "v1", "--kind", "all", "--limit", "5", "--json", "url,number,labels,milestone,assignees,created_at,kind,author" });
    try std.testing.expectEqualStrings(
        \\[{"assignees":[],"author":"bob","created_at":"2026-01-02T02:04:05Z","kind":"issue","labels":[{"color":"ff0000","description":"","exclusive":false,"id":1,"is_archived":false,"name":"bug"}],"milestone":{"id":2,"title":"v1"},"number":3,"url":"http://x/o/r/issues/3"}]
        \\
    , h.stdout());
    try std.testing.expectEqualStrings("/api/v1/repos/o/r/issues?state=open&labels=bug%2Cui%2Cx%20y&milestones=v1&created_by=me&page=1&limit=6", h.mock.requests.items[0].target);
    try run(&h, 0, &.{ "issue", "list", "-R", "o/r" });
    try h.expectOut("3\topen\tBug\tbug\t2026-01-02T03:04:05Z\n");
}

test "gt checks values before it sends a request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try setUp(&h);
    for ([_][]const []const u8{
        &.{ "issue", "list", "-R", "o/r", "--state", "nope" },
        &.{ "issue", "list", "-R", "o/r", "--limit", "0" },
        &.{ "issue", "list", "-R", "o/r", "--limit", "1001" },
        &.{ "issue", "list", "-R", "o/r", "--json", "nope" },
        &.{ "issue", "list", "-R", "o/r", "--assignee", "a", "--no-assignee" },
        &.{ "issue", "view", "-R", "o/r", "nope" },
        &.{ "issue", "view", "-R", "o/r", "3", "--comments", "--json", "number" },
        &.{ "issue", "view", "-R", "o/r", "http://x/other/repo/issues/3" },
        &.{ "issue", "list", "-R", "a/b/c/d" },
        &.{ "issue", "list", "-R", "git@forge:prefix/o/r.git" },
        &.{ "issue", "list", "-R", "ssh://git@forge/prefix/o/r.git" },
        &.{ "issue", "list", "-R", "o/r", "--since", "someday" },
        &.{ "search", "repo", "x", "--order", "asc" },
    }) |argv| try run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt issue view takes a URL and reads dependencies only when asked" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/issues/3", .body = issue },
        .{ .path = "/api/v1/repos/o/r/issues/3/dependencies", .body = "[{\"number\":1,\"repository\":{\"full_name\":\"o/r\"}}]" },
        .{ .path = "/api/v1/repos/o/r/issues/3/blocks", .status = 404 },
    }, .{});
    defer h.deinit();
    const url = try std.mem.concat(h.arena.allocator(), u8, &.{ try h.base(), "/o/r/issues/3#issuecomment-1" });
    try run(&h, 0, &.{ "issue", "view", url, "--json", "number" });
    try std.testing.expectEqualStrings("{\"number\":3}\n", h.stdout());
    try std.testing.expectEqual(1, h.mock.requests.items.len);
    try run(&h, 0, &.{ "issue", "view", url, "--json", "blocked_by,blocks" });
    try std.testing.expectEqualStrings("{\"blocked_by\":[{\"number\":1,\"repository\":\"o/r\"}],\"blocks\":[]}\n", h.stdout());
}

const pull =
    \\{"id":1,"number":2,"title":"T","state":"open","merged":false,"draft":false,"user":{"login":"bob"},
    \\ "base":{"ref":"main","repo":{"full_name":"o/r"}},"head":{"ref":"feat","label":"feat","sha":"abc","repo":{"full_name":"bob/r"}},
    \\ "requested_reviewers":[{"login":"old"}],"labels":[{"name":"bug"}]}
;

fn review(comptime id: []const u8, comptime who: []const u8, comptime state: []const u8, comptime official: []const u8) []const u8 {
    return "{\"id\":" ++ id ++ ",\"user\":{\"login\":\"" ++ who ++ "\"},\"state\":\"" ++ state ++ "\",\"official\":" ++ official ++ "}";
}

test "gt pr view works the decision out from each reviewer's last review" {
    const Case = struct { reviews: []const u8, required: []const u8, decision: []const u8, reviewers: []const u8 };
    const cases = comptime [_]Case{
        .{ .reviews = "[]", .required = "0", .decision = "", .reviewers = "" },
        .{ .reviews = "[]", .required = "1", .decision = "review_required", .reviewers = "" },
        .{ .reviews = "[" ++ review("1", "ann", "REQUEST_CHANGES", "true") ++ "," ++ review("2", "ann", "APPROVED", "true") ++ "," ++ review("3", "ann", "COMMENT", "true") ++ "]", .required = "1", .decision = "approved", .reviewers = "" },
        .{ .reviews = "[" ++ review("1", "ann", "APPROVED", "false") ++ "]", .required = "1", .decision = "review_required", .reviewers = "" },
        .{ .reviews = "[" ++ review("1", "ann", "APPROVED", "true") ++ "," ++ review("2", "joe", "REQUEST_CHANGES", "false") ++ "]", .required = "0", .decision = "changes_requested", .reviewers = "" },
        .{ .reviews = "[" ++ review("1", "ann", "REQUEST_REVIEW", "false") ++ "]", .required = "0", .decision = "review_required", .reviewers = "\"ann\"" },
    };
    for (cases) |c| {
        var h: Harness = undefined;
        const branch = try std.fmt.allocPrint(std.testing.allocator, "{{\"name\":\"main\",\"required_approvals\":{s}}}", .{c.required});
        defer std.testing.allocator.free(branch);
        try h.init(&.{
            .{ .path = "/api/v1/repos/o/r/pulls/2", .body = pull },
            .{ .path = "/api/v1/repos/o/r/pulls/2/reviews", .body = c.reviews },
            .{ .path = "/api/v1/repos/o/r/branches/main", .body = branch },
        }, .{});
        defer h.deinit();
        try setUp(&h);
        try run(&h, 0, &.{ "pr", "view", "2", "-R", "o/r", "--json", "review_decision,reviewers" });
        try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.arena.allocator(), "{{\"review_decision\":\"{s}\",\"reviewers\":[{s}]}}\n", .{ c.decision, c.reviewers }), h.stdout());
    }
}

test "gt pr list filters what the server does not" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/o/r/pulls", .body = "[" ++ pull ++ "]" }}, .{});
    defer h.deinit();
    try setUp(&h);
    const cases = [_]struct { flag: []const u8, value: []const u8, kept: bool }{
        .{ .flag = "--head", .value = "bob:feat", .kept = true },
        .{ .flag = "--head", .value = "ann:feat", .kept = false },
        .{ .flag = "--base", .value = "dev", .kept = false },
        .{ .flag = "--label", .value = "bug,ui", .kept = false },
        .{ .flag = "--author", .value = "BOB", .kept = true },
        .{ .flag = "--state", .value = "merged", .kept = false },
        .{ .flag = "--search", .value = "t", .kept = true },
    };
    for (cases) |c| {
        try run(&h, 0, &.{ "pr", "list", "-R", "o/r", c.flag, c.value, "--json", "number" });
        try std.testing.expectEqualStrings(if (c.kept) "[{\"number\":2}]\n" else "[]\n", h.stdout());
    }
}

test "gt finds its repository from the clone, and refuses to guess" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r", .body = "{\"full_name\":\"o/r\"}" },
        .{ .path = "/api/v1/repos/fork/r", .body = "{\"full_name\":\"fork/r\"}" },
        .{ .path = "/api/v1/repos/me/own", .body = "{\"full_name\":\"me/own\"}" },
    }, .{});
    defer h.deinit();
    const a = h.arena.allocator();
    const base = try h.base();
    const cwd = try h.path("clone");
    const view = [_][]const u8{ "--cwd", cwd, "repo", "view", "--json", "full_name" };
    try h.git(&.{ "init", "-q", "-b", "main", "clone" });
    try h.git(&.{ "-C", "clone", "remote", "add", "elsewhere", "https://github.com/x/y.git" });
    try run(&h, 2, &view);
    try h.git(&.{ "-C", "clone", "remote", "add", "one", try std.mem.concat(a, u8, &.{ base, "/o/r.git" }) });
    try run(&h, 0, &view);
    try h.expectOut("o/r");
    try h.git(&.{ "-C", "clone", "remote", "add", "two", try std.mem.concat(a, u8, &.{ base, "/fork/r.git" }) });
    try run(&h, 2, &view);
    try h.expectErr("ambiguous repository");
    try run(&h, 0, &(view ++ [_][]const u8{ "--remote", "two" }));
    try h.expectOut("fork/r");
    try h.git(&.{ "-C", "clone", "config", "branch.main.remote", "one" });
    try run(&h, 0, &view);
    try h.expectOut("o/r");
    try h.env.put("GITEA_CLI_REPO", "own");
    try run(&h, 0, &view);
    try h.expectOut("me/own");
}

test "gt issue view shows comments on later pages" {
    const path = "/api/v1/repos/o/r/issues/3";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = path, .body = issue },
        .{ .path = "/api/v1/settings/api", .body = "{\"max_response_items\":1}" },
        .{ .path = path ++ "/comments", .query = "page=1", .body = "[{\"body\":\"First comment\"}]" },
        .{ .path = path ++ "/comments", .query = "page=2", .body = "[{\"body\":\"Last comment\"}]" },
        .{ .path = path ++ "/comments", .body = "[]" },
    }, .{});
    defer h.deinit();
    try setUp(&h);
    try run(&h, 0, &.{ "issue", "view", "3", "-R", "o/r", "--comments" });
    try h.expectOut("First comment");
    try h.expectOut("Last comment");
}
