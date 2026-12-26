const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const base = "/api/v1/repos/o/r/projects";
const one = "{\"id\":1,\"title\":\"One\",\"status\":\"open\",\"owner_type\":\"repository\",\"description\":\"old\"}";
const two = "{\"id\":2,\"title\":\"1\",\"status\":\"closed\"}";
const both = "[" ++ one ++ "," ++ two ++ "]";
const schema =
    \\{"paths":{"/repos/{username}/{reponame}/projects":{"get":{}},
    \\ "/orgs/{org}/projects":{"get":{}},"/users/{username}/projects":{"get":{}}}}
;

test "gt project scopes, numeric titles, filtering and pagination" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/swagger.v1.json", .body = schema },
        .{ .path = base, .body = both },
        .{ .path = "/api/v1/orgs/acme/projects", .body = "[" ++ one ++ "]" },
        .{ .path = "/api/v1/users/me/projects", .body = "[]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "project", "list", "--org", "acme", "--account" });
    try gt.run(&h, 2, &.{ "project", "list", "--org", ".." });
    try gt.run(&h, 2, &.{ "project", "list", "--account", "-R", "x/y" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try gt.run(&h, 0, &.{ "project", "list", "--json", "id,type,state,open_issues" });
    try std.testing.expectEqualStrings("[{\"id\":1,\"open_issues\":null,\"state\":\"open\",\"type\":\"repository\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "project", "ls", "--state", "all", "--page", "2", "-L", "1", "--json", "id" });
    try std.testing.expectEqualStrings("[{\"id\":2}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "project", "view", "1", "--by-name", "--json", "state" });
    try std.testing.expectEqualStrings("{\"state\":\"closed\"}\n", h.stdout());
    try gt.run(&h, 0, &.{ "project", "view", "1", "--org", "acme", "--json", "url" });
    try h.expectOut("/acme/-/projects/1");
    try h.expectRun(0, &.{ "project", "list", "--account", "--json" });
    try std.testing.expectEqualStrings("[]\n", h.stdout());
}

test "gt project creates a board, protects duplicates and sends sparse edits" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/swagger.v1.json", .body = schema },
        .{ .path = base, .body = both },
        .{ .path = base, .method = .POST, .body = one },
        .{ .path = base ++ "/1", .method = .PATCH, .status = 204 },
        .{ .path = base ++ "/1", .body = one },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "project", "create", "New", "--template", "unknown" });
    try gt.run(&h, 1, &.{ "project", "create", "one" });
    try gt.run(&h, 1, &.{ "project", "edit", "One", "--title", "1" });
    try gt.run(&h, 1, &.{ "project", "edit", "One", "--description", "" });
    try gt.run(&h, 0, &.{ "project", "new", "New", "--dry-run", "--json", "id" });
    try h.expectOut("\"method\":\"POST\"");
    try std.testing.expectEqual(0, h.mock.count(.POST, base));
    try std.testing.expectEqual(0, h.mock.count(.PATCH, base ++ "/1"));
    try gt.run(&h, 0, &.{ "project", "create", "New", "--template", "basic_kanban", "--json", "id" });
    try std.testing.expectEqualStrings("{\"title\":\"New\",\"card_type\":\"text_only\",\"template_type\":\"basic_kanban\"}", h.mock.lastBody(.POST, base).?);
    try h.expectRun(0, &.{ "project", "create", "New", "-R", "o/r", "--board-template", "bug_triage", "--template", "{{.id}}" });
    try h.expectOut("1");
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, base).?, "bug_triage") != null);
    try gt.run(&h, 0, &.{ "project", "create", "one", "--force", "-d", "new" });
    try std.testing.expectEqualStrings("{\"description\":\"new\"}", h.mock.lastBody(.PATCH, base ++ "/1").?);
    try gt.run(&h, 0, &.{ "project", "edit", "One", "--card-type", "images_and_text", "--json", "id" });
    try std.testing.expectEqualStrings("{\"card_type\":\"images_and_text\"}", h.mock.lastBody(.PATCH, base ++ "/1").?);
    try std.testing.expectEqualStrings("{\"id\":1}\n", h.stdout());
}

test "gt project state transitions and confirmed deletion preflight the whole selection" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/swagger.v1.json", .body = schema },
        .{ .path = base, .body = both },
        .{ .path = base ++ "/1", .method = .PATCH, .status = 204 },
        .{ .path = base ++ "/2", .method = .PATCH, .status = 204 },
        .{ .path = base ++ "/1", .body = "{\"id\":1,\"title\":\"One\",\"status\":\"closed\"}" },
        .{ .path = base ++ "/2", .body = "{\"id\":2,\"title\":\"1\",\"status\":\"open\"}" },
        .{ .path = base ++ "/1", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "project", "close", "1", "2", "--json", "state" });
    try std.testing.expectEqualStrings("[{\"state\":\"closed\"},{\"state\":\"closed\"}]\n", h.stdout());
    try std.testing.expectEqualStrings("{\"status\":\"closed\"}", h.mock.lastBody(.PATCH, base ++ "/1").?);
    try std.testing.expectEqual(0, h.mock.count(.PATCH, base ++ "/2"));
    try gt.run(&h, 0, &.{ "project", "reopen", "2" });
    try std.testing.expectEqualStrings("{\"status\":\"open\"}", h.mock.lastBody(.PATCH, base ++ "/2").?);
    try gt.run(&h, 1, &.{ "project", "delete", "0_1", "-y" });
    try gt.run(&h, 2, &.{ "project", "delete", "1" });
    try gt.run(&h, 2, &.{ "project", "delete", "1", "One", "-y" });
    try gt.run(&h, 1, &.{ "project", "delete", "1", "missing", "-y" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, base ++ "/1"));
    try gt.run(&h, 0, &.{ "project", "delete", "1", "-y" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, base ++ "/1"));
}

test "gt project and review state changes refuse older servers before mutation" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/swagger.v1.json", .status = 404, .body = "{}" },
        .{ .path = "/api/v1/version", .body = "{\"version\":\"17.0.5+gitea-1.22.0\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "project", "create", "board" });
    try h.expectErr("Forgejo 18");
    try gt.run(&h, 1, &.{ "pr", "review", "resolve", "34" });
    try h.expectErr("Forgejo 18");
    try std.testing.expectEqual(0, h.mock.count(.POST, base));
    try std.testing.expectEqual(0, h.mock.count(.POST, "/api/v1/repos/o/r/pulls/comments/34/resolve"));
}
