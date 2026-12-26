const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

const api = "/api/v1";
const user = "{\"login\":\"me\",\"description\":\"old\",\"created\":\"2026-01-02T23:04:05+02:00\",\"followers_count\":1,\"following_count\":0,\"website\":\"https://me\",\"email\":\"me@x\",\"pronouns\":\"they\"}";
const me: Harness.Mock.Route = .{ .path = api ++ "/user", .body = user };

fn expectOut(h: *Harness, text: []const u8) !void {
    try std.testing.expectEqualStrings(text, h.stdout());
}

fn expectSent(h: *Harness, method: std.http.Method, path: []const u8, body: []const u8) !void {
    try std.testing.expectEqualStrings(body, h.mock.lastBody(method, path).?);
}

test "fj user view and search" {
    var h: Harness = undefined;
    const many = comptime many: {
        var out: []const u8 = "{\"ok\":true,\"data\":[{\"login\":\"u0\"}";
        for (1..21) |i| out = out ++ std.fmt.comptimePrint(",{{\"login\":\"u{d}\"}}", .{i});
        break :many out ++ "]}";
    };
    try h.init(&.{
        me,
        .{ .path = api ++ "/users/search", .query = "q=u", .body = many },
        .{ .path = api ++ "/users/search", .query = "q=none", .body = "{\"ok\":true,\"data\":[]}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "user", "view" });
    try expectOut(&h, "me  \u{2014} they\n1 follower \u{2014} 0 following\nhttps://me \u{2014} me@x\n\n> old\n\n\nJoined on Jan 2, 2026\n");
    try fj.run(&h, 0, &.{ "user", "search", "u", "-p", "2" });
    try expectOut(&h, "- u20\nShowing 21\u{2014}21 of 21 results (2/2)\nView more with the --page flag\n");
    try fj.run(&h, 0, &.{ "user", "search", "u", "-p", "0" });
    try expectOut(&h, "There is no page 0\nThere are only 2 pages\n");
    try fj.run(&h, 0, &.{ "user", "search", "none" });
    try expectOut(&h, "No users matched that query\n\n");
}

test "fj user follow, block and the lists of both sides" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .PUT, .path = api ++ "/user/following/bo", .status = 204 },
        .{ .method = .DELETE, .path = api ++ "/user/following/bo", .status = 204 },
        .{ .method = .PUT, .path = api ++ "/user/block/bo", .status = 204 },
        .{ .method = .PUT, .path = api ++ "/user/unblock/bo", .status = 204 },
        .{ .path = api ++ "/user/following", .body = "[{\"login\":\"bo\"}]" },
        .{ .path = api ++ "/users/bo/following", .body = "[]" },
        .{ .path = api ++ "/users/al/following", .body = "[{\"login\":\"bo\"}]" },
        .{ .path = api ++ "/user/followers", .body = "[]" },
        .{ .path = api ++ "/users/bo/followers", .body = "[{\"login\":\"me\"}]" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "follow", "bo" }, "Followed bo\n" },
        .{ &.{ "unfollow", "bo" }, "Unfollowed bo\n" },
        .{ &.{ "block", "bo" }, "Blocked bo\n" },
        .{ &.{ "unblock", "bo" }, "Unblocked bo\n" },
        .{ &.{"following"}, "You are following:\n- bo\n" },
        .{ &.{ "following", "bo" }, "bo isn't following anyone\n" },
        .{ &.{ "following", "al" }, "al is following:\n- bo\n" },
        .{ &.{"followers"}, "You have no followers :(\n" },
        .{ &.{ "followers", "bo" }, "bo is followed by:\n- me\n" },
    };
    for (cases) |c| {
        try fj.run(&h, 0, try std.mem.concat(h.arena.allocator(), []const u8, &.{ &.{"user"}, c[0] }));
        try expectOut(&h, c[1]);
    }
}

