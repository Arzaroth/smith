const std = @import("std");
const app = @import("../app.zig");
const gt = @import("../shim/gt.zig");
const Harness = @import("../testing/Harness.zig");

fn run(h: *Harness, code: u8, argv: []const []const u8) !void {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const got = app.runAsGt(&h.ctx, argv);
    if (got == code) return;
    std.debug.print("gt exited {d}, expected {d}\nstdout:\n{s}\nstderr:\n{s}\n", .{ got, code, h.stdout(), h.stderr() });
    return error.TestUnexpectedExitCode;
}

fn expectOutput(h: *Harness, comptime fmt: []const u8, args: anytype) !void {
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.arena.allocator(), fmt, args), h.stdout());
}

/// Two accounts on the mock, `me` active, and one on a port nobody serves.
fn writeHosts(h: *Harness, default: []const u8) !void {
    const zon = try std.fmt.allocPrint(h.arena.allocator(),
        \\.{{ {s} .hosts = .{{
        \\  .{{ .name = "127.0.0.1:{d}", .scheme = "http", .user = "bot", .token = "b0t", .active = false }},
        \\  .{{ .name = "127.0.0.1:{d}", .scheme = "http", .user = "me", .token = "t0ken", .ssh_host = "ssh.test" }},
        \\  .{{ .name = "127.0.0.1:1", .scheme = "http", .user = "me", .token = "t0ken" }},
        \\}} }}
        \\
    , .{ default, h.mock.port, h.mock.port });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/hosts.zon", .data = zon });
}

test "smith is gt when called gt" {
    for ([_][]const u8{ "gt", "/home/me/.local/bin/gt", "gt.exe" }) |name| try std.testing.expect(gt.isCalled(name));
    for ([_][]const u8{ "smith", "/opt/gt/smith", "gtk" }) |name| try std.testing.expect(!gt.isCalled(name));
}

test "gt version names both programs; what gt cannot answer fails" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try run(&h, 0, &.{"version"});
    try expectOutput(&h, "gt version 2.0.0 (smith {s})\n", .{app.version});
    try run(&h, 1, &.{ "pr", "list" });
    try h.expectErr("unknown command \"pr\" for \"gt\"");
}

test "gt auth status lists the asked fields without calling a server" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try writeHosts(&h, "");
    const base = try h.base();
    try run(&h, 0, &.{ "auth", "status", "--json", "host,user,active" });
    try expectOutput(&h,
        \\[{{"host":"{s}","user":"bot","active":false}},{{"host":"{s}","user":"me","active":true}},{{"host":"http://127.0.0.1:1","user":"me","active":true}}]
        \\
    , .{ base, base });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try run(&h, 0, &.{ "auth", "status", "--json", "user,verified" });
    try h.expectOut("{\"user\":\"bot\",\"verified\":null}");
    try run(&h, 1, &.{ "auth", "status", "--json", "host,token" });
    try h.expectErr("unknown field \"token\"");
}

test "gt auth status prints an empty list when signed out" {
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    try run(&h, 0, &.{ "auth", "status", "--verify", "--json", "host,user,active,verified,error" });
    try expectOutput(&h, "[]\n", .{});
}

test "gt auth status --verify tells a rejected token from a server that gave no verdict" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .status = 401, .times = 1 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}", .times = 1 },
        .{ .path = "/api/v1/user", .status = 502 },
    }, .{});
    defer h.deinit();
    try writeHosts(&h, "");
    try run(&h, 0, &.{ "auth", "status", "--verify", "--json", "verified,error" });
    try h.expectOut("[{\"verified\":false,\"error\":\"the token is invalid or expired; run `smith auth login`\"},{\"verified\":true,\"error\":null},{\"verified\":false,\"error\":\"cannot reach 127.0.0.1:1: ");
    try std.testing.expectEqualStrings("token b0t", h.mock.requests.items[0].authorization.?);
    try std.testing.expectEqualStrings("token t0ken", h.mock.requests.items[1].authorization.?);
    try std.testing.expectEqualStrings("", h.stderr());
    try run(&h, 0, &.{ "auth", "status", "--verify", "--json", "error" });
    try h.expectOut(": it answered HTTP 502\"");
}

test "gt config get prints the default server and a server's ssh host" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try writeHosts(&h, "");
    const base = try h.base();
    try run(&h, 1, &.{ "config", "get", "default_host" });
    try run(&h, 0, &.{ "config", "get", "ssh_host", "--host", base });
    try expectOutput(&h, "ssh.test\n", .{});
    try run(&h, 1, &.{ "config", "get", "ssh_host", "--host", "http://127.0.0.1:1" });
    try expectOutput(&h, "", .{});
    try writeHosts(&h, ".default_host = \"127.0.0.1:1\",");
    try run(&h, 0, &.{ "config", "get", "default_host" });
    try expectOutput(&h, "http://127.0.0.1:1\n", .{});
}

test "gt api sends the account's token and splits the head from the body" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/pulls", .raw = "HTTP/1.1 200 OK\r\nLink: <http://x/?page=2>; rel=\"next\"\r\nX-Total-Count: 7\r\nContent-Length: 2\r\nConnection: close\r\n\r\n[]" },
        .{ .method = .POST, .path = "/api/v1/repos/o/r/pulls", .status = 201, .body = "{\"number\":1}" },
        .{ .path = "/api/v1/gone", .status = 404, .body = "{\"message\":\"nope\"}" },
    }, .{});
    defer h.deinit();
    try writeHosts(&h, "");
    const a = h.arena.allocator();
    const base = try h.base();
    const pulls = try std.mem.concat(a, u8, &.{ base, "/api/v1/repos/o/r/pulls" });

    try run(&h, 0, &.{ "api", "--include", "--host", base, "--user", "bot", "--method", "GET", try std.mem.concat(a, u8, &.{ pulls, "?state=open" }) });
    try expectOutput(&h, "[]", .{});
    try h.expectErr("HTTP/1.1 200 OK\r\n");
    try h.expectErr("Link: <http://x/?page=2>; rel=\"next\"\r\n");
    try h.expectErr("X-Total-Count: 7\r\n");
    try std.testing.expectEqualStrings("token b0t", h.mock.requests.items[0].authorization.?);
    try std.testing.expectEqualStrings("/api/v1/repos/o/r/pulls?state=open", h.mock.requests.items[0].target);

    h.ctx.stdin_data = "{\"title\":\"T\"}";
    try run(&h, 0, &.{ "api", "--host", base, "--method", "POST", "--input", "-", pulls });
    try std.testing.expectEqualStrings("{\"title\":\"T\"}", h.mock.lastBody(.POST, "/api/v1/repos/o/r/pulls").?);
    try std.testing.expectEqualStrings("token t0ken", h.mock.requests.items[1].authorization.?);
    try std.testing.expectEqualStrings("", h.stderr());

    try run(&h, 1, &.{ "api", "--include", "--host", base, try std.mem.concat(a, u8, &.{ base, "/api/v1/gone" }) });
    try expectOutput(&h, "{{\"message\":\"nope\"}}", .{});
    try h.expectErr("HTTP/1.1 404");
}

test "gt api exits 4 without a login and refuses a URL off its server" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const base = try h.base();
    try run(&h, 4, &.{ "api", "--host", "https://other.test", "https://other.test/api/v1/user" });
    try run(&h, 4, &.{ "api", "--host", base, "--user", "stranger", try std.mem.concat(h.arena.allocator(), u8, &.{ base, "/api/v1/user" }) });
    try run(&h, 1, &.{ "api", "--host", base, "https://other.test/api/v1/user" });
    try h.expectErr("expected a URL under");
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}
