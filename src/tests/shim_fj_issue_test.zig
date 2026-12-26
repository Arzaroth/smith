const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

test "fj issue close validates each explicit server and the repository root before writing" {
    var h: Harness = undefined;
    const endpoint = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{.{ .method = .PATCH, .path = endpoint, .body = "{\"number\":7,\"title\":\"One\",\"state\":\"closed\"}" }}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.clone("clone", "o", "r");
    const a = h.arena.allocator();
    const base = try h.base();
    const authority = base["http://".len..];
    const qualified = try std.fmt.allocPrint(a, "{s}/o/r#7", .{authority});
    const secure = try std.fmt.allocPrint(a, "https://{s}", .{authority});
    const secure_repo = try std.fmt.allocPrint(a, "{s}/o/r#7", .{secure});

    try h.git(&.{ "-C", "clone", "remote", "add", "different", "https://other.invalid/o/r" });
    try h.git(&.{ "-C", "clone", "remote", "add", "nested", "git@other.invalid:prefix/o/r.git" });
    try h.git(&.{ "-C", "clone", "remote", "add", "secure", try std.fmt.allocPrint(a, "{s}/o/r", .{secure}) });
    try fj.run(&h, 2, &.{ "issue", "close", "7", "--remote", "nested" });
    try fj.run(&h, 2, &.{ "issue", "close", "git@other.invalid:prefix/o/r.git#7" });
    try fj.run(&h, 2, &.{ "issue", "close", "o/r?x#7" });
    try fj.run(&h, 2, &.{ "--host", "other.invalid", "issue", "close", qualified, "-w", "stop" });
    try fj.run(&h, 2, &.{ "issue", "close", qualified, "--remote", "different" });
    try fj.run(&h, 2, &.{ "--host", secure, "issue", "close", "o/r#7" });
    try fj.run(&h, 2, &.{ "issue", "close", secure_repo });
    try fj.run(&h, 2, &.{ "issue", "close", "7", "--remote", "secure" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);

    try fj.run(&h, 0, &.{ "--host", base, "issue", "close", qualified, "--remote", "origin" });
    try std.testing.expectEqual(1, h.mock.count(.PATCH, endpoint));
}

test "fj issue close comments first and prints what it closed" {
    var h: Harness = undefined;
    const issue = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4}" },
        .{ .method = .PATCH, .path = issue, .body = "{\"number\":7,\"title\":\"One\",\"state\":\"closed\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "close", "o/r#7", "-w", "all done" });
    try std.testing.expectEqualStrings("Closed issue #7: \"One\"\n", h.stdout());
    try std.testing.expectEqualStrings("{\"body\":\"all done\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try fj.run(&h, 2, &.{ "issue", "close", "o/r#x" });
}
