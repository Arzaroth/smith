const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const Mock = Harness.Mock;
const caps = @import("../caps.zig");
const config = @import("../config.zig");
const fx = @import("fixtures.zig");

const tea_id = caps.builtin_clients[0].id;
const oidc =
    \\{"authorization_endpoint":"x","token_endpoint":"x","grant_types_supported":["authorization_code","refresh_token"],"code_challenge_methods_supported":["plain","S256"]}
;
const known_client = "{\"error\":\"unauthorized_client\",\"error_description\":\"client is not authorized\"}";
const unknown_client = "{\"error\":\"invalid_client\",\"error_description\":\"cannot load client\"}";

fn host(h: *Harness) ![]const u8 {
    return std.fmt.allocPrint(h.arena.allocator(), "127.0.0.1:{d}", .{h.mock.port});
}

fn readConfig(h: *Harness) !config.Config {
    const bytes = try h.tmp.dir.readFileAllocOptions(std.testing.io, "config/hosts.zon", h.arena.allocator(), .limited(64 * 1024), .of(u8), 0);
    var diag: std.zon.parse.Diagnostics = undefined;
    return std.zon.parse.fromSlice(config.Config, .{
        .gpa = h.arena.allocator(),
        .arena = h.arena.allocator(),
        .source = bytes,
        .diagnostics = &diag,
    });
}

fn interactive(h: *Harness, input: []const u8) void {
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    h.ctx.stdin_data = input;
}

test "discovery reads the version, page size, OAuth support and the first known built-in client" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/api/v1/settings/api", .body = "{\"max_response_items\":20}" },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = unknown_client, .times = 1 },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = known_client },
    }, .{});
    defer h.deinit();
    const found = try caps.discover(&h.ctx, .{ .name = try host(&h), .scheme = "http", .token = "secret" });
    try std.testing.expect(found.forgejo);
    try std.testing.expectEqualStrings("16.0.5+gitea-1.22.0", found.version.?);
    try std.testing.expectEqual(@as(?u32, 20), found.page_size);
    try std.testing.expect(found.oauth);
    try std.testing.expectEqualStrings("git-credential-oauth", found.builtin_client.?.name);
    for (h.mock.requests.items) |r| try std.testing.expect(r.authorization == null);
}

test "discovery on a Gitea without OAuth" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/version", .body = "{\"version\":\"1.22.0\"}" }}, .{});
    defer h.deinit();
    const found = try caps.discover(&h.ctx, .{ .name = try host(&h), .scheme = "http" });
    try std.testing.expect(!found.forgejo);
    try std.testing.expect(!found.oauth);
    try std.testing.expect(found.page_size == null);
}

test "password login asks for the 2FA code when needed and stores the token it creates" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .method = .POST, .path = "/api/v1/users/me/tokens", .status = 401, .body = "{\"message\":\"Only signed in user is allowed to call APIs.\"}", .times = 1 },
        .{ .method = .POST, .path = "/api/v1/users/me/tokens", .status = 201, .body = "{\"id\":1,\"name\":\"smith\",\"sha1\":\"minted\"}" },
        .{ .path = "/api/v1/user", .body = fx.user },
    }, .{ .config = false });
    defer h.deinit();
    interactive(&h, "me\nhunter2\n123456\n");

    try h.expectRun(0, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" });
    try h.expectErr("Two-factor code:");
    try h.expectErr("created an access token for smith");

    const posts = blk: {
        var list: std.ArrayList(Mock.Request) = .empty;
        for (h.mock.requests.items) |r| if (r.method == .POST) try list.append(h.arena.allocator(), r);
        break :blk list.items;
    };
    try std.testing.expectEqual(@as(usize, 2), posts.len);
    try std.testing.expectEqualStrings("Basic bWU6aHVudGVyMg==", posts[0].authorization.?);
    try std.testing.expect(posts[0].header("X-Forgejo-OTP") == null);
    try std.testing.expectEqualStrings("123456", posts[1].header("X-Forgejo-OTP").?);
    try std.testing.expect(std.mem.indexOf(u8, posts[1].body, "\"scopes\":[\"write:repository\",\"write:issue\",\"read:user\",\"read:organization\"]") != null);

    const cfg = try readConfig(&h);
    try std.testing.expectEqualStrings("minted", cfg.hosts[0].token.?);
    try std.testing.expectEqualStrings("me", cfg.hosts[0].user.?);
    for (h.mock.requests.items) |r| if (std.mem.eql(u8, r.target, "/api/v1/user")) try std.testing.expectEqualStrings("token minted", r.authorization.?);
}

