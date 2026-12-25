const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const one = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"open\",\"pull_request\":null}";
const issue = "/api/v1/repos/o/r/issues/1";

test "gt issue close goes on past an issue that fails and exits with its code" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .method = .PATCH, .path = issue, .body = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"closed\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "issue", "close", "7", "1", "--json", "number,state" });
    try std.testing.expectEqualStrings("[{\"number\":1,\"state\":\"closed\"}]\n", h.stdout());
    try h.expectErr("#7: failed");
    try gt.run(&h, 0, &.{ "issue", "close", "o/r#1", "--json", "state" });
    try std.testing.expectEqualStrings("{\"state\":\"closed\"}\n", h.stdout());
}

test "gt issue close takes its comment back when the change fails" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4,\"html_url\":\"u\"}" },
        .{ .method = .PATCH, .path = issue, .status = 403, .body = "{\"message\":\"no\"}" },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/issues/comments/4", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "issue", "close", "1", "-c", "Done" });
    try std.testing.expectEqualStrings("{\"body\":\"Done\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/repos/o/r/issues/comments/4"));
}

test "gt refuses selections that repeat or span repositories before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "issue", "close", "1", "#1" },
        &.{ "issue", "close", "a/b#1", "o/r#2" },
        &.{ "issue", "close", "a/b#1", "2" },
        &.{ "issue", "close", "one" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt --dry-run reads, reports the writes and sends none" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue, .body = one }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "close", "1", "--dry-run", "--json", "number" });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.ctx.alloc, "{{\"dry_run\":true,\"requests\":[{{\"body\":{{\"state\":\"closed\"}},\"method\":\"PATCH\",\"url\":\"{s}{s}\"}}]}}\n", .{ try h.base(), issue }), h.stdout());
    try std.testing.expectEqual(1, h.mock.requests.items.len);
}

test "gt --sudo acts as another user" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue, .body = one }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "reopen", "1", "--sudo", "bob" });
    try std.testing.expectEqualStrings("bob", h.mock.requests.items[0].header("sudo").?);
    try h.expectErr("Issue o/r#1 (One) is already open");
}