test "fj user repos, orgs and activity" {
    var h: Harness = undefined;
    try h.init(&.{
        me,
        .{ .path = api ++ "/user/repos", .query = "page=1&limit=50", .body =
        \\[{"full_name":"a/x","stars_count":1,"updated_at":"2026-01-01T00:00:00Z"},{"full_name":"a/b","stars_count":0,"updated_at":"2026-01-01T00:30:00+01:00"},{"full_name":"a/c","stars_count":5}]
        },
        .{ .path = api ++ "/user/repos", .query = "page=2&limit=50", .raw = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: 60\r\nContent-Length: 21\r\nConnection: close\r\n\r\n[{\"full_name\":\"a/d\"}]" },
        .{ .path = api ++ "/users/bo/starred", .body = "[]" },
        .{ .path = api ++ "/user/orgs", .body = "[]" },
        .{ .path = api ++ "/users/bo/orgs", .body = "[{\"name\":\"z\",\"full_name\":\"\"},{\"name\":\"b\",\"full_name\":\"Bee\"}]" },
        .{ .path = api ++ "/users/me/activities/feeds", .query = "only-performed-by=true", .body =
        \\[{"op_type":"publish_release","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"content":"R1","ref_name":"v1"},
        \\{"op_type":"comment_issue","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"content":"[\"5\",\"a | b\"]"},
        \\{"op_type":"close_issue","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"content":"6|title"},
        \\{"op_type":"commit_repo","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"content":"","ref_name":"refs/heads/m"},
        \\{"op_type":"unheard_of","act_user":{"login":"me"}},
        \\{"op_type":"create_repo","act_user":{"login":"me"},"repo":{"full_name":"a/b","parent":{"full_name":"o/b"}}}]
        },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    const order = [_][2][]const u8{ .{ "name", "- a/b\n- a/c\n- a/x\n" }, .{ "stars", "- a/c\n- a/x\n- a/b\n" }, .{ "modified", "- a/x\n- a/b\n- a/c\n" } };
    for (order) |o| {
        try fj.run(&h, 0, &.{ "user", "repos", "--sort", o[0] });
        try std.testing.expect(std.mem.startsWith(u8, h.stdout(), o[1]));
    }
    try fj.run(&h, 2, &.{ "user", "repos", "--page", "0" });
    try fj.run(&h, 0, &.{ "user", "repos", "--page", "2" });
    try h.expectOut("Showing 51\u{2014}51 of 60 results (2/2)");
    try std.testing.expectEqual(368934881474191033, @import("../shim/fj_parts.zig").pages(std.math.maxInt(u64), 50));
    try fj.run(&h, 2, &.{ "user", "repos", "--sort", "size" });
    try fj.run(&h, 0, &.{ "user", "repos", "bo", "--starred" });
    try expectOut(&h, "bo has not starred any repos\n");
    try fj.run(&h, 0, &.{ "user", "orgs" });
    try expectOut(&h, "msg-user-orgs-none-self\n");
    try fj.run(&h, 0, &.{ "user", "orgs", "bo" });
    try expectOut(&h, "- b - \"Bee\"\n- z\n2 organizations\n");
    try fj.run(&h, 0, &.{ "user", "activity" });
    try expectOut(&h, "me created release R1 on a/b\nme commented on issue a/b#5\nme closed issue a/b#6\nme forked repository o/b to a/b\n");
}

test "fj user edit changes the one setting it names" {
    var h: Harness = undefined;
    const settings = api ++ "/user/settings";
    const emails = api ++ "/user/emails";
    try h.init(&.{
        me,
        .{ .method = .PATCH, .path = settings, .body = "{}" },
        .{ .method = .POST, .path = emails, .status = 201, .body = "[]" },
        .{ .method = .DELETE, .path = emails, .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    const cases = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "bio", "hi" }, "{\"description\":\"hi\"}" },
        .{ &.{ "name", "Me" }, "{\"full_name\":\"Me\"}" },
        .{ &.{ "pronouns", "-u" }, "{\"pronouns\":\"\"}" },
        .{ &.{ "location", "--unset" }, "{\"location\":\"\"}" },
        .{ &.{ "website", "https://x" }, "{\"website\":\"https://x\"}" },
        .{ &.{ "activity", "-v", "hidden" }, "{\"hide_activity\":true}" },
        .{ &.{ "email", "-v", "public" }, "{\"hide_email\":false}" },
    };
    for (cases) |c| {
        try fj.run(&h, 0, try std.mem.concat(h.arena.allocator(), []const u8, &.{ &.{ "user", "edit" }, c[0] }));
        try expectSent(&h, .PATCH, settings, c[1]);
    }
    try fj.run(&h, 0, &.{ "user", "edit", "name" });
    try expectOut(&h, "Use --unset to remove your name from your profile\n");
    try fj.run(&h, 2, &.{ "user", "edit", "name", "x", "-u" });
    try std.testing.expectEqual(cases.len, h.mock.count(.PATCH, settings));

    try h.env.put("SMITH_EDITOR", try h.script("editor", "#!/bin/sh\nprintf ' and new' >> \"$1\"\n"));
    try fj.run(&h, 0, &.{ "user", "edit", "bio" });
    try expectSent(&h, .PATCH, settings, "{\"description\":\"old and new\"}");
    try fj.run(&h, 0, &.{ "user", "edit", "email", "-a", "a@x", "-a", "b@x", "-r", "c@x" });
    try expectSent(&h, .POST, emails, "{\"emails\":[\"a@x\",\"b@x\"]}");
    try expectSent(&h, .DELETE, emails, "{\"emails\":[\"c@x\"]}");
}

const ssh_key = "{\"id\":12,\"title\":\"box\",\"key_type\":\"user\",\"fingerprint\":\"SHA256:a\",\"key\":\"ssh-ed25519 AAAA\",\"created_at\":\"2026-11-02T13:04:05Z\"}";
const shown_key = "Title:       box\nCreated At:  11/2/26, 1:04:05\u{202f}PM\nType:        user\nFingerprint: SHA256:a\n\nssh-ed25519 AAAA\n";

test "fj user key lists, shows and uploads" {
    var h: Harness = undefined;
    const keys = api ++ "/user/keys";
    try h.init(&.{
        .{ .path = keys, .body = "[" ++ ssh_key ++ ",{\"id\":3,\"title\":\"b\"}]" },
        .{ .path = keys ++ "/12", .body = ssh_key },
        .{ .method = .DELETE, .path = keys ++ "/12", .status = 204 },
        .{ .method = .POST, .path = keys, .status = 201, .body = ssh_key },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "user", "key", "list" });
    try expectOut(&h, "total keys: 2\n12 box SHA256:a\n 3 b ?\n");
    try fj.run(&h, 0, &.{ "user", "key", "view", "12" });
    try expectOut(&h, shown_key);
    try fj.run(&h, 0, &.{ "user", "key", "delete", "12" });
    try expectOut(&h, "successfully deleted key with ID 12\n");
    try fj.run(&h, 2, &.{ "user", "key", "delete", "box" });

    const io = std.testing.io;
    try h.tmp.dir.writeFile(io, .{ .sub_path = "id", .data = "-----BEGIN OPENSSH PRIVATE KEY-----\nx\n" });
    try fj.run(&h, 1, &.{ "user", "key", "upload", "id", "-t", "x" });
    try h.tmp.dir.writeFile(io, .{ .sub_path = "id.pub", .data = "-----BEGIN OPENSSH PRIVATE KEY-----\nx\n" });
    try fj.run(&h, 1, &.{ "user", "key", "upload", "id.pub", "-t", "x" });
    try fj.run(&h, 1, &.{ "user", "key", "upload" });
    try h.tmp.dir.createDirPath(io, ".ssh");
    const key_path = try std.fs.path.join(h.ctx.alloc, &.{ ".ssh", "id_x.pub" });
    try h.tmp.dir.writeFile(io, .{ .sub_path = key_path, .data = "ssh-ed25519 AAAA me@box\n" });
    h.ctx.stdin_data = "y\nn\n";
    try fj.run(&h, 1, &.{ "user", "key", "upload" });
    try std.testing.expectEqual(0, h.mock.count(.POST, keys));
    h.ctx.stdin_data = "y\ny\n";
    try fj.run(&h, 0, &.{ "user", "key", "upload", "-r" });
    try expectSent(&h, .POST, keys, "{\"key\":\"ssh-ed25519 AAAA me@box\\n\",\"read_only\":true,\"title\":\"me@box\"}");
    try expectOut(&h, try std.fmt.allocPrint(h.arena.allocator(), "Guessed key file: {s}\nDoes this look good? [Y/N]Guessed title: me@box\nDoes this look good? [Y/N]msg-user-key-upload-success\n\n{s}", .{ try h.path(key_path), shown_key }));
}

const gpg_key = "{\"id\":4,\"key_id\":\"ABCD1234567890AB\",\"public_key\":\"PUB\",\"can_sign\":true,\"emails\":[{\"email\":\"a@x\",\"verified\":true}],\"subkeys\":[{\"id\":5,\"key_id\":\"EF\"}]}";
const gpg_facts = "Can Sign:            true\nCan Encrypt Comms:   false\nCan Encrypt Storage: false\nCan Certify:         false\nVerified:            false\na@x verified\n";

test "fj user gpg exports, signs and verifies with gpg" {
    var h: Harness = undefined;
    const keys = api ++ "/user/gpg_keys";
    try h.init(&.{
        .{ .path = keys, .body = "[" ++ gpg_key ++ "]" },
        .{ .path = keys ++ "/4", .body = gpg_key },
        .{ .method = .POST, .path = keys, .status = 201, .body = gpg_key },
        .{ .method = .DELETE, .path = keys ++ "/4", .status = 204 },
        .{ .path = api ++ "/user/gpg_key_token", .content_type = "text/plain", .body = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" },
        .{ .method = .POST, .path = api ++ "/user/gpg_key_verify", .body = gpg_key },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.env.put("SMITH_GPG", try h.script("gpg",
        \\#!/bin/sh
        \\case "$*" in
        \\"--export --armor me") printf KEY ;;
        \\"--export --armor none") ;;
        \\"--armor --local-user "*" --detach-sig") printf 'signed %s ' "$3"; cat ;;
        \\*) exit 2 ;;
        \\esac
        \\
    ));
    try fj.run(&h, 0, &.{ "user", "gpg", "list" });
    try expectOut(&h, "total keys: 1\n4 ABCD1234567890AB\n");
    try fj.run(&h, 0, &.{ "user", "gpg", "view", "4" });
    try std.testing.expect(std.mem.startsWith(u8, h.stdout(), "Key ID:              ABCD1234567890AB\n" ++ gpg_facts ++ "\nPUB\n\nSubkey 4:\n    Key ID:              EF\n"));
    try fj.run(&h, 0, &.{ "user", "gpg", "upload", "me" });
    try expectSent(&h, .POST, keys, "{\"armored_public_key\":\"KEY\",\"armored_signature\":\"signed me aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}");
    try h.expectOut("Exporting key...\nFetching verification token...\nSigning verification token with key 'me'...\nKey successfully added!\n\nKey ID:");
    try fj.run(&h, 0, &.{ "user", "gpg", "upload", "me", "-n" });
    try expectSent(&h, .POST, keys, "{\"armored_public_key\":\"KEY\"}");
    try fj.run(&h, 1, &.{ "user", "gpg", "upload", "none" });
    try fj.run(&h, 1, &.{ "user", "gpg", "upload", "other" });
    try fj.run(&h, 0, &.{ "user", "gpg", "verify", "4" });
    try expectSent(&h, .POST, api ++ "/user/gpg_key_verify", "{\"key_id\":\"ABCD1234567890AB\",\"armored_signature\":\"signed ABCD1234567890AB aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}");
    try fj.run(&h, 1, &.{ "user", "gpg", "delete", "4" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, keys ++ "/4"));
    try fj.run(&h, 0, &.{ "user", "gpg", "delete", "4", "-f" });
    try expectOut(&h, "Key with ID 4 deleted successfully.\n");
}

test "fj user gpg verify rejects an arbitrary challenge before signing" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = api ++ "/user/gpg_keys/4", .body = gpg_key },
        .{ .path = api ++ "/user/gpg_key_token", .content_type = "text/plain", .body = "sign this document" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.env.put("SMITH_GPG", "no-such-command");
    try fj.run(&h, 1, &.{ "user", "gpg", "verify", "4" });
    try h.expectErr("invalid Forgejo verification challenge");
    try std.testing.expectEqual(0, h.mock.count(.POST, api ++ "/user/gpg_key_verify"));
}
