const std = @import("std");
const Harness = @import("../testing/Harness.zig");

test "native admin edits distinguish false from absent and ignore gt overrides" {
    const user = "{\"id\":2,\"login\":\"bob\",\"source_id\":4,\"login_name\":\"uid=bob\"}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/admin/users", .body = "[" ++ user ++ "]" },
        .{ .method = .PATCH, .path = "/api/v1/admin/users/bob", .body = user },
    }, .{});
    defer h.deinit();
    try h.env.put("GITEA_CLI_HOST", "wrong.invalid");
    try h.env.put("GITEA_CLI_USER", "other");
    try h.expectRun(0, &.{ "admin", "user", "edit", "bob", "--admin", "--admin=false", "--restricted" });
    try std.testing.expectEqualStrings("{\"source_id\":4,\"login_name\":\"uid=bob\",\"admin\":false,\"restricted\":true}", h.mock.lastBody(.PATCH, "/api/v1/admin/users/bob").?);
    try h.expectRun(1, &.{ "admin", "user", "delete", "bob", "--yes=false" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/admin/users/bob"));
}

test "native team lists accept smith output flags and reject unknown options" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/orgs/acme/teams", .body = "[{\"id\":2,\"name\":\"devs\",\"permission\":\"read\"}]" }}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "team", "list", "acme", "--json" });
    try h.expectOut("\"name\":\"devs\"");
    try h.expectRun(0, &.{ "team", "list", "acme", "-L", "1", "--jq", ".[0].name" });
    try std.testing.expectEqualStrings("devs\n", h.stdout());
    try h.expectRun(1, &.{ "team", "list", "acme", "--sudo", "bob" });
    try std.testing.expectEqual(2, h.mock.count(.GET, "/api/v1/orgs/acme/teams"));
}

test "native deploy keys respect the selected repository and explicit confirmation" {
    const key = "/api/v1/repos/acme/web/keys/12";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = key, .body = "{\"id\":12,\"repository\":{\"full_name\":\"acme/web\"}}" },
        .{ .method = .DELETE, .path = key, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.env.put("GITEA_CLI_REPO", "other/repo");
    try h.expectRun(1, &.{ "repo", "deploy-key", "delete", "12", "--yes" });
    try h.expectRun(1, &.{ "repo", "deploy-key", "delete", "12", "-R", "acme/web" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, key));
    try h.expectRun(0, &.{ "repo", "deploy-key", "delete", "12", "-R", "acme/web", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, key));
}

test "native review and attachment commands preserve the original commands" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "pr", "review", "--help" });
    try h.expectOut("--approve");
    try h.expectRun(0, &.{ "pr", "reviews", "request", "--help" });
    try h.expectOut("--reviewer");
    try h.expectRun(0, &.{ "issue", "attachment", "edit-comment", "--help" });
    try h.expectOut("--name");
    try h.expectRun(1, &.{ "pr", "reviews", "delete", "1", "--yes" });
}

test "native repository subscriptions ignore fj fallback hosts and reject contradictory targets" {
    const path = "/api/v1/repos/o/r/subscription";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = path, .status = 404 },
        .{ .method = .PUT, .path = path, .status = 200 },
    }, .{});
    defer h.deinit();
    try h.env.put("FJ_FALLBACK_HOST", "https://wrong.invalid");
    try h.expectRun(1, &.{ "repo", "watch", "other/r", "-R", "o/r" });
    try h.expectRun(1, &.{ "repo", "watch-status", "--list", "-R", "o/r" });
    try h.expectRun(0, &.{ "repo", "watch", "-R", "o/r" });
    try std.testing.expectEqual(1, h.mock.count(.PUT, path));
}

test "native organization label arguments never select the clone" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/orgs/acme/labels", .body = "[{\"id\":2,\"name\":\"bug\"}]" }}, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "org", "label", "delete", "acme", "--yes" });
    try h.expectRun(1, &.{ "org", "label", "list", "acme", "-R", "o/r" });
    try h.expectRun(0, &.{ "org", "label", "list", "acme", "--json" });
    try h.expectOut("\"name\":\"bug\"");
}

test "PowerShell completion lists nested smith commands, local and implicit flags" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "completion", "powershell" });
    try h.expectOut("-CommandName 'smith'");
    try h.expectOut("'team member add' = @{");
    try h.expectOut("'pr reviews request' = @{");
    try h.expectOut("--reviewer");
    try h.expectOut("--jq -q");
    try h.expectOut("--version -V");
}
