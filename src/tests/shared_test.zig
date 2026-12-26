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