test "password login with an email finds the username before creating the token" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/api/v1/user", .status = 401, .body = "{\"message\":\"Only signed in user is allowed to call APIs.\"}", .times = 1 },
        .{ .path = "/api/v1/user", .body = fx.user },
        .{ .method = .POST, .path = "/api/v1/users/me/tokens", .status = 201, .body = "{\"id\":1,\"name\":\"smith\",\"sha1\":\"minted\"}" },
    }, .{ .config = false });
    defer h.deinit();
    interactive(&h, "me@example.com\nhunter2\n123456\n");

    try h.expectRun(0, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" });
    try h.expectErr("Two-factor code:");

    var basic: std.ArrayList(Mock.Request) = .empty;
    for (h.mock.requests.items) |r| if (r.authorization) |a| if (std.mem.startsWith(u8, a, "Basic ")) try basic.append(h.arena.allocator(), r);
    try std.testing.expectEqual(@as(usize, 3), basic.items.len);
    for (basic.items[0..2]) |r| try std.testing.expectEqualStrings("/api/v1/user", r.target);
    try std.testing.expect(basic.items[0].header("X-Forgejo-OTP") == null);
    try std.testing.expectEqualStrings("123456", basic.items[1].header("X-Forgejo-OTP").?);
    try std.testing.expectEqual(std.http.Method.POST, basic.items[2].method);
    try std.testing.expectEqualStrings("/api/v1/users/me/tokens", basic.items[2].target);
    try std.testing.expectEqualStrings("Basic bWVAZXhhbXBsZS5jb206aHVudGVyMg==", basic.items[2].authorization.?);
    try std.testing.expectEqualStrings("123456", basic.items[2].header("X-Forgejo-OTP").?);

    const cfg = try readConfig(&h);
    try std.testing.expectEqualStrings("minted", cfg.hosts[0].token.?);
    try std.testing.expectEqualStrings("me", cfg.hosts[0].user.?);
}

test "password login with an email: a wrong password, a refused code, a server that names no user" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/api/v1/user", .status = 401, .body = "{\"message\":\"user's password is invalid [uid: 1, name: me]\"}", .times = 1 },
        .{ .path = "/api/v1/user", .status = 401, .body = "{\"message\":\"Only signed in user is allowed to call APIs.\"}", .times = 2 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me@example.com\"}", .times = 1 },
        .{ .path = "/api/v1/user", .body = "{}" },
    }, .{ .config = false });
    defer h.deinit();
    const argv = &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" };

    interactive(&h, "me@example.com\nwrong\n");
    try h.expectRun(1, argv);
    try h.expectErr("wrong username or password");
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "Two-factor") == null);

    interactive(&h, "me@example.com\nhunter2\n000000\n");
    try h.expectRun(1, argv);
    try h.expectErr("refused the two-factor code");

    interactive(&h, "me@example.com\nhunter2\n");
    try h.expectRun(1, argv);
    try h.expectErr("gave \"me@example.com\" as the username for me@example.com");

    interactive(&h, "me@example.com\nhunter2\n");
    try h.expectRun(1, argv);
    try h.expectErr("did not say which user me@example.com is");
    try std.testing.expectEqual(@as(usize, 0), h.mock.count(.POST, "/api/v1/users/me/tokens"));
}

