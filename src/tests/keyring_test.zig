const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const config = @import("../config.zig");
const fx = @import("fixtures.zig");

/// A secret-tool stand-in keeping each secret in a file named after its
/// attributes; a `refuse` file makes `store` fail.
const fake_tool =
    \\#!/bin/sh
    \\dir="$(dirname "$0")/keyring"; mkdir -p "$dir"
    \\cmd=$1; shift
    \\if [ "$cmd" = store ]; then shift 2; fi
    \\key=$(printf '%s=' "$@" | tr -c 'A-Za-z0-9=\n' '_')
    \\case $cmd in
    \\  store) [ -f "$dir/refuse" ] && exit 1
    \\         cat > "$dir/$key" || exit 1
    \\         if [ -f "$dir/refuse-refresh" ] && [ "$8" = refresh ]; then exit 1; fi ;;
    \\  lookup) [ -f "$dir/block-lookup" ] && exit 1; cat "$dir/$key" 2>/dev/null || exit 1 ;;
    \\  clear) rm -f "$dir/$key" ;;
    \\esac
    \\
;

fn useFakeKeyring(h: *Harness) !void {
    _ = try h.script("secret-tool", fake_tool);
    try h.env.put("SMITH_KEYRING", try h.path("secret-tool"));
}

fn readConfig(h: *Harness) ![]const u8 {
    return h.tmp.dir.readFileAlloc(std.testing.io, "config/hosts.zon", h.arena.allocator(), .limited(64 * 1024));
}

fn login(h: *Harness, token: []const u8, extra: []const []const u8) !void {
    h.ctx.stdin_data = token;
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(h.arena.allocator(), &.{ "auth", "login", "--hostname", try std.fmt.allocPrint(h.arena.allocator(), "127.0.0.1:{d}", .{h.mock.port}), "--scheme", "http", "--with-token" });
    try argv.appendSlice(h.arena.allocator(), extra);
    try h.expectRun(0, argv.items);
}

const routes = [_]Harness.Mock.Route{
    .{ .path = "/api/forgejo/v1/version", .body = fx.version },
    .{ .path = "/api/v1/user", .body = fx.user },
    .{ .path = "/api/v1/repos/owner/repo/issues", .body = "[]" },
};

test "login puts the token in the keyring, not the file; commands read it back; logout clears it" {
    var h: Harness = undefined;
    try h.init(&routes, .{ .config = false });
    defer h.deinit();
    try useFakeKeyring(&h);
    try login(&h, "kept-secret", &.{});
    try h.expectErr("the token is in the system keyring");
    const file = try readConfig(&h);
    try std.testing.expect(std.mem.indexOf(u8, file, "kept-secret") == null);
    try std.testing.expect(std.mem.indexOf(u8, file, ".keyring = true") != null);

    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    var last: ?[]const u8 = null;
    for (h.mock.requests.items) |r| if (std.mem.startsWith(u8, r.target, "/api/v1/repos/owner/repo/issues")) {
        last = r.authorization;
    };
    try std.testing.expectEqualStrings("token kept-secret", last.?);
    try h.expectRun(0, &.{ "auth", "token" });
    try std.testing.expectEqualStrings("kept-secret\n", h.stdout());

    try h.expectRun(0, &.{ "auth", "logout" });
    var dir = try h.tmp.dir.openDir(std.testing.io, "keyring", .{ .iterate = true });
    defer dir.close(std.testing.io);
    var it = dir.iterate();
    try std.testing.expect(try it.next(std.testing.io) == null);
}

test "a keyring that refuses leaves the token in the file, with a warning" {
    var h: Harness = undefined;
    try h.init(&routes, .{ .config = false });
    defer h.deinit();
    try useFakeKeyring(&h);
    try h.tmp.dir.createDirPath(std.testing.io, "keyring");
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "keyring/refuse", .data = "" });
    try login(&h, "fallback", &.{});
    try h.expectErr("the system keyring did not take the token");
    try h.expectErr("the token is in hosts.zon");
    try std.testing.expect(std.mem.indexOf(u8, try readConfig(&h), ".token = \"fallback\"") != null);
}

test "--insecure-storage skips the keyring" {
    var h: Harness = undefined;
    try h.init(&routes, .{ .config = false });
    defer h.deinit();
    try useFakeKeyring(&h);
    try login(&h, "plain", &.{"--insecure-storage"});
    try std.testing.expect(std.mem.indexOf(u8, try readConfig(&h), ".token = \"plain\"") != null);
    try std.testing.expectError(error.FileNotFound, h.tmp.dir.access(std.testing.io, "keyring", .{}));
}

