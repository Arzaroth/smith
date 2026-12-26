const std = @import("std");
const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const config = @import("../config.zig");
const fj = @import("shim_fj.zig");

fn login(h: *Harness) !?config.Host {
    const cfg = try config.load(&h.ctx);
    return if (cfg.hosts.len > 0) cfg.hosts[0] else null;
}

test "fj auth add-token makes a smith login that uses HTTPS, once the server knows the token" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .status = 401, .times = 1, .body = "{\"message\":\"no\"}" },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
        .{ .path = "/api/v1/version", .body = "{\"version\":\"15.0.0\"}" },
    }, .{ .config = false });
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 1, &.{ "auth", "add-token", "s3cret" });
    try testing.expectEqual(null, try login(&h));
    h.ctx.stdin_data = "s3cret\n";
    try fj.run(&h, 0, &.{ "auth", "add-key" });
    try testing.expect(std.mem.startsWith(u8, h.stdout(), "new key:"));
    try testing.expect(std.mem.indexOf(u8, h.stdout(), "s3cret") == null);
    try testing.expect(std.mem.indexOf(u8, h.stderr(), "s3cret") == null);
    const made = (try login(&h)).?;
    try testing.expectEqualStrings("me", made.user.?);
    try testing.expectEqual(.https, made.git_protocol);
    try fj.run(&h, 0, &.{ "auth", "add-token", "other" });
    try h.expectErr("already exists");
}

test "fj auth login says where to make a token when the server has no browser login" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/version", .body = "{\"version\":\"15.0.0\"}" }}, .{ .config = false });
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "auth", "login" });
    try testing.expectEqualStrings("", h.stdout());
    try h.expectErr("/user/settings/applications");
    try h.expectErr("fj auth add-token");
}

test "fj auth logout forgets a login, and leaves the choice between two to smith" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const name = (try login(&h)).?.name;
    try fj.run(&h, 0, &.{ "auth", "logout", "nowhere.test" });
    try testing.expectEqualStrings("already not signed in to nowhere.test\n", h.stdout());
    const one = try h.tmp.dir.readFileAlloc(testing.io, "config/hosts.zon", h.arena.allocator(), .limited(4096));
    try fj.run(&h, 0, &.{ "auth", "logout", name });
    try testing.expectEqual(null, try login(&h));
    const second = ".hosts = .{ .{ .name = \"";
    const at = std.mem.indexOf(u8, one, second).?;
    try h.tmp.dir.writeFile(testing.io, .{ .sub_path = "config/hosts.zon", .data = try std.fmt.allocPrint(h.arena.allocator(), "{s}.hosts = .{{ .{{ .name = \"{s}\", .user = \"bot\", .active = false }}, .{{ .name = \"{s}", .{ one[0..at], name, one[at + second.len ..] }) });
    try fj.run(&h, 1, &.{ "auth", "logout", name });
    try h.expectErr("--user <login>");
    try testing.expectEqual(2, (try config.load(&h.ctx)).hosts.len);
}

test "fj auth use-ssh sets the login's protocol" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "auth", "use-ssh" });
    try h.expectOut("now will use SSH for 127.0.0.1:");
    try testing.expectEqual(.ssh, (try login(&h)).?.git_protocol);
    try fj.run(&h, 0, &.{ "auth", "use-ssh", "true" });
    try h.expectOut("already using");
    try fj.run(&h, 0, &.{ "auth", "use-ssh", "false" });
    try h.expectOut("will no longer use");
    try fj.run(&h, 0, &.{ "auth", "use-ssh", "false" });
    try h.expectOut("already not using");
    try testing.expectEqual(.https, (try login(&h)).?.git_protocol);
    try fj.run(&h, 2, &.{ "auth", "use-ssh", "maybe" });
}

test "fj completion knows the commands, the flags that take a value and the name it is for" {
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    for ([_]struct { []const u8, []const u8 }{
        .{ "bash", "complete -o default -F _my_fj my-fj\n" },
        .{ "zsh", "#compdef my-fj\n" },
        .{ "fish", "complete -c my-fj -n '__my_fj_at \"repo create\"' -l push -s p\n" },
        .{ "elvish", "set edit:completion:arg-completer[my-fj]" },
        .{ "power-shell", "Register-ArgumentCompleter -Native -CommandName 'my-fj'" },
        .{ "nushell", "export extern \"my-fj repo create\" [\n    arg1: string\n    --description(-d): string\n" },
    }) |shell| {
        try fj.run(&h, 0, &.{ "completion", shell[0], "--bin-name", "my-fj" });
        try h.expectOut(shell[1]);
        try h.expectOut("star-status");
    }
    try fj.run(&h, 2, &.{ "completion", "powershell" });
    try fj.run(&h, 2, &.{ "completion", "bash", "--bin-name", "a; b" });
}