test "password login reports a wrong password without asking for a code" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .method = .POST, .path = "/api/v1/users/me/tokens", .status = 401, .body = "{\"message\":\"user's password is invalid [uid: 1, name: me]\"}" },
    }, .{ .config = false });
    defer h.deinit();
    interactive(&h, "me\nwrong\n");
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" });
    try h.expectErr("wrong username or password");
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "Two-factor") == null);
}

/// A "browser" that follows the authorize redirect back to smith's loopback
/// port, as a user clicking through the consent page would.
fn curlBrowser(h: *Harness) !bool {
    const probe = std.process.run(h.arena.allocator(), std.testing.io, .{ .argv = &.{ "curl", "--version" }, .environ_map = &h.env }) catch return false;
    if (probe.term != .exited or probe.term.exited != 0) return false;
    _ = try h.script("browser", "#!/bin/sh\nexec curl -sfL -o /dev/null \"$1\"\n");
    try h.env.put("SMITH_BROWSER", try h.path("browser"));
    return true;
}

test "web login goes through the browser with PKCE and keeps the refresh token" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .query = null, .status = 400, .body = known_client, .times = 1 },
        .{ .path = "/login/oauth/authorize", .authorize_code = "the-code" },
        .{ .method = .POST, .path = "/login/oauth/access_token", .body = "{\"access_token\":\"at-1\",\"token_type\":\"bearer\",\"expires_in\":3600,\"refresh_token\":\"rt-1\"}" },
        .{ .path = "/api/v1/user", .body = fx.user },
    }, .{ .config = false });
    defer h.deinit();
    if (!try curlBrowser(&h)) return error.SkipZigTest;
    interactive(&h, "");

    try h.expectRun(0, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http" });
    try h.expectErr("signed in through the browser");

    var authorize: ?Mock.Request = null;
    for (h.mock.requests.items) |r| if (std.mem.startsWith(u8, r.target, "/login/oauth/authorize")) {
        authorize = r;
    };
    const target = authorize.?.target;
    for ([_][]const u8{ "client_id=" ++ tea_id, "code_challenge_method=S256", "response_type=code", "redirect_uri=http%3A%2F%2F127.0.0.1%3A" }) |want| {
        if (std.mem.indexOf(u8, target, want) == null) {
            std.debug.print("{s} lacks {s}\n", .{ target, want });
            return error.TestExpectedEqual;
        }
    }
    const exchange = h.mock.lastBody(.POST, "/login/oauth/access_token").?;
    try std.testing.expect(std.mem.indexOf(u8, exchange, "grant_type=authorization_code") != null);
    try std.testing.expect(std.mem.indexOf(u8, exchange, "code=the-code") != null);
    try std.testing.expect(std.mem.indexOf(u8, exchange, "code_verifier=") != null);

    const cfg = try readConfig(&h);
    const saved = cfg.hosts[0];
    try std.testing.expectEqualStrings("at-1", saved.token.?);
    try std.testing.expectEqualStrings("rt-1", saved.refresh_token.?);
    try std.testing.expectEqualStrings(tea_id, saved.oauth_client_id.?);
    try std.testing.expectEqual(@as(?i64, Harness.now + 3600), saved.expires_at);
}

test "web login without a built-in client explains how to register one" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = unknown_client },
    }, .{ .config = false });
    defer h.deinit();
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--web" });
    try h.expectErr("has no built-in OAuth client");
    try h.expectErr("redirect URI http://127.0.0.1/");
    try h.expectErr("Pass it as --client-id.");
}

fn oauthConfig(h: *Harness, expires_at: i64) !void {
    const zon = try std.fmt.allocPrint(h.arena.allocator(),
        \\.{{ .hosts = .{{ .{{ .name = "127.0.0.1:{d}", .scheme = "http", .token = "old", .refresh_token = "rt-old", .expires_at = {d}, .oauth_client_id = "cid" }} }} }}
        \\
    , .{ h.mock.port, expires_at });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/hosts.zon", .data = zon });
}

