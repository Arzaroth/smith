const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const search = "/api/v1/repos/issues/search";
const issues = "/api/v1/repos/o/r/issues";
const pr = "{\"number\":2,\"state\":\"closed\",\"pull_request\":{\"merged\":true},\"user\":{\"login\":\"alice\"}}";
const other = "{\"number\":3,\"state\":\"open\",\"repository\":{\"full_name\":\"a/b\"},\"user\":{\"login\":\"bob\"}}";

test "gt search rejects silently ineffective filters and handles merged PRs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issues, .query = "state=closed", .body = "[" ++ other ++ "," ++ pr ++ "]" },
        .{ .path = search, .query = "q=two%20words", .body = "[" ++ pr ++ "," ++ other ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "search", "pr", "--merged", "--state", "open" });
    try gt.run(&h, 2, &.{ "search", "pr", "--review-requested" });
    try gt.run(&h, 0, &.{ "search", "pr", "--merged", "--json", "author,number,repository,state,type" });
    try std.testing.expectEqualStrings("[{\"author\":\"alice\",\"number\":2,\"repository\":\"o/r\",\"state\":\"merged\",\"type\":\"pull\"}]\n", h.stdout());
    _ = h.env.swapRemove("GITEA_CLI_REPO");
    try gt.run(&h, 2, &.{ "search", "issue", "--assignee", "alice" });
    try gt.run(&h, 2, &.{ "search", "issue", "--label", "a,b" });
    try gt.run(&h, 0, &.{ "search", "issue", "two", "words", "--author", "bob", "--json", "number" });
    try std.testing.expectEqualStrings("[{\"number\":3}]\n", h.stdout());
}

test "gt status scopes review requests before limiting results and honors exclusions" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issues, .body = "[]" },
        .{ .path = "/api/v1/repos/o/r", .body = "{\"has_actions\":true}" },
        .{ .path = "/api/v1/repos/o/r/actions/runs", .body = "{\"workflow_runs\":[{\"id\":123,\"title\":\"Tests failed\"}]}" },
        .{ .path = search, .query = "review_requested=true", .body = "[" ++ other ++ ",{\"number\":4,\"title\":\"review this\",\"repository\":{\"full_name\":\"o/r\"}}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "status", "--limit", "101" });
    try gt.run(&h, 0, &.{ "status", "--exclude", "o/r", "--json", "runs_included,assigned_issues,mentions" });
    try std.testing.expectEqualStrings("{\"assigned_issues\":[],\"mentions\":[],\"runs_included\":false}\n", h.stdout());
    try std.testing.expectEqual(0, h.mock.count(.GET, issues));
    try gt.run(&h, 0, &.{ "pr", "status", "-R", "o/r", "--limit", "1", "--json", "review_requested,current_branch" });
    try h.expectOut("\"number\":4");
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "\"number\":3") == null);
    try gt.run(&h, 0, &.{ "status", "--json", "user" });
    try gt.run(&h, 0, &.{ "status", "--runs=false" });
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/repos/o/r"));
    try gt.run(&h, 0, &.{ "status", "--runs" });
    try h.expectOut("review this");
    try h.expectOut("Tests failed");
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/repos/o/r/actions/runs/123/jobs"));
}
