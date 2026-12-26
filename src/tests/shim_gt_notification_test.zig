const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const user: Harness.Mock.Route = .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" };
const settings: Harness.Mock.Route = .{ .path = "/api/v1/settings/api", .body = "{\"max_response_items\":50}" };

inline fn notice(comptime id: []const u8, comptime repo: []const u8, comptime at: []const u8, comptime rest: []const u8) []const u8 {
    return "{\"id\":" ++ id ++ ",\"repository\":{\"full_name\":\"" ++ repo ++ "\"},\"updated_at\":\"2026-01-0" ++ at ++ "T00:00:00Z\",\"subject\":{\"title\":\"t\",\"type\":\"Issue\",\"state\":\"open\",\"url\":\"http://h/api/v1/repos/" ++ repo ++ "/issues/" ++ id ++ "\"}," ++ rest ++ "}";
}

test "gt notification list takes the scope it is given" {
    const mine = notice("7", "o/r", "1", "\"unread\":true");
    var h: Harness = undefined;
    try h.init(&.{
        user,
        .{ .path = "/api/v1/repos/o/r/notifications", .query = "status-types=unread&status-types=pinned&subject-type=issue", .body = "[" ++ mine ++ "]" },
        .{ .path = "/api/v1/notifications", .body = "[" ++ mine ++ "," ++ notice("8", "a/b", "1", "\"unread\":true") ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "notification", "list", "--type", "issue", "--json", "id,number,user" });
    try std.testing.expectEqualStrings("[{\"id\":7,\"number\":7,\"user\":\"me\"}]\n", h.stdout());
    _ = h.env.swapRemove("GITEA_CLI_REPO");
    try gt.run(&h, 0, &.{ "notification", "list", "--json", "id" });
    try std.testing.expectEqualStrings("[{\"id\":7},{\"id\":8}]\n", h.stdout());
}

test "gt notification list --all-accounts merges the inboxes that answer" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/notifications", .body = "[" ++ notice("1", "o/r", "1", "\"unread\":true") ++ "]", .times = 1 },
        .{ .path = "/api/v1/notifications", .body = "[" ++ notice("2", "o/r", "2", "\"unread\":true") ++ "]", .times = 1 },
        .{ .path = "/api/v1/notifications", .body = "[" ++ notice("1", "o/r", "1", "\"unread\":true") ++ "]", .times = 1 },
        .{ .path = "/api/v1/notifications", .status = 500, .times = 1 },
        .{ .path = "/api/v1/notifications", .status = 500 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const name = try std.fmt.allocPrint(h.ctx.alloc, "127.0.0.1:{d}", .{h.mock.port});
    try h.tmp.dir.writeFile(h.ctx.io, .{ .sub_path = "config/hosts.zon", .data = try std.fmt.allocPrint(h.ctx.alloc,
        \\.{{ .hosts = .{{
        \\  .{{ .name = "{0s}", .scheme = "http", .user = "bob", .token = "b" }},
        \\  .{{ .name = "{0s}", .scheme = "http", .user = "ann", .token = "a" }},
        \\}} }}
    , .{name}) });
    try gt.run(&h, 0, &.{ "notification", "list", "--all-accounts", "--json", "id,user" });
    try std.testing.expectEqualStrings("[{\"id\":2,\"user\":\"bob\"},{\"id\":1,\"user\":\"ann\"}]\n", h.stdout());
    try gt.run(&h, 1, &.{ "notification", "list", "--all-accounts", "--json", "id,user" });
    try std.testing.expectEqualStrings("[{\"id\":1,\"user\":\"ann\"}]\n", h.stdout());
    try gt.run(&h, 1, &.{ "notification", "list", "--all-accounts" });
    try gt.run(&h, 4, &.{ "notification", "list", "--all-accounts", "--user", "eve" });
    try gt.run(&h, 2, &.{ "notification", "list", "--all-accounts", "--page", "2" });
}

test "gt notification view marks as read what was not pinned" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/notifications/threads/7", .body = notice("7", "o/r", "1", "\"unread\":true") },
        .{ .path = "/api/v1/notifications/threads/8", .body = notice("8", "o/r", "1", "\"unread\":true,\"pinned\":true") },
        .{ .path = "/api/v1/notifications/threads/9", .body = notice("9", "a/b", "1", "\"unread\":true") },
        .{ .method = .PATCH, .path = "/api/v1/notifications/threads/7", .query = "to-status=read", .status = 205 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "notification", "view", "7", "--json", "id,unread" });
    try std.testing.expectEqualStrings("{\"id\":7,\"unread\":false}\n", h.stdout());
    try gt.run(&h, 0, &.{ "notification", "view", "8", "--json", "unread" });
    try std.testing.expectEqualStrings("{\"unread\":true}\n", h.stdout());
    try gt.run(&h, 1, &.{ "notification", "view", "9" });
    try h.expectErr("belongs to a/b");
}