test "an expiring browser login is renewed before the call and saved" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/login/oauth/access_token", .body = "{\"access_token\":\"new\",\"expires_in\":3600,\"refresh_token\":\"rt-new\"}" },
        .{ .path = "/api/v1/repos/owner/repo/issues", .body = "[]" },
    }, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now + 30);

    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    const form = h.mock.lastBody(.POST, "/login/oauth/access_token").?;
    try std.testing.expectEqualStrings("grant_type=refresh_token&client_id=cid&refresh_token=rt-old", form);
    try std.testing.expectEqualStrings("token new", h.mock.requests.items[1].authorization.?);
    const saved = (try readConfig(&h)).hosts[0];
    try std.testing.expectEqualStrings("new", saved.token.?);
    try std.testing.expectEqualStrings("rt-new", saved.refresh_token.?);
}

test "a token with time left is used as is; a rejected refresh asks to log in again" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = "{\"error\":\"invalid_grant\"}" },
        .{ .path = "/api/v1/repos/owner/repo/issues", .body = "[]" },
    }, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now + 600);
    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    try std.testing.expectEqual(@as(usize, 0), h.mock.count(.POST, "/login/oauth/access_token"));

    try oauthConfig(&h, Harness.now - 5);
    try h.expectRun(1, &.{ "issue", "list", "-R", "owner/repo" });
    try h.expectErr("has expired; run `smith auth login --hostname");
}

test "SMITH_TOKEN bypasses the refresh" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/owner/repo/issues", .body = "[]" }}, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now - 5);
    try h.env.put("SMITH_TOKEN", "from-env");
    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("token from-env", h.mock.requests.items[0].authorization.?);
}

test "the browser login gives up when no sign-in comes back" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = known_client },
    }, .{ .config = false });
    defer h.deinit();
    try h.env.put("SMITH_LOGIN_TIMEOUT", "1");
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--web" });
    try h.expectErr("no sign-in came back from the browser in time");
}

/// A "browser" that only notes the authorize URL; `answer` then calls
/// smith's loopback port the way the forge's redirect would.
fn callbackBrowser(h: *Harness) !void {
    _ = try h.script("browser", "#!/bin/sh\nprintf '%s' \"$1\" > \"$(dirname \"$0\")/opening\"\nmv \"$(dirname \"$0\")/opening\" \"$(dirname \"$0\")/opened\"\n");
    try h.env.put("SMITH_BROWSER", try h.path("browser"));
}

/// Runs `argv` while answering the sign-in: a request with no query and an
/// unrelated one first, then `callback` with STATE replaced by smith's.
fn withCallback(h: *Harness, callback: []const u8, argv: []const []const u8) !u8 {
    try callbackBrowser(h);
    var visit = try std.testing.io.concurrent(answer, .{ try h.path("opened"), callback });
    const code = h.run(argv);
    try visit.await(std.testing.io);
    return code;
}

