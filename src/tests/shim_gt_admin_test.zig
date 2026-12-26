const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const bob = "{\"id\":2,\"login\":\"bob\",\"email\":\"bob@example.com\",\"source_id\":4,\"login_name\":\"uid=bob\",\"html_url\":\"http://h/bob\"}";
const list: Harness.Mock.Route = .{ .path = "/api/v1/admin/users", .body = "[{\"id\":1,\"login\":\"me\",\"full_name\":\"Bobby\"}," ++ bob ++ ",{\"id\":3,\"login\":\"eve\"}]" };

test "gt admin user list --query filters what the server does not" {
    var h: Harness = undefined;
    try h.init(&.{list}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "admin", "user", "list", "--query", "BOB", "--json", "username" });
    try std.testing.expectEqualStrings("[{\"username\":\"me\"},{\"username\":\"bob\"}]\n", h.stdout());
}

test "gt admin user create applies in a second request what the first cannot take" {
    var h: Harness = undefined;
    try h.init(&.{
        list,
        .{ .method = .POST, .path = "/api/v1/admin/users", .status = 201, .body = bob },
        .{ .method = .PATCH, .path = "/api/v1/admin/users/bob", .body = bob },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "s3cret\n";
    try gt.run(&h, 0, &.{ "admin", "user", "create", "bob", "--email", "bob@example.com", "--password-file", "-", "--restricted" });
    try std.testing.expectEqualStrings("{\"source_id\":0,\"login_name\":\"bob\",\"username\":\"bob\",\"email\":\"bob@example.com\",\"password\":\"s3cret\",\"must_change_password\":true,\"send_notify\":false}", h.mock.lastBody(.POST, "/api/v1/admin/users").?);
    try std.testing.expectEqualStrings("{\"source_id\":4,\"login_name\":\"uid=bob\",\"restricted\":true}", h.mock.lastBody(.PATCH, "/api/v1/admin/users/bob").?);
    try h.expectOut("http://h/bob\n");
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "s3cret") == null);
}

test "gt admin user edit repeats how the account signs in" {
    var h: Harness = undefined;
    try h.init(&.{ list, .{ .method = .PATCH, .path = "/api/v1/admin/users/bob", .body = bob } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "admin", "user", "edit", "bob", "--admin=false", "--full-name", "", "--max-repo-creation", "-1" });
    try std.testing.expectEqualStrings("{\"source_id\":4,\"login_name\":\"uid=bob\",\"full_name\":\"\",\"admin\":false,\"max_repo_creation\":-1}", h.mock.lastBody(.PATCH, "/api/v1/admin/users/bob").?);
    try gt.run(&h, 1, &.{ "admin", "user", "edit", "nobody", "--admin" });
    try gt.run(&h, 1, &.{ "admin", "user", "edit", "eve", "--full-name", "Eve" });
    try h.expectErr("cannot preserve the sign-in settings");
    try std.testing.expectEqual(0, h.mock.count(.PATCH, "/api/v1/admin/users/eve"));
}

test "gt admin deletes only what was confirmed" {
    var h: Harness = undefined;
    try h.init(&.{
        list,
        .{ .method = .DELETE, .path = "/api/v1/admin/users/bob", .status = 204 },
        .{ .method = .DELETE, .path = "/api/v1/admin/users/bob/keys/7", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "admin", "user", "delete", "bob" });
    try gt.run(&h, 2, &.{ "admin", "user", "key", "delete", "bob", "7" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/admin/users/bob"));
    try gt.run(&h, 0, &.{ "admin", "user", "delete", "BOB", "--purge", "--yes" });
    try std.testing.expect(std.mem.endsWith(u8, h.mock.requests.items[h.mock.requests.items.len - 1].target, "?purge=true"));
    try gt.run(&h, 0, &.{ "admin", "user", "key", "delete", "bob", "7", "--yes" });
}

test "gt admin refuses bad input before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "admin", "user", "view", "a/b" },
        &.{ "admin", "user", "create", "bob", "--password", "x" },
        &.{ "admin", "user", "create", "bob", "--email", "Bob <bob@example.com>", "--password", "x" },
        &.{ "admin", "user", "create", "bob", "--email", "bob@example.com" },
        &.{ "admin", "user", "create", "bob", "--username", "bob", "--email", "bob@example.com", "--password", "x" },
        &.{ "admin", "user", "edit", "bob" },
        &.{ "admin", "user", "edit", "bob", "--max-repo-creation", "-2" },
        &.{ "admin", "org", "create", "acme" },
        &.{ "admin", "cron", "run", " " },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt admin org, cron and email commands" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/api/v1/admin/users/bob/orgs", .status = 201, .body = "{\"id\":3,\"username\":\"new\"}" },
        .{ .path = "/api/v1/admin/cron", .body = "[{\"name\":\"tidy\",\"schedule\":\"@daily\",\"exec_times\":2,\"prev\":\"2026-01-01T00:00:00Z\"}]" },
        .{ .method = .POST, .path = "/api/v1/admin/cron/tidy", .status = 204 },
        .{ .path = "/api/v1/admin/emails/search", .query = "q=bob", .body = "[{\"email\":\"bob@example.com\",\"username\":\"bob\",\"verified\":true}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "admin", "org", "create", "new", "--owner", "bob" });
    try h.expectOut(try std.fmt.allocPrint(h.ctx.alloc, "{s}/new\n", .{try h.base()}));
    try gt.run(&h, 0, &.{ "admin", "cron", "list", "--json", "name,exec_times" });
    try std.testing.expectEqualStrings("[{\"exec_times\":2,\"name\":\"tidy\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "admin", "cron", "run", "tidy" });
    try gt.run(&h, 0, &.{ "admin", "email", "list", "--query", "bob", "--json", "email,verified" });
    try std.testing.expectEqualStrings("[{\"email\":\"bob@example.com\",\"verified\":true}]\n", h.stdout());
}
