const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const user: Harness.Mock.Route = .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" };
const blob = "AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f";

test "gt ssh-key create checks the key and takes its comment as title" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = "/api/v1/user/keys", .status = 201, .body = "{\"id\":7,\"title\":\"me@box\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "ssh-ed25519 " ++ blob ++ " me@box\n";
    try gt.run(&h, 0, &.{ "ssh-key", "create", "-", "--json", "id" });
    try std.testing.expectEqualStrings("{\"title\":\"me@box\",\"key\":\"ssh-ed25519 " ++ blob ++ " me@box\",\"read_only\":false}", h.mock.lastBody(.POST, "/api/v1/user/keys").?);
    try std.testing.expectEqualStrings("{\"id\":7}\n", h.stdout());
    for ([_][]const u8{ "garbage", "garbage\nssh-ed25519 " ++ blob ++ " me@box\n", "-----BEGIN OPENSSH PRIVATE KEY-----\nx\n-----END OPENSSH PRIVATE KEY-----\n" }) |text| {
        h.ctx.stdin_data = text;
        try gt.run(&h, 2, &.{ "ssh-key", "create", "-" });
    }
    try std.testing.expectEqual(1, h.mock.requests.items.len);
}

test "gt ssh-key delete leaves another account's key alone" {
    var h: Harness = undefined;
    try h.init(&.{
        user,
        .{ .path = "/api/v1/user/keys/7", .body = "{\"id\":7,\"title\":\"box\",\"user\":{\"login\":\"me\"}}" },
        .{ .path = "/api/v1/user/keys/8", .body = "{\"id\":8,\"title\":\"theirs\",\"user\":{\"login\":\"bob\"}}" },
        .{ .method = .DELETE, .path = "/api/v1/user/keys/7", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "ssh-key", "delete", "7" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try gt.run(&h, 1, &.{ "ssh-key", "delete", "8", "--yes" });
    try h.expectErr("belongs to bob");
    try gt.run(&h, 0, &.{ "ssh-key", "delete", "#7", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/user/keys/7"));
}

test "gt gpg-key token and verify prove a key by its ID" {
    const signature = "-----BEGIN PGP SIGNATURE-----\n\nabc\n-----END PGP SIGNATURE-----";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user/gpg_key_token", .body = "0123abcd" },
        .{ .path = "/api/v1/user/gpg_keys", .body = "[{\"id\":5,\"key_id\":\"AB12\"}]" },
        .{ .method = .POST, .path = "/api/v1/user/gpg_key_verify", .status = 201, .body = "{\"id\":5,\"key_id\":\"AB12\",\"verified\":true}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "gpg-key", "token" });
    try h.expectOut("0123abcd\n");
    for ([_][]const u8{ "5", "ab12" }) |id| {
        h.ctx.stdin_data = signature;
        try gt.run(&h, 0, &.{ "gpg-key", "verify", id, "-", "--json", "verified" });
        try std.testing.expectEqualStrings("{\"key_id\":\"AB12\",\"armored_signature\":\"-----BEGIN PGP SIGNATURE-----\\n\\nabc\\n-----END PGP SIGNATURE-----\\n\"}", h.mock.lastBody(.POST, "/api/v1/user/gpg_key_verify").?);
    }
    h.ctx.stdin_data = signature;
    try gt.run(&h, 1, &.{ "gpg-key", "verify", "9", "-" });
}

test "gt activity reads an organization's feed or a user's" {
    const event = "[{\"id\":1,\"op_type\":\"star_repo\",\"act_user\":{\"login\":\"me\"},\"repo\":{\"full_name\":\"o/r\"}}]";
    var h: Harness = undefined;
    try h.init(&.{
        user,
        .{ .path = "/api/v1/users/me/activities/feeds", .body = event },
        .{ .path = "/api/v1/orgs/acme", .body = "{\"name\":\"acme\"}" },
        .{ .path = "/api/v1/orgs/acme/activities/feeds", .body = event },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "activity", "--json", "actor,repository,type" });
    try std.testing.expectEqualStrings("[{\"actor\":\"me\",\"repository\":\"o/r\",\"type\":\"star_repo\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "activity", "acme", "--date", "2026-01-01" });
    try gt.run(&h, 2, &.{ "activity", "acme", "--only-performed-by" });
    try gt.run(&h, 2, &.{ "activity", "--date", "yesterday" });
}