fn answer(opened: []const u8, callback: []const u8) !void {
    const io = std.testing.io;
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const url = for (0..2000) |_| {
        break std.Io.Dir.cwd().readFileAlloc(io, opened, a, .limited(64 * 1024)) catch |e| switch (e) {
            error.FileNotFound => {
                try io.sleep(.fromMilliseconds(10), .awake);
                continue;
            },
            else => return e,
        };
    } else return error.BrowserNeverOpened;
    const marker = "redirect_uri=http%3A%2F%2F127.0.0.1%3A";
    const port_at = (std.mem.indexOf(u8, url, marker) orelse return error.NoRedirect) + marker.len;
    const port_end = std.mem.indexOfNonePos(u8, url, port_at, "0123456789") orelse url.len;
    const port = try std.fmt.parseInt(u16, url[port_at..port_end], 10);
    const state_at = (std.mem.indexOf(u8, url, "state=") orelse return error.NoState) + "state=".len;
    const state = url[state_at .. std.mem.indexOfScalarPos(u8, url, state_at, '&') orelse url.len];
    const query = try std.mem.replaceOwned(u8, a, callback, "STATE", state);
    for ([_][]const u8{ "/", "/?unrelated=1", try std.fmt.allocPrint(a, "/?{s}", .{query}) }, 0..) |target, i| {
        const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);
        const stream = try address.connect(io, .{ .mode = .stream });
        defer stream.close(io);
        var out_buf: [1024]u8 = undefined;
        var out = stream.writer(io, &out_buf);
        try out.interface.print("GET {s} HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n", .{target});
        try out.interface.flush();
        var in_buf: [1024]u8 = undefined;
        var in = stream.reader(io, &in_buf);
        const status_line = try in.interface.takeDelimiterInclusive('\n');
        if (i < 2 and !std.mem.startsWith(u8, status_line, "HTTP/1.1 404 ")) return error.ExpectedNotFound;
        _ = in.interface.discardRemaining() catch {};
    }
}

fn initWeb(h: *Harness, comptime token_route: Mock.Route) !void {
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = known_client, .times = 1 },
        token_route,
        .{ .path = "/api/v1/user", .body = fx.user },
    }, .{ .config = false });
    try h.env.put("SMITH_LOGIN_TIMEOUT", "20");
}

fn webLogin(h: *Harness, callback: []const u8) !u8 {
    return withCallback(h, callback, &.{ "auth", "login", "--hostname", try host(h), "--scheme", "http", "--web" });
}

const good_token: Mock.Route = .{ .method = .POST, .path = "/login/oauth/access_token", .body = "{\"access_token\":\"at\"}" };

test "a cancelled browser sign-in gives the reason, decoded" {
    var h: Harness = undefined;
    try initWeb(&h, good_token);
    defer h.deinit();
    const code = try webLogin(&h, "error=access_denied&error_description=Not+today%2C+thanks%zz.&state=STATE");
    try std.testing.expectEqual(@as(u8, 1), code);
    try h.expectErr("refused the login: Not today, thanks%zz.");
    try std.testing.expectEqual(@as(usize, 1), h.mock.count(.POST, "/login/oauth/access_token"));
}

test "a cancelled browser sign-in without a description gives the error code" {
    var h: Harness = undefined;
    try initWeb(&h, good_token);
    defer h.deinit();
    const code = try webLogin(&h, "error=access_denied&state=STATE");
    try std.testing.expectEqual(@as(u8, 1), code);
    try h.expectErr("refused the login: access_denied");
}

test "a redirect with another state is refused" {
    var h: Harness = undefined;
    try initWeb(&h, good_token);
    defer h.deinit();
    const code = try webLogin(&h, "code=stolen&state=forged");
    try std.testing.expectEqual(@as(u8, 1), code);
    try h.expectErr("carried the wrong state");
    try std.testing.expectError(error.FileNotFound, readConfig(&h));
}

test "a sign-in code the token endpoint refuses asks to log in again" {
    var h: Harness = undefined;
    try initWeb(&h, .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = "{\"error\":\"invalid_grant\"}" });
    defer h.deinit();
    const code = try webLogin(&h, "code=c&state=STATE");
    try std.testing.expectEqual(@as(u8, 1), code);
    try h.expectErr("refused the sign-in code; run the login again");
}

test "a token endpoint answering with something other than tokens is reported" {
    var h: Harness = undefined;
    try initWeb(&h, .{ .method = .POST, .path = "/login/oauth/access_token", .body = "<html>maintenance</html>", .content_type = "text/html" });
    defer h.deinit();
    const code = try webLogin(&h, "code=c&state=STATE");
    try std.testing.expectEqual(@as(u8, 1), code);
    try h.expectErr("answered the token request with something unexpected");
}

