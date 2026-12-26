const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const one = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"open\",\"pull_request\":null}";
const two = "{\"id\":10,\"number\":2,\"title\":\"Two\",\"state\":\"open\",\"pull_request\":null}";

test "gt issue list --select shows the pick and runs what is chosen next" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/issues", .body = "[" ++ one ++ "," ++ two ++ "]" },
        .{ .path = "/api/v1/repos/o/r/issues/2", .body = two },
        .{ .method = .PATCH, .path = "/api/v1/repos/o/r/issues/2", .body = two },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "issue", "list", "--select" });
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    h.ctx.stdin_data = "tw\n2\n2\n";
    try gt.run(&h, 0, &.{ "issue", "list", "--select" });
    try h.expectErr("  2  #2 Two");
    try std.testing.expectEqualStrings("{\"state\":\"closed\"}", h.mock.lastBody(.PATCH, "/api/v1/repos/o/r/issues/2").?);
    h.ctx.stdin_data = "";
    try gt.run(&h, 3, &.{ "issue", "list", "--select" });
    try gt.run(&h, 2, &.{ "issue", "list", "--select", "--json", "number" });
}

test "gt notification list --all-accounts merges the inboxes and reports the login that failed" {
    var h: Harness = undefined;
    const note = "{\"id\":1,\"updated_at\":\"2026-01-0" ++ "1T00:00:00Z\",\"repository\":{\"full_name\":\"o/r\"},\"subject\":{\"title\":\"a\"}}";
    const later = "{\"id\":2,\"updated_at\":\"2026-01-02T00:00:00Z\",\"repository\":{\"full_name\":\"o/r\"},\"subject\":{\"title\":\"b\"}}";
    try h.init(&.{
        .{ .path = "/api/v1/notifications", .body = "[" ++ note ++ "]", .times = 1 },
        .{ .path = "/api/v1/notifications", .body = "[" ++ later ++ "]", .times = 1 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
    }, .{});
    defer h.deinit();
    const zon = try std.fmt.allocPrint(h.ctx.alloc,
        \\.{{ .hosts = .{{
        \\  .{{ .name = "127.0.0.1:{0d}", .scheme = "http", .user = "me", .token = "a" }},
        \\  .{{ .name = "127.0.0.1:{0d}", .scheme = "http", .user = "bot", .token = "b", .active = false }},
        \\}} }}
    , .{h.mock.port});
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/hosts.zon", .data = zon });
    try gt.run(&h, 0, &.{ "notification", "list", "--all-accounts", "--json", "id" });
    try std.testing.expectEqualStrings("[{\"id\":2},{\"id\":1}]\n", h.stdout());
    try gt.run(&h, 1, &.{ "notification", "list", "--all-accounts", "--json", "id" });
    try gt.run(&h, 2, &.{ "notification", "list", "--all-accounts", "--page", "2" });
}

test "gt selection cannot invoke a hidden action or parse an option as a release tag" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/issues", .body = "[" ++ one ++ "," ++ two ++ "]" },
        .{ .path = "/api/v1/repos/o/r/issues/2", .body = two },
        .{ .path = "/api/v1/repos/o/r/releases", .body = "[{\"tag_name\":\"--sudo=alice\",\"name\":\"Suspicious\"}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    h.ctx.stdin_data = "tw\n1\n2\nDone\n2\n4\n";
    try gt.run(&h, 0, &.{ "issue", "list", "--select" });
    try h.expectErr("there is no 1");
    try h.expectErr("there is no 2");
    try std.testing.expectEqual(0, h.mock.count(.PATCH, "/api/v1/repos/o/r/issues/2"));
    h.ctx.stdin_data = "1\n";
    try gt.run(&h, 1, &.{ "release", "list", "--select" });
    try h.expectErr("invalid release tag");
}
