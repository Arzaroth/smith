const std = @import("std");
const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Mock = @import("../testing/Mock.zig");
const fj = @import("shim_fj.zig");

fn start(h: *Harness, routes: []const Mock.Route) !void {
    try h.init(routes, .{});
    errdefer h.deinit();
    try fj.setUp(h);
}

test "fj actions tasks prints how long each took" {
    var h: Harness = undefined;
    try start(&h, &.{.{ .path = "/api/v1/repos/o/r/actions/tasks", .query = "page=2&limit=20", .body =
        \\{"total_count":21,"workflow_runs":[{"run_number":3,"head_sha":"0123456789abcdef","status":"success","name":"build","event":"push",
        \\"display_title":"a commit","run_started_at":"2026-09-01T10:00:00Z","updated_at":"2026-09-02T11:00:05Z"}]}
    }});
    defer h.deinit();
    try fj.run(&h, 0, &.{ "actions", "tasks", "-p", "2", "-r", "o/r" });
    try testing.expectEqualStrings("21 tasks\n#3 (0123456789) success build 1d1h5s (push): a commit\n", h.stdout());
}

test "fj actions variables create changes an existing variable only with --force" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .POST, .path = "/api/v1/repos/o/r/actions/variables/A", .status = 409, .body = "{\"message\":\"exists\"}" },
        .{ .method = .PUT, .path = "/api/v1/repos/o/r/actions/variables/A", .status = 204 },
        .{ .method = .POST, .path = "/api/v1/repos/o/r/actions/variables/B", .status = 201 },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/actions/variables/A", .status = 204 },
        .{ .path = "/api/v1/repos/o/r/actions/variables", .body = "[{\"name\":\"A\",\"data\":\"1\",\"owner_id\":0,\"repo_id\":5},{\"name\":\"B\",\"data\":\"\"}]" },
    });
    defer h.deinit();
    try fj.run(&h, 1, &.{ "actions", "variables", "create", "A", "2", "-r", "o/r" });
    try testing.expectEqual(0, h.mock.count(.PUT, "/api/v1/repos/o/r/actions/variables/A"));
    try fj.run(&h, 0, &.{ "actions", "variables", "create", "A", "2", "-f", "-r", "o/r" });
    try testing.expectEqualStrings("{\"value\":\"2\"}", h.mock.lastBody(.PUT, "/api/v1/repos/o/r/actions/variables/A").?);
    try fj.run(&h, 0, &.{ "actions", "variables", "create", "B", "x", "-r", "o/r" });
    try fj.run(&h, 0, &.{ "actions", "variables", "list", "-v", "-r", "o/r" });
    try testing.expectEqualStrings("(0, 5) A = 1\n(0, 0) B\n", h.stdout());
    try fj.run(&h, 0, &.{ "actions", "variables", "delete", "A", "-r", "o/r" });
}

test "fj actions secrets prints when each was made, never what it holds" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .PUT, .path = "/api/v1/repos/o/r/actions/secrets/KEY", .status = 201 },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/actions/secrets/KEY", .status = 204 },
        .{ .path = "/api/v1/repos/o/r/actions/secrets", .body = "[{\"name\":\"KEY\",\"created_at\":\"2026-12-26T00:03:07Z\"}]" },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "actions", "secrets", "create", "KEY", "hush", "-r", "o/r" });
    try testing.expectEqualStrings("{\"data\":\"hush\"}", h.mock.lastBody(.PUT, "/api/v1/repos/o/r/actions/secrets/KEY").?);
    try testing.expect(std.mem.indexOf(u8, h.stdout(), "hush") == null);
    try fj.run(&h, 0, &.{ "actions", "secrets", "list", "-r", "o/r" });
    try testing.expectEqualStrings("(2026-12-26 0:03:07.0 +00:00:00) KEY\n", h.stdout());
    try fj.run(&h, 0, &.{ "actions", "secrets", "delete", "KEY", "-r", "o/r" });
}

test "fj actions dispatch sends its inputs" {
    var h: Harness = undefined;
    try start(&h, &.{.{ .method = .POST, .path = "/api/v1/repos/o/r/actions/workflows/ci.yml/dispatches", .status = 204 }});
    defer h.deinit();
    try fj.run(&h, 0, &.{ "actions", "dispatch", "ci.yml", "main", "-I", "a=b=c", "-I", "d=", "-r", "o/r" });
    try testing.expectEqualStrings("{\"inputs\":{\"a\":\"b=c\",\"d\":\"\"},\"ref\":\"main\",\"return_run_info\":false}", h.mock.lastBody(.POST, "/api/v1/repos/o/r/actions/workflows/ci.yml/dispatches").?);
    try fj.run(&h, 2, &.{ "actions", "dispatch", "ci.yml", "main", "-I", "a", "-r", "o/r" });
}
