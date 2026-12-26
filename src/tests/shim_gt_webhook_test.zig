const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const hooks = "/api/v1/repos/o/r/hooks";
const hook = "{\"id\":3,\"type\":\"gitea\",\"config\":{\"url\":\"https://h/x?token=1\",\"content_type\":\"json\"},\"events\":[\"push\",\"issues\"],\"branch_filter\":\"\",\"authorization_header\":\"\",\"active\":true,\"created_at\":\"2026-01-02T03:04:05Z\"}";

test "gt webhook view redacts the URL unless told not to" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = hooks ++ "/3", .body = hook }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "webhook", "view", "3", "--json", "url,events,name,content_type,active,created_at,updated_at" });
    try std.testing.expectEqualStrings("{\"active\":true,\"content_type\":\"json\",\"created_at\":\"2026-01-02T03:04:05Z\",\"events\":[\"issues\",\"push\"],\"name\":null,\"updated_at\":null,\"url\":\"https://h/…?…\"}\n", h.stdout());
    try gt.run(&h, 0, &.{ "webhook", "view", "3", "--reveal-url", "--jq", ".url" });
    try std.testing.expectEqualStrings("https://h/x?token=1\n", h.stdout());
}

test "gt webhook create prints the page of its settings; edit sends back what it does not change" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = hooks, .status = 201, .body = hook },
        .{ .path = hooks ++ "/3", .body = hook },
        .{ .method = .PATCH, .path = hooks ++ "/3", .body = hook },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "Bearer q\n";
    try gt.run(&h, 0, &.{ "webhook", "create", "https://h/x", "--type", "slack", "--config", "channel=#a,color=red", "--authorization-header-file", "-", "--active=false" });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.ctx.alloc, "{s}/o/r/settings/hooks/3\n", .{try h.base()}), h.stdout());
    try std.testing.expectEqualStrings("{\"type\":\"slack\",\"config\":{\"channel\":\"#a\",\"color\":\"red\",\"url\":\"https://h/x\",\"content_type\":\"json\"},\"events\":[\"push\"],\"active\":false,\"authorization_header\":\"Bearer q\"}", h.mock.lastBody(.POST, hooks).?);
    try gt.run(&h, 0, &.{ "webhook", "edit", "3", "--config", "content_type=form", "--clear-authorization", "--json", "id" });
    try std.testing.expectEqualStrings("{\"id\":3}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"config\":{\"url\":\"https://h/x?token=1\",\"content_type\":\"form\"},\"events\":[\"push\",\"issues_only\"],\"branch_filter\":\"\",\"authorization_header\":\"\"}", h.mock.lastBody(.PATCH, hooks ++ "/3").?);
}

test "gt webhook checks its flags before any request, and says what Forgejo lacks" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "webhook", "create" },
        &.{ "webhook", "create", "https://h", "--url", "https://h" },
        &.{ "webhook", "create", "https://u:p@h/" },
        &.{ "webhook", "create", "https://h", "--events", "nope" },
        &.{ "webhook", "create", "https://h", "--events", "" },
        &.{ "webhook", "create", "https://h", "--type", "slack" },
        &.{ "webhook", "create", "https://h", "--config", "secret=x" },
        &.{ "webhook", "create", "https://h", "--config", "x" },
        &.{ "webhook", "create", "https://h", "--secret-file", "-", "--authorization-header-file", "-" },
        &.{ "webhook", "create", "https://h", "--authorization-header", "a\nb" },
        &.{ "webhook", "edit", "3" },
        &.{ "webhook", "edit", "3", "--active" },
        &.{ "webhook", "edit", "3", "--authorization-header", "x", "--clear-authorization" },
        &.{ "webhook", "test", "3", "--org", "a" },
        &.{ "webhook", "delete", "x" },
    }) |argv| try gt.run(&h, 2, argv);
    try gt.run(&h, 1, &.{ "webhook", "create", "https://h", "--events", "push,workflow_run" });
    try h.expectErr("no workflow_run event");
    try gt.run(&h, 1, &.{ "webhook", "create", "https://h", "--name", "CI" });
    try h.expectErr("have no names");
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt webhook edit requires an explicit authorization decision even on a terminal" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    try gt.run(&h, 2, &.{ "webhook", "edit", "3", "--url", "https://new.test/hook" });
    try h.expectErr("--authorization-header-file");
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt webhook dry runs mask credentials in URL paths without sending them" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "webhook", "create", "https://ci.test/private-hook", "--dry-run", "--json", "id" });
    try h.expectOut("\"url\":\"[REDACTED]\"");
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "private-hook") == null);
    try std.testing.expectEqual(0, h.mock.count(.POST, hooks));
}
