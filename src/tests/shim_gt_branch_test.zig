const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const branches = "/api/v1/repos/o/r/branches";
const rules = "/api/v1/repos/o/r/branch_protections";
const feat =
    \\{"name":"feat","protected":false,"required_approvals":0,"user_can_push":true,"user_can_merge":true,"commit":{"id":"abc","message":"m\n","timestamp":"2026-01-02T03:04:05+01:00"}}
;

test "branch view prints gt's object, and create checks its source first" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = branches ++ "/feat", .body = feat },
        .{ .path = "/api/v1/repos/o/r/commits", .query = "sha=v1", .body = "[]" },
        .{ .method = .POST, .path = branches, .status = 201, .body = feat },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "branch", "view", "feat", "--json", "name,sha,can_push,updated_at" });
    try std.testing.expectEqualStrings("{\"can_push\":true,\"name\":\"feat\",\"sha\":\"abc\",\"updated_at\":\"2026-01-02T02:04:05Z\"}\n", h.stdout());
    try gt.run(&h, 0, &.{ "branch", "create", "new", "--source", "v1" });
    try std.testing.expectEqualStrings("{\"new_branch_name\":\"new\",\"old_ref_name\":\"v1\"}", h.mock.lastBody(.POST, branches).?);
    try gt.run(&h, 1, &.{ "branch", "create", "new", "--source", "gone" });
    try std.testing.expectEqual(1, h.mock.count(.POST, branches));
    try gt.run(&h, 2, &.{ "branch", "create", "bad..name" });
    try gt.run(&h, 2, &.{ "branch", "create", "x", "--source", " " });
}

test "branch delete needs every branch and a confirmation" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = branches ++ "/feat", .body = feat },
        .{ .method = .DELETE, .path = branches ++ "/feat", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "branch", "delete", "feat" });
    try gt.run(&h, 2, &.{ "branch", "delete", "feat", "feat", "--yes" });
    try gt.run(&h, 1, &.{ "branch", "delete", "feat", "gone", "--yes" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, branches ++ "/feat"));
    try gt.run(&h, 0, &.{ "branch", "delete", "feat", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, branches ++ "/feat"));
}

test "branch protect escapes a branch's name and refuses what Forgejo lacks" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = branches ++ "/a%7Bb", .body = feat },
        .{ .path = rules ++ "/kept", .body = "{}" },
        .{ .method = .PATCH, .path = rules ++ "/kept", .body = "{\"push_whitelist_usernames\":[]}" },
        .{ .method = .POST, .path = rules, .status = 201, .body = "{}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "branch", "protect", "a{b" });
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, rules).?, "\"rule_name\":\"a\\\\{b\",\"required_approvals\":1,\"enable_push\":false") != null);
    try gt.run(&h, 0, &.{ "branch", "protect", "--pattern", "kept" });
    try h.expectErr("already protected");
    try gt.run(&h, 1, &.{ "branch", "protect", "--pattern", "kept", "--allow-push", "bo" });
    try h.expectErr("without bo");
    const before = h.mock.requests.items.len;
    try gt.run(&h, 2, &.{ "branch", "protect", "feat", "--allow-delete", "bo" });
    try h.expectErr("Forgejo's branch protection has no list");
    try gt.run(&h, 2, &.{ "branch", "protect", "feat", "--require-merge-queue" });
    try h.expectErr("no merge queue");
    try gt.run(&h, 2, &.{ "branch", "protect", "feat", "--merge-queue-wait", "90s" });
    try gt.run(&h, 2, &.{ "branch", "protect", "feat", "--pattern", "x" });
    try gt.run(&h, 2, &.{ "branch", "protect" });
    try std.testing.expectEqual(before, h.mock.requests.items.len);
}

test "branch unprotect refuses dot segments and ambiguous literal rules" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = rules ++ "/a%7Bb", .body = "{}" },
        .{ .path = rules ++ "/a%5C%7Bb", .body = "{}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const u8{ ".", "..", "a/../b" }) |name| try gt.run(&h, 2, &.{ "branch", "unprotect", name, "--yes" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try gt.run(&h, 1, &.{ "branch", "unprotect", "a{b", "--yes" });
    try h.expectErr("both a literal protection rule");
    for (h.mock.requests.items) |request| try std.testing.expectEqual(.GET, request.method);
}