test "web login asks for a client ID when the instance has no built-in one, and remembers it" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = oidc },
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = unknown_client, .times = 2 * caps.builtin_clients.len },
        good_token,
        .{ .path = "/api/v1/user", .body = fx.user },
    }, .{ .config = false });
    defer h.deinit();
    interactive(&h, "\n");
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--web" });
    try h.expectErr("Client ID:");
    try h.expectErr("no client ID given");

    interactive(&h, "my-client\n");
    try std.testing.expectEqual(@as(u8, 0), try withCallback(&h, "code=c&state=STATE", &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--web" }));
    try h.expectErr("has no built-in OAuth client");
    try h.expectErr("signed in through the browser");
    try std.testing.expectEqualStrings("my-client", (try readConfig(&h)).hosts[0].oauth_client_id.?);
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, "/login/oauth/access_token").?, "client_id=my-client") != null);
}

test "an instance without S256 PKCE gets no browser login" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .path = "/.well-known/openid-configuration", .body = "{\"grant_types_supported\":[\"authorization_code\"],\"code_challenge_methods_supported\":[\"plain\"]}" },
    }, .{ .config = false });
    defer h.deinit();
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--web" });
    try h.expectErr("does not offer OAuth sign-in with PKCE");
}

test "password login stops at an empty or refused two-factor code" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = fx.version },
        .{ .method = .POST, .path = "/api/v1/users/me/tokens", .status = 401, .body = "{\"message\":\"Only signed in user is allowed to call APIs.\\ntrace: x\"}" },
    }, .{ .config = false });
    defer h.deinit();
    interactive(&h, "me\nhunter2\n\n");
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" });
    try h.expectErr("refused the login: Only signed in user is allowed to call APIs.\n");
    try std.testing.expectEqual(@as(usize, 1), h.mock.count(.POST, "/api/v1/users/me/tokens"));

    interactive(&h, "me\nhunter2\n000000\n");
    try h.expectRun(1, &.{ "auth", "login", "--hostname", try host(&h), "--scheme", "http", "--password" });
    try h.expectErr("refused the two-factor code: Only signed in user is allowed to call APIs.\n");
    try std.testing.expectEqual(@as(usize, 3), h.mock.count(.POST, "/api/v1/users/me/tokens"));
    const retry = h.mock.requests.items[h.mock.requests.items.len - 1];
    try std.testing.expectEqualStrings("000000", retry.header("X-Forgejo-OTP").?);
    try std.testing.expectEqualStrings("000000", retry.header("X-Gitea-OTP").?);
}

test "a refresh the token endpoint fails for another reason is reported as such" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 500, .body = "{\"error\":\"server_error\",\"error_description\":\"database is down\"}" },
    }, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now - 5);
    try h.expectRun(1, &.{ "issue", "list", "-R", "owner/repo" });
    try h.expectErr("did not issue a token: database is down");
}

test "a stale browser login reuses the saved token and cannot undo a logout" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = "/login/oauth/access_token", .body = "{\"access_token\":\"new\",\"expires_in\":3600,\"refresh_token\":\"rt-new\"}" }}, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now - 1);
    const stale = (try readConfig(&h)).hosts[0];
    try h.expectRun(0, &.{ "auth", "token" });
    try std.testing.expectEqualStrings("new\n", h.stdout());
    const oauth = @import("../oauth.zig");
    const fresh = try oauth.refreshIfDue(&h.ctx, stale);
    try std.testing.expectEqualStrings("new", fresh.token.?);
    try std.testing.expectEqualStrings("rt-new", fresh.refresh_token.?);
    try h.expectRun(0, &.{ "auth", "logout" });
    try std.testing.expectError(error.Reported, oauth.refreshIfDue(&h.ctx, stale));
    try std.testing.expectEqual(@as(usize, 0), (try readConfig(&h)).hosts.len);
    try std.testing.expectEqual(@as(usize, 1), h.mock.count(.POST, "/login/oauth/access_token"));
}

