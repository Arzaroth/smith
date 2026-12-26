const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const root = "/api/v1/repos/o/r";
const base = root ++ "/milestones";
const one = "{\"id\":1,\"title\":\"v1\",\"state\":\"closed\"}";
const two = "{\"id\":2,\"title\":\"1\",\"state\":\"open\"}";
const items = "[" ++ one ++ "," ++ two ++ "]";

test "gt milestones preserve the selected state, treat numeric titles explicitly and require confirmation" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = base, .query = "state=all", .body = items },
        .{ .path = base ++ "/1", .body = one },
        .{ .path = base ++ "/1", .method = .PATCH, .body = one },
        .{ .path = base ++ "/2", .method = .PATCH, .body = two },
        .{ .path = base ++ "/2", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "milestone", "create", "a", "--title", "b" });
    try gt.run(&h, 1, &.{ "milestone", "create", "v1" });
    try gt.run(&h, 0, &.{ "milestone", "create", "v1", "--force", "--deadline", "2027-01-30", "--json", "id,state" });
    try std.testing.expectEqualStrings("{\"id\":1,\"state\":\"closed\"}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"title\":\"v1\",\"due_on\":\"2027-01-30T23:59:59Z\"}", h.mock.lastBody(.PATCH, base ++ "/1").?);
    try gt.run(&h, 0, &.{ "milestone", "close", "1", "--by-name" });
    try std.testing.expectEqualStrings("{\"state\":\"closed\"}", h.mock.lastBody(.PATCH, base ++ "/2").?);
    try gt.run(&h, 0, &.{ "milestone", "edit", "1", "--description", "new" });
    try std.testing.expectEqualStrings("{\"description\":\"new\"}", h.mock.lastBody(.PATCH, base ++ "/1").?);
    try gt.run(&h, 2, &.{ "milestone", "delete", "1", "--by-name" });
    try gt.run(&h, 0, &.{ "milestone", "delete", "1", "--by-name", "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, base ++ "/2"));
    try gt.run(&h, 0, &.{ "milestone", "delete", "1", "--by-name", "--yes", "--json", "title" });
    try std.testing.expectEqualStrings("{\"title\":\"1\"}\n", h.stdout());
}

test "gt milestone issue remove leaves another milestone in place" {
    var h: Harness = undefined;
    const issue = root ++ "/issues/4";
    try h.init(&.{
        .{ .path = base ++ "/1", .body = one },
        .{ .path = issue, .body = "{\"number\":4,\"milestone\":" ++ two ++ "}" },
        .{ .path = issue, .method = .PATCH, .body = "{\"number\":4,\"milestone\":" ++ one ++ "}" },
        .{ .path = root ++ "/issues", .query = "milestones=1", .body = "[{\"number\":4}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "milestone", "issue", "remove", "1", "#4" });
    try std.testing.expectEqual(0, h.mock.count(.PATCH, issue));
    try gt.run(&h, 0, &.{ "milestone", "issue", "add", "1", "4", "--json", "number" });
    try std.testing.expectEqualStrings("{\"milestone\":1}", h.mock.lastBody(.PATCH, issue).?);
    try gt.run(&h, 0, &.{ "milestone", "issue", "list", "1", "--json", "number" });
    try std.testing.expectEqualStrings("[{\"number\":4}]\n", h.stdout());
}
