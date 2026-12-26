const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const tool = @import("../shim/Tool.zig").byName("fj").?;

fn run(h: *Harness, code: u8, argv: []const []const u8) !void {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const got = tool.run(&h.ctx, argv);
    if (got == code) return;
    std.debug.print("fj exited {d}, expected {d}\nstdout:\n{s}\nstderr:\n{s}\n", .{ got, code, h.stdout(), h.stderr() });
    return error.TestUnexpectedExitCode;
}

fn expectOutput(h: *Harness, comptime fmt: []const u8, args: anytype) !void {
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.arena.allocator(), fmt, args), h.stdout());
}

fn writeHosts(h: *Harness) !void {
    const zon = try std.fmt.allocPrint(h.arena.allocator(),
        \\.{{ .hosts = .{{
        \\  .{{ .name = "127.0.0.1:{d}", .scheme = "http", .user = "bot", .token = "b0t", .active = false }},
        \\  .{{ .name = "127.0.0.1:{d}", .scheme = "http", .ssh_host = "git.example", .user = "me", .token = "t0ken" }},
        \\  .{{ .name = "other.test", .user = "me", .token = "t0ken" }},
        \\}} }}
        \\
    , .{ h.mock.port, h.mock.port });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/hosts.zon", .data = zon });
}

test "fj version is the version smith answers as" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try run(&h, 0, &.{"version"});
    try expectOutput(&h, "fj v0.7.0\nCheck for a new version with `fj version --check`\n", .{});
    try run(&h, 0, &.{ "version", "--check" });
    try h.expectOut("update smith instead");
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "fj auth list prints each server once" {
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    try run(&h, 0, &.{ "auth", "list" });
    try expectOutput(&h, "No logins.\n", .{});
    try h.tmp.dir.createDirPath(std.testing.io, "config");
    try writeHosts(&h);
    try run(&h, 0, &.{ "auth", "list" });
    try expectOutput(&h, "127.0.0.1:{d}\nother.test\n", .{h.mock.port});
}

test "fj whoami asks the server --host, the remote or FJ_FALLBACK_HOST names, in that order" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" }}, .{});
    defer h.deinit();
    try writeHosts(&h);
    const base = try h.base();
    try run(&h, 1, &.{"whoami"});
    try h.expectErr("could not find host");
    try run(&h, 0, &.{ "-H", base, "whoami" });
    try expectOutput(&h, "currently signed into me@127.0.0.1:{d}\n", .{h.mock.port});
    try std.testing.expectEqualStrings("token t0ken", h.mock.requests.items[0].authorization.?);
    try h.env.put("FJ_FALLBACK_HOST", base);
    try run(&h, 0, &.{"whoami"});
    try run(&h, 1, &.{ "--host", "https://stranger.test", "whoami" });
    try h.expectErr("not signed in to stranger.test");
    try std.testing.expectEqual(2, h.mock.requests.items.len);
}

test "fj whoami follows the clone's remotes: the only one, the branch's, or --remote" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" }}, .{});
    defer h.deinit();
    try writeHosts(&h);
    const url = try std.fmt.allocPrint(h.arena.allocator(), "{s}/o/r.git", .{try h.base()});
    try h.git(&.{ "init", "-q", "-b", "main", "clone" });
    try h.git(&.{ "-C", "clone", "remote", "add", "origin", url });
    const cwd = try h.path("clone");
    try run(&h, 0, &.{ "-C", cwd, "whoami" });
    try h.git(&.{ "-C", "clone", "remote", "add", "second", "https://second.test/o/r.git" });
    try run(&h, 1, &.{ "-C", cwd, "whoami" });
    try run(&h, 0, &.{ "-C", cwd, "whoami", "-r", "origin" });
    try run(&h, 2, &.{ "-C", cwd, "-H", "second.test", "whoami", "-r", "origin" });
    try run(&h, 2, &.{ "-C", cwd, "whoami", "-r", "origin", "--remote", "second" });
    try h.git(&.{ "-C", "clone", "config", "branch.main.remote", "origin" });
    try run(&h, 0, &.{ "-C", cwd, "whoami" });
}