test "a rejected refresh rechecks the same account and auth status displays the winning token" {
    var h: Harness = undefined;
    var routes = [_]Mock.Route{
        .{ .method = .POST, .path = "/login/oauth/access_token", .status = 400, .body = "{\"error\":\"invalid_grant\"}" },
        .{ .path = "/api/v1/user", .body = fx.user },
    };
    try h.init(&routes, .{});
    defer h.deinit();
    try oauthConfig(&h, Harness.now - 1);
    const updated = try std.fmt.allocPrint(h.arena.allocator(),
        \\.{{ .hosts = .{{
        \\  .{{ .name = "{s}", .scheme = "http", .user = "other", .token = "unrelated" }},
        \\  .{{ .name = "{s}", .scheme = "http", .active = false, .token = "winner", .refresh_token = "rotated", .expires_at = {d}, .oauth_client_id = "cid" }},
        \\}} }}
    , .{ try host(&h), try host(&h), Harness.now + 3600 });
    routes[0].write_before_reply = .{ .sub_path = try h.path("config/hosts.zon"), .data = updated };
    try h.expectRun(0, &.{ "auth", "status", "--show-token" });
    try h.expectOut("Token: winner");
    try std.testing.expectEqualStrings("token winner", h.mock.requests.items[1].authorization.?);
    const cfg = try readConfig(&h);
    try std.testing.expectEqualStrings("unrelated", cfg.hosts[0].token.?);
    try std.testing.expect(!cfg.hosts[1].active);
}

test "refresh preserves a concurrent switch and cannot overwrite a new login or a logout" {
    var h: Harness = undefined;
    var routes = [_]Mock.Route{.{
        .method = .POST,
        .path = "/login/oauth/access_token",
        .body = "{\"access_token\":\"renewed\",\"expires_in\":3600,\"refresh_token\":\"rotated\"}",
    }};
    try h.init(&routes, .{});
    defer h.deinit();
    const path = try h.path("config/hosts.zon");
    const a = h.arena.allocator();
    try oauthConfig(&h, 1);
    routes[0].write_before_reply = .{ .sub_path = path, .data = try std.fmt.allocPrint(a,
        \\.{{ .hosts = .{{
        \\  .{{ .name = "{s}", .scheme = "http", .user = "other", .token = "unrelated" }},
        \\  .{{ .name = "{s}", .scheme = "http", .active = false, .token = "old", .refresh_token = "rt-old", .expires_at = 1, .oauth_client_id = "cid" }},
        \\}} }}
    , .{ try host(&h), try host(&h) }) };
    try h.expectRun(0, &.{ "auth", "token" });
    try std.testing.expectEqualStrings("renewed\n", h.stdout());
    const cfg = try readConfig(&h);
    try std.testing.expectEqualStrings("unrelated", cfg.hosts[0].token.?);
    try std.testing.expect(!cfg.hosts[1].active);
    try std.testing.expectEqualStrings("rotated", cfg.hosts[1].refresh_token.?);

    try oauthConfig(&h, 1);
    routes[0].write_before_reply = .{ .sub_path = path, .data = try std.fmt.allocPrint(a,
        \\.{{ .hosts = .{{ .{{ .name = "{s}", .scheme = "http", .token = "replacement" }} }} }}
    , .{try host(&h)}) };
    try h.expectRun(0, &.{ "auth", "token" });
    try std.testing.expectEqualStrings("replacement\n", h.stdout());
    try std.testing.expectEqualStrings("replacement", (try readConfig(&h)).hosts[0].token.?);

    try oauthConfig(&h, 1);
    routes[0].write_before_reply = .{ .sub_path = path, .data = ".{}" };
    try h.expectRun(1, &.{ "auth", "token" });
    try h.expectErr("no longer logged in");
    try std.testing.expectEqual(@as(usize, 0), (try readConfig(&h)).hosts.len);
}