test "a renewed login reaches the keyring even when lookups fail after the exchange" {
    var h: Harness = undefined;
    var responses = [_]Harness.Mock.Route{
        .{ .method = .POST, .path = "/login/oauth/access_token", .body = "{\"access_token\":\"fresh\",\"expires_in\":3600,\"refresh_token\":\"rt-2\"}" },
        .{ .path = "/api/v1/repos/owner/repo/issues", .body = "[]" },
    };
    try h.init(&responses, .{});
    defer h.deinit();
    try useFakeKeyring(&h);
    responses[0].write_before_reply = .{ .sub_path = try h.path("keyring/block-lookup"), .data = "" };
    const host = try std.fmt.allocPrint(h.arena.allocator(), "127.0.0.1:{d}", .{h.mock.port});
    var cfg: config.Config = .{ .default_host = host, .hosts = &.{.{
        .name = host,
        .scheme = "http",
        .user = "me",
        .token = "stale",
        .refresh_token = "rt-1",
        .expires_at = Harness.now + 10,
        .oauth_client_id = "cid",
        .keyring = true,
    }} };
    try config.save(&h.ctx, cfg);
    try std.testing.expect(std.mem.indexOf(u8, try readConfig(&h), "stale") == null);

    const revision = (try config.load(&h.ctx)).hosts[0].keyring_revision.?;
    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    try std.testing.expectEqualStrings("grant_type=refresh_token&client_id=cid&refresh_token=rt-1", h.mock.lastBody(.POST, "/login/oauth/access_token").?);
    try std.testing.expect(std.mem.indexOf(u8, try readConfig(&h), "fresh") == null);
    cfg = try config.load(&h.ctx);
    try std.testing.expect(!std.mem.eql(u8, revision, cfg.hosts[0].keyring_revision.?));
    try h.tmp.dir.deleteFile(std.testing.io, "keyring/block-lookup");
    const back = try config.withSecrets(&h.ctx, cfg.hosts[0]);
    try std.testing.expectEqualStrings("fresh", back.token.?);
    try std.testing.expectEqualStrings("rt-2", back.refresh_token.?);
}

test "a token missing from the keyring is reported, not silently dropped" {
    var h: Harness = undefined;
    try h.init(&routes, .{ .config = false });
    defer h.deinit();
    try useFakeKeyring(&h);
    try login(&h, "gone-soon", &.{});
    try h.tmp.dir.deleteTree(std.testing.io, "keyring");
    try h.expectRun(0, &.{ "issue", "list", "-R", "owner/repo" });
    try h.expectErr("no token for 127.0.0.1");
    try h.expectErr("in the system keyring");
}

test "SMITH_KEYRING picks the backend; unset, the platform's own" {
    const keyring = @import("../keyring.zig");
    const builtin = @import("builtin");
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("SMITH_KEYRING", "file");
    try std.testing.expect(keyring.backend(&h.ctx) == .none);
    try h.env.put("SMITH_KEYRING", "kwallet");
    try std.testing.expect(keyring.backend(&h.ctx) == .none);
    try h.env.put("SMITH_KEYRING", "security");
    try std.testing.expect(keyring.backend(&h.ctx) == .security);
    try h.env.put("SMITH_KEYRING", "secret-tool");
    try std.testing.expectEqualStrings("secret-tool", keyring.backend(&h.ctx).secret_tool);
    _ = h.env.swapRemove("SMITH_KEYRING");
    const want: std.meta.Tag(keyring.Backend) = switch (builtin.os.tag) {
        .macos => .security,
        .linux, .freebsd, .openbsd, .netbsd => .secret_tool,
        else => .none,
    };
    try std.testing.expectEqual(want, std.meta.activeTag(keyring.backend(&h.ctx)));
}

