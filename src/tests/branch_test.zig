const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const branches = "/api/v1/repos/o/r/branches";
const rules = "/api/v1/repos/o/r/branch_protections";
const main_branch =
    \\{"name":"main","protected":true,"required_approvals":2,"user_can_push":true,"commit":{"id":"0123456789abcdef","message":"One\n\nbody","timestamp":"2026-01-02T03:04:05Z"}}
;
const rule =
    \\{"rule_name":"main","required_approvals":2,"enable_push":true,"enable_push_whitelist":true,"push_whitelist_usernames":["ann"],"push_whitelist_teams":["devs"],"enable_status_check":true,"status_check_contexts":["ci"]}
;

test "branch list, view, create, rename and delete" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = branches, .body = "[" ++ main_branch ++ "]" },
        .{ .path = branches ++ "/main", .body = main_branch },
        .{ .path = branches ++ "/feat%2Fx", .body = main_branch },
        .{ .method = .POST, .path = branches, .status = 201, .body = main_branch },
        .{ .method = .PATCH, .path = branches ++ "/feat%2Fx", .status = 204 },
        .{ .method = .DELETE, .path = branches ++ "/feat%2Fx", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "branch", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("main\t0123456789\tprotected\tOne\t2026-01-02T03:04:05Z\n", h.stdout());
    try h.expectRun(0, &.{ "branch", "list", "-R", "o/r", "--json" });
    try h.expectOut("user_can_push");
    try h.expectRun(0, &.{ "branch", "view", "main", "-R", "o/r" });
    try h.expectOut("required approvals:\t2");
    try h.expectRun(0, &.{ "branch", "create", "new", "-s", "v1", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"new_branch_name\":\"new\",\"old_ref_name\":\"v1\"}", h.mock.lastBody(.POST, branches).?);
    try h.expectRun(0, &.{ "branch", "rename", "feat/x", "y", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"name\":\"y\"}", h.mock.lastBody(.PATCH, branches ++ "/feat%2Fx").?);
    try h.expectRun(1, &.{ "branch", "delete", "feat/x", "-R", "o/r" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, branches ++ "/feat%2Fx"));
    try h.expectRun(0, &.{ "branch", "delete", "feat/x", "-y", "-R", "o/r" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, branches ++ "/feat%2Fx"));
}

test "branch protection creates a rule, changes only what is given, and reports a dropped pusher" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = rules, .body = "[" ++ rule ++ "]" },
        .{ .path = rules ++ "/main", .body = rule },
        .{ .method = .POST, .path = rules, .status = 201, .body = rule },
        .{ .method = .PATCH, .path = rules ++ "/main", .body = rule },
        .{ .method = .DELETE, .path = rules ++ "/main", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "branch", "protection", "list", "-R", "o/r" });
    try std.testing.expectEqualStrings("main\t2 approvals\tpush: ann, devs\tchecks: ci\n", h.stdout());
    try h.expectRun(0, &.{ "branch", "protection", "view", "main", "-R", "o/r" });
    try h.expectOut("may push:\tann, devs");
    try h.expectRun(0, &.{ "branch", "protection", "set", "rel/*", "--status-check", "ci,lint", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"rule_name\":\"rel/*\",\"required_approvals\":1,\"enable_status_check\":true,\"status_check_contexts\":[\"ci\",\"lint\"]}", h.mock.lastBody(.POST, rules).?);
    try h.expectRun(0, &.{ "branch", "protection", "set", "main", "--no-push", "-R", "o/r" });
    try std.testing.expectEqualStrings("{\"enable_push\":false,\"enable_push_whitelist\":false,\"push_whitelist_usernames\":[],\"push_whitelist_teams\":[]}", h.mock.lastBody(.PATCH, rules ++ "/main").?);
    try h.expectRun(1, &.{ "branch", "protection", "set", "main", "--allow-push", "ann,bo,o/devs", "-R", "o/r" });
    try h.expectErr("only users and teams with write access can push");
    try h.expectRun(1, &.{ "branch", "protection", "set", "main", "--allow-push", "acme/devs", "-R", "o/r" });
    try h.expectErr("not in o");
    try h.expectRun(0, &.{ "branch", "protection", "delete", "main", "--yes", "-R", "o/r" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, rules ++ "/main"));
}