test "fj refuses what it cannot do rather than ignoring it" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try run(&h, 2, &.{ "whoami", "--nonsense" });
}

test "fj acts on the server a repository's URL names, http included" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .PATCH, .path = "/api/v1/repos/o/r/issues/7", .body = "{\"number\":7,\"title\":\"One\"}" }}, .{ .config = false });
    defer h.deinit();
    const ref = try std.fmt.allocPrint(h.arena.allocator(), "{s}/o/r#7", .{try h.base()});
    try run(&h, 0, &.{ "issue", "close", ref });
}

test "fj comments with an empty text rather than opening the editor on it" {
    var h: Harness = undefined;
    const issue = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4}" },
        .{ .method = .PATCH, .path = issue, .body = "{\"number\":7,\"title\":\"One\"}" },
    }, .{});
    defer h.deinit();
    try h.env.put("FJ_FALLBACK_HOST", try h.base());
    try h.env.put("SMITH_EDITOR", "false");
    try run(&h, 0, &.{ "issue", "close", "o/r#7", "-w", "" });
    try std.testing.expectEqualStrings("{\"body\":\"\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try run(&h, 1, &.{ "issue", "close", "o/r#7", "-w" });
    try h.expectErr("editor exited with an error");
}

test "fj rejects ambiguous targets and invalid invocation settings before making a request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("FJ_FALLBACK_HOST", try h.base());
    try run(&h, 2, &.{ "release", "delete", "-r", "o/r", "--repo", "a/b", "one" });
    try run(&h, 2, &.{ "release", "delete", "-r", "https://example.invalid/sub/o/r", "one" });
    try run(&h, 2, &.{ "--style", "unknown", "version" });
    try run(&h, 2, &.{ "version", "--style", "minimal" });
    try run(&h, 1, &.{ "-C", "missing", "repo", "delete", "o/r" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "fj rejects excessive nesting in remote forms" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    var line: usize = 0;
    try std.testing.expectError(error.InvalidYaml, @import("../shim/yaml.zig").parse(h.ctx.alloc, (@as([100]u8, @splat('[')) ++ "x" ++ @as([100]u8, @splat(']'))), &line));
    try std.testing.expectError(error.InvalidRegex, @import("../shim/regex.zig").matches(h.ctx.alloc, (@as([100]u8, @splat('(')) ++ "x" ++ @as([100]u8, @splat(')'))), "x"));
}

test "fj has an explicit answer for every recorded command" {
    try std.testing.expectEqual(0, tool.pending());
}

test "fj takes version as a command only" {
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    try run(&h, 2, &.{"--version"});
    try run(&h, 0, &.{"version"});
}

test "fj rejects repository paths that change the request target" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("FJ_FALLBACK_HOST", try h.base());
    for ([_][]const u8{ "o/r?x", "o/r#x", "o/..", "o/r%3fx", "git@example.test:more/o/r.git" }) |bad| {
        try run(&h, 2, &.{ "repo", "edit", bad, "--unset-avatar" });
    }
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "fj explicit SSH URLs find the configured API host" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/o/r/subscription", .status = 204 }}, .{});
    defer h.deinit();
    try writeHosts(&h);
    for ([_][]const u8{ "git@git.example:o/r.git", "ssh://git@git.example/o/r.git" }) |url|
        try run(&h, 0, &.{ "repo", "watch-status", url });
    try std.testing.expectEqual(2, h.mock.count(.GET, "/api/v1/repos/o/r/subscription"));
}

test "fj time of merge preserves a nonzero offset" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const text = try @import("../shim/fj_issue.zig").longTime(&h.ctx, "2026-03-01T12:00:00+02:00", true);
    try std.testing.expect(std.mem.endsWith(u8, text, " GMT+02:00"));
}
