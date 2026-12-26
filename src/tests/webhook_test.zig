const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const hooks = "/api/v1/repos/o/r/hooks";
const hook = "{\"id\":3,\"type\":\"slack\",\"config\":{\"url\":\"https://h/services/T0\",\"content_type\":\"json\",\"channel\":\"#a\"},\"events\":[\"push\",\"issues\"],\"branch_filter\":\"m*\",\"authorization_header\":\"Bearer q\",\"active\":true}";

test "webhook list hides what a delivery URL may carry; view shows it" {
    var h: Harness = undefined;
    try h.init(&.{ .{ .path = hooks, .body = "[" ++ hook ++ "]" }, .{ .path = hooks ++ "/3", .body = hook }, .{ .path = "/api/v1/user/hooks", .body = "[]" } }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "webhook", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("3\thttps://h/…\tslack\tactive\tpush, issues_only\n", h.stdout());
    try h.expectRun(0, &.{ "webhook", "view", "3", "-R", "o/r" });
    try std.testing.expectEqualStrings("https://h/services/T0\nactive · slack webhook 3\nEvents: push, issues_only\nBranches: m*\nSends an authorization header\n", h.stdout());
    try h.expectRun(0, &.{ "webhook", "list", "--user" });
    try h.expectErr("No webhooks in your account");
}

test "webhook create sends its settings and edit keeps the ones not given" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/api/v1/admin/hooks", .status = 201, .body = "{\"id\":9,\"type\":\"forgejo\",\"config\":{\"url\":\"https://ci/x\"}}" },
        .{ .path = hooks ++ "/3", .body = hook },
        .{ .method = .PATCH, .path = hooks ++ "/3", .body = hook },
    }, .{});
    defer h.deinit();
    h.ctx.stdin_data = "s3cret\n";
    try h.expectRun(0, &.{ "webhook", "create", "https://ci/x", "--global", "--secret-file", "-", "--events", "push,release" });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.ctx.alloc, "{s}/admin/hooks/9\n", .{try h.base()}), h.stdout());
    try std.testing.expectEqualStrings("{\"type\":\"forgejo\",\"config\":{\"url\":\"https://ci/x\",\"content_type\":\"json\",\"secret\":\"s3cret\",\"is_system_webhook\":\"true\"},\"events\":[\"push\",\"release\"],\"branch_filter\":\"\",\"active\":true}", h.mock.lastBody(.POST, "/api/v1/admin/hooks").?);
    try h.expectRun(0, &.{ "webhook", "edit", "3", "--disable", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"events\":[\"push\",\"issues_only\"],\"branch_filter\":\"m*\",\"active\":false}", h.mock.lastBody(.PATCH, hooks ++ "/3").?);
    try h.expectRun(0, &.{ "webhook", "edit", "3", "-c", "channel=#b", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"config\":{\"url\":\"https://h/services/T0\",\"content_type\":\"json\",\"channel\":\"#b\"},\"events\":[\"push\",\"issues_only\"],\"branch_filter\":\"m*\"}", h.mock.lastBody(.PATCH, hooks ++ "/3").?);
    try h.expectRun(1, &.{ "webhook", "edit", "3", "--authorization", "", "-R", "o/r" });
    try h.expectErr("cannot take an authorization header away");
}

test "webhook refuses what the server would drop, and deletes after a yes" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = hooks ++ "/3", .body = hook },
        .{ .method = .DELETE, .path = hooks ++ "/3", .status = 204 },
        .{ .method = .POST, .path = hooks ++ "/3/tests", .status = 204 },
    }, .{});
    defer h.deinit();
    for ([_][]const []const u8{
        &.{ "webhook", "create", "ftp://x", "-R", "o/r" },
        &.{ "webhook", "create", "https://x", "--events", "workflow_run", "-R", "o/r" },
        &.{ "webhook", "create", "https://x", "--type", "slack", "-R", "o/r" },
        &.{ "webhook", "create", "https://x", "--type", "nope", "-R", "o/r" },
        &.{ "webhook", "create", "https://x", "-c", "url=y", "-R", "o/r" },
        &.{ "webhook", "edit", "3", "-R", "o/r" },
        &.{ "webhook", "edit", "3", "--enable", "--disable", "-R", "o/r" },
        &.{ "webhook", "view", "three", "-R", "o/r" },
    }) |argv| try h.expectRun(1, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try h.expectRun(1, &.{ "webhook", "delete", "3", "-R", "o/r" });
    try h.expectRun(0, &.{ "webhook", "delete", "3", "-R", "o/r", "--yes" });
    try h.expectErr("Deleted webhook 3 (https://h/…) from o/r");
    try h.expectRun(0, &.{ "webhook", "test", "3", "-R", "o/r" });
}

test "webhook create and edit reject missing credentials without exposing the URL" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = hooks ++ "/3", .body = hook }}, .{});
    defer h.deinit();
    h.ctx.stdin_data = "\r\n";
    try h.expectRun(1, &.{ "webhook", "create", "https://ci/x", "-R", "o/r", "--secret-file", "-" });
    try h.expectErr("empty webhook secret");
    try h.expectRun(1, &.{ "webhook", "create", "https://u@h/private", "-R", "o/r" });
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "private") == null);
    try h.expectRun(1, &.{ "webhook", "edit", "3", "--url", "https://elsewhere/hook", "-R", "o/r" });
    try h.expectErr("supply --authorization");
    for (h.mock.requests.items) |request| try std.testing.expectEqual(.GET, request.method);
}

test "authenticated webhook edits equate implicit and explicit default ports only" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = hooks ++ "/3", .body = hook },
        .{ .method = .PATCH, .path = hooks ++ "/3", .body = hook },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "webhook", "edit", "3", "--url", "https://h:443/new", "-R", "o/r" });
    try h.expectRun(1, &.{ "webhook", "edit", "3", "--url", "https://h:8443/new", "-R", "o/r" });
    try h.expectRun(1, &.{ "webhook", "edit", "3", "--url", "http://h:443/new", "-R", "o/r" });
    try std.testing.expectEqual(1, h.mock.count(.PATCH, hooks ++ "/3"));
}