test "gt notification marks the chosen ones, or all with a status" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/notifications/threads/7", .body = notice("7", "o/r", "1", "\"unread\":true") },
        .{ .path = "/api/v1/notifications/threads/8", .body = notice("8", "o/r", "1", "\"pinned\":true") },
        .{ .method = .PATCH, .path = "/api/v1/notifications/threads/7", .query = "to-status=pinned", .status = 205, .body = notice("7", "o/r", "1", "\"pinned\":true") },
        .{ .method = .PATCH, .path = "/api/v1/notifications/threads/8", .query = "to-status=read", .status = 205, .body = notice("8", "o/r", "1", "\"unread\":false") },
        .{ .method = .PUT, .path = "/api/v1/repos/o/r/notifications", .status = 205, .body = "[" ++ notice("7", "o/r", "1", "\"unread\":false") ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "notification", "pin", "7", "--json", "pinned" });
    try std.testing.expectEqualStrings("{\"pinned\":true}\n", h.stdout());
    try gt.run(&h, 1, &.{ "notification", "unpin", "7", "8", "--json", "id" });
    try h.expectErr("notification 7 is not pinned");
    try std.testing.expectEqualStrings("[{\"id\":8}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "notification", "mark-read", "--all", "--status", "unread,pinned", "--until", "2026-01-02", "--json", "id" });
    try std.testing.expectEqualStrings("[{\"id\":7}]\n", h.stdout());
    try std.testing.expectEqualStrings("/api/v1/repos/o/r/notifications?last_read_at=2026-01-02T00%3A00%3A00Z&status-types=unread&status-types=pinned&to-status=read", h.mock.requests.items[h.mock.requests.items.len - 1].target);
}

test "gt notification refuses marks that say too little or too much" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "notification", "pin" },
        &.{ "notification", "pin", "7", "--all" },
        &.{ "notification", "pin", "7", "#7" },
        &.{ "notification", "pin", "7", "--status", "read" },
        &.{ "notification", "unpin", "--all", "--status", "read" },
        &.{ "notification", "watch", "--interval", "10ms" },
        &.{ "notification", "watch", "--timeout", "-1s" },
        &.{ "notification", "watch", "--timeout", "soon" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt notification watch prints each change once and sits out an outage" {
    const first = notice("7", "o/r", "1", "\"unread\":true");
    const second = notice("8", "o/r", "2", "\"unread\":true");
    const list = "/api/v1/repos/o/r/notifications";
    var h: Harness = undefined;
    try h.init(&.{
        settings,
        .{ .path = list, .body = "[" ++ first ++ "]", .times = 1 },
        .{ .path = list, .status = 503, .times = 1 },
        .{ .path = list, .body = "[" ++ second ++ "," ++ first ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "notification", "watch", "--interval", "1s", "--timeout", "2500ms", "--csv", "id,title" });
    try std.testing.expectEqualStrings("id,title\n7,t\n8,t\n", h.stdout());
    try std.testing.expectEqualStrings("", h.stderr());
}

test "gt notification watch fails when the server never answered" {
    var h: Harness = undefined;
    try h.init(&.{ settings, .{ .path = "/api/v1/repos/o/r/notifications", .status = 503 } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "notification", "watch", "--timeout", "1s", "--json", "id" });
    try h.expectErr("503");
}

test "gt notification watch avoids an extra request at a full window boundary" {
    const first = notice("7", "o/r", "1", "\"unread\":true");
    const list = "/api/v1/repos/o/r/notifications";
    var h: Harness = undefined;
    try h.init(&.{
        settings,
        .{ .path = list, .query = "page=2", .status = 503 },
        .{ .path = list, .body = "[" ++ first ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "notification", "list", "--all-accounts", "--remote", "upstream" });
    try gt.run(&h, 0, &.{ "notification", "watch", "--limit", "1", "--timeout", "1s", "--csv", "id" });
    try std.testing.expectEqualStrings("id\n7\n", h.stdout());
    try std.testing.expectEqual(1, h.mock.count(.GET, list));
}