test "refresh leaves a replacement from another config directory in the legacy shared keyring" {
    var h: Harness = undefined;
    var responses = [_]Harness.Mock.Route{.{
        .method = .POST,
        .path = "/login/oauth/access_token",
        .body = "{\"access_token\":\"renewed\",\"expires_in\":3600,\"refresh_token\":\"rt-2\"}",
    }};
    try h.init(&responses, .{});
    defer h.deinit();
    try useFakeKeyring(&h);
    const a = h.arena.allocator();
    const host = try std.fmt.allocPrint(a, "127.0.0.1:{d}", .{h.mock.port});
    const keyring = @import("../keyring.zig");
    try std.testing.expect(try keyring.store(&h.ctx, host, "me", .token, "stale"));
    try std.testing.expect(try keyring.store(&h.ctx, host, "me", .refresh, "rt-1"));
    try config.save(&h.ctx, .{ .hosts = &.{.{
        .name = host,
        .scheme = "http",
        .user = "me",
        .keyring_revision = "legacy",
        .expires_at = Harness.now + 10,
        .oauth_client_id = "cid",
        .keyring = true,
    }} });
    const key = try std.fmt.allocPrint(a, "keyring/service=smith=host=127_0_0_1_{d}=user=me=kind=token=", .{h.mock.port});
    responses[0].write_before_reply = .{ .sub_path = try h.path(key), .data = "replacement" };
    try h.expectRun(1, &.{ "auth", "token" });
    try h.expectErr("keyring login changed");
    const back = try config.withSecrets(&h.ctx, (try config.load(&h.ctx)).hosts[0]);
    try std.testing.expectEqualStrings("replacement", back.token.?);
}

fn countEntries(h: *Harness) !usize {
    var dir = try h.tmp.dir.openDir(std.testing.io, "keyring", .{ .iterate = true });
    defer dir.close(std.testing.io);
    var it = dir.iterate();
    var count: usize = 0;
    while (try it.next(std.testing.io)) |entry| {
        if (std.mem.startsWith(u8, entry.name, "service=")) count += 1;
    }
    return count;
}

test "keyring replacement publishes both credentials together and removes failed or superseded revisions" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try useFakeKeyring(&h);
    var account = (try config.load(&h.ctx)).hosts[0];
    account.keyring = true;
    account.require_keyring = true;
    account.oauth_client_id = "client";
    account.refresh_token = "initial";
    try config.save(&h.ctx, .{ .hosts = &.{account} });
    const first = (try config.load(&h.ctx)).hosts[0];
    const replacement = "replacement";
    account.token = replacement;
    account.refresh_token = "next";
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "keyring/refuse-refresh", .data = "" });
    try std.testing.expectError(error.Reported, config.save(&h.ctx, .{ .hosts = &.{account} }));
    const saved = try config.withSecrets(&h.ctx, (try config.load(&h.ctx)).hosts[0]);
    try std.testing.expect(std.mem.eql(u8, first.keyring_revision.?, saved.keyring_revision.?));
    try std.testing.expect(!std.mem.eql(u8, replacement, saved.token.?));
    try std.testing.expect(std.mem.eql(u8, "initial", saved.refresh_token.?));
    try std.testing.expectEqual(2, try countEntries(&h));

    try h.tmp.dir.deleteFile(std.testing.io, "keyring/refuse-refresh");
    try std.testing.expectError(error.Reported, config.save(&h.ctx, .{ .hosts = &.{ account, .{ .name = "invalid", .require_keyring = true } } }));
    try std.testing.expectEqual(2, try countEntries(&h));
    try config.save(&h.ctx, .{ .hosts = &.{account} });
    const updated = try config.withSecrets(&h.ctx, (try config.load(&h.ctx)).hosts[0]);
    try std.testing.expect(!std.mem.eql(u8, first.keyring_revision.?, updated.keyring_revision.?));
    try std.testing.expect(std.mem.eql(u8, replacement, updated.token.?));
    try std.testing.expect(std.mem.eql(u8, "next", updated.refresh_token.?));
    try std.testing.expectEqual(2, try countEntries(&h));
}

test "keyring readers retry the same account after a concurrent revision change" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try useFakeKeyring(&h);
    var account = (try config.load(&h.ctx)).hosts[0];
    account.keyring = true;
    account.require_keyring = true;
    account.oauth_client_id = "client";
    account.refresh_token = "initial";
    try config.save(&h.ctx, .{ .hosts = &.{account} });
    const first = (try config.load(&h.ctx)).hosts[0];
    account.token = "renewed";
    account.refresh_token = "updated";
    try config.save(&h.ctx, .{ .hosts = &.{account} });
    const latest = (try config.load(&h.ctx)).hosts[0];
    for ([_]bool{ false, true }) |retained_access| {
        if (retained_access) {
            const keyring = @import("../keyring.zig");
            try std.testing.expect(try keyring.store(&h.ctx, try config.keyringName(&h.ctx, first), first.user, .token, "previous"));
        }
        const read = try config.withSecrets(&h.ctx, first);
        try std.testing.expect(std.mem.eql(u8, latest.keyring_revision.?, read.keyring_revision.?));
        try std.testing.expect(std.mem.eql(u8, account.token.?, read.token.?));
        try std.testing.expect(std.mem.eql(u8, account.refresh_token.?, read.refresh_token.?));
    }
    try std.testing.expectEqual(0, h.stderr().len);
}
