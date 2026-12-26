const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const config = @import("../config.zig");
const git = @import("../git.zig");

test "gt auth switch changes the active account and logout needs consent" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    var cfg = try config.load(&h.ctx);
    var other = cfg.hosts[0];
    other.user = "bob";
    other.active = false;
    try cfg.put(h.ctx.alloc, other);
    try config.save(&h.ctx, cfg);
    try gt.run(&h, 2, &.{ "auth", "switch", "bob", "--user", "me" });
    try gt.run(&h, 0, &.{ "auth", "switch" });
    try std.testing.expectEqualStrings("bob", (try config.load(&h.ctx)).defaultHost(&h.ctx).?.user.?);
    try gt.run(&h, 2, &.{ "auth", "refresh" });
    try gt.run(&h, 2, &.{ "auth", "logout" });
    try gt.run(&h, 0, &.{ "auth", "logout", "bob", "--yes" });
    try std.testing.expectEqualStrings("me", (try config.load(&h.ctx)).defaultHost(&h.ctx).?.user.?);
}

test "gt auth refuses unsupported credentials before login and keeps git setup local" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.run(&h, 2, &.{ "auth", "login", "--oauth", "--with-token" });
    try gt.run(&h, 2, &.{ "auth", "login", "--insecure", "--with-token" });
    try gt.run(&h, 2, &.{ "auth", "login", "--ssh-key", "anything" });
    try gt.run(&h, 2, &.{ "auth", "setup-git", "--local" });
    try gt.run(&h, 2, &.{ "auth", "setup-git", "--all", "--user", "me" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try h.clone("proj", "o", "r");
    const key = try std.mem.concat(h.ctx.alloc, u8, &.{ "credential.", try h.base(), ".helper" });
    try h.git(&.{ "-C", "proj", "config", key, "old" });
    for (0..2) |_| try gt.run(&h, 0, &.{ "auth", "setup-git", "--local", "--keep-helpers" });
    const helpers = (try git.capture(&h.ctx, &.{ "config", "--local", "--get-all", key })).?;
    try std.testing.expect(std.mem.startsWith(u8, helpers, "old\n"));
    try std.testing.expectEqual(1, std.mem.count(u8, helpers, "auth git-credential"));
}
