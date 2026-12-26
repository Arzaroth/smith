const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const actions = "/api/v1/repos/o/r/actions";
const missing = "{\"message\":\"variable not found\"}";

test "gt secret set reads its value from a flag, a file or standard input" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .PUT, .path = actions ++ "/secrets/key", .status = 201 },
        .{ .method = .PUT, .path = "/api/v1/user/actions/secrets/KEY", .status = 201 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "secret", "set", "key", "-b", "v\n", "--json", "name,description" });
    try std.testing.expectEqualStrings("{\"description\":\"\",\"name\":\"KEY\"}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"data\":\"v\\n\"}", h.mock.lastBody(.PUT, actions ++ "/secrets/key").?);
    h.ctx.stdin_data = "piped\r\n";
    try gt.run(&h, 0, &.{ "secret", "set", "KEY", "--account" });
    try std.testing.expectEqualStrings("{\"data\":\"piped\"}", h.mock.lastBody(.PUT, "/api/v1/user/actions/secrets/KEY").?);
    try gt.run(&h, 0, &.{ "secret", "set", "key", "-b", "hush", "--dry-run", "--json", "name" });
    try h.expectOut("[REDACTED]");
}

test "gt variable set creates or updates each line of a file and goes on past a failure" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = actions ++ "/variables/A", .body = "{\"name\":\"A\",\"data\":\"0\"}" },
        .{ .method = .PUT, .path = actions ++ "/variables/A", .status = 403, .body = "{\"message\":\"no\"}", .times = 1 },
        .{ .method = .PUT, .path = actions ++ "/variables/A", .status = 204 },
        .{ .path = actions ++ "/variables/B", .status = 404, .body = missing },
        .{ .method = .POST, .path = actions ++ "/variables/B", .status = 201 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "A=1\nB=2\n";
    try gt.run(&h, 1, &.{ "variable", "set", "-f", "-", "--json", "name,value" });
    try std.testing.expectEqualStrings("[{\"name\":\"B\",\"value\":\"2\"}]\n", h.stdout());
    try std.testing.expectEqualStrings("{\"value\":\"2\"}", h.mock.lastBody(.POST, actions ++ "/variables/B").?);
    h.ctx.stdin_data = "A=1\n";
    try gt.run(&h, 0, &.{ "variable", "set", "-f", "-", "--json", "name" });
    try std.testing.expectEqualStrings("[{\"name\":\"A\"}]\n", h.stdout());
    try std.testing.expectEqualStrings("{\"name\":\"A\",\"value\":\"1\"}", h.mock.lastBody(.PUT, actions ++ "/variables/A").?);
    try gt.run(&h, 0, &.{ "variable", "view", "A", "--json", "name,value,description" });
    try std.testing.expectEqualStrings("{\"description\":\"\",\"name\":\"A\",\"value\":\"0\"}\n", h.stdout());
}

test "gt secret and variable check names and values before any request, and say what Forgejo lacks" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "secret", "set" },
        &.{ "secret", "set", "A" },
        &.{ "secret", "set", "1A", "-b", "x" },
        &.{ "secret", "set", "GITHUB_X", "-b", "x" },
        &.{ "secret", "set", "ci", "-b", "x" },
        &.{ "secret", "set", "A", "-b", "" },
        &.{ "secret", "set", "A", "-b", " \n" },
        &.{ "secret", "set", "A", "-b", "\xff" },
        &.{ "secret", "set", "A", "-b", "x", "--body-file", "-" },
        &.{ "secret", "set", "A", "-f", "x" },
        &.{ "secret", "set", "A", "-b", "x", "--org", "a", "--remote", "upstream" },
        &.{ "variable", "set", "-f", "x", "-b", "y" },
        &.{ "variable", "set", "A", "-b", "x", "--account", "--org", "a" },
        &.{ "variable", "view", "a-b" },
        &.{ "variable", "delete", "a-b" },
    }) |argv| try gt.run(&h, 2, argv);
    h.ctx.stdin_data = "A=1\na=2\n";
    try gt.run(&h, 2, &.{ "secret", "set", "-f", "-" });
    try gt.run(&h, 1, &.{ "variable", "set", "A", "-b", "x", "--global" });
    try h.expectErr("no variables of the whole instance");
    try gt.run(&h, 1, &.{ "secret", "set", "A", "-b", "x", "-d", "why" });
    try h.expectErr("no description of a secret");
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt secret delete asks, naming the secret as it is stored" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .DELETE, .path = "/api/v1/orgs/a/actions/secrets/key", .status = 204 }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "secret", "delete", "key", "--org", "a" });
    try h.expectErr("confirmation required to delete secret KEY from organization a");
    try gt.run(&h, 0, &.{ "secret", "delete", "key", "--org", "a", "--yes" });
}
