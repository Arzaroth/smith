const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const api = "/api/v1";
const profile =
    \\{"id":1,"login":"me","full_name":"Me Too","description":"line\ntwo\n","pronouns":"they","website":"https://me","email":"","followers_count":2,"following_count":1,"created":"2026-01-02T03:04:05Z"}
;
const people = "[{\"login\":\"al\",\"full_name\":\"Al B\"},{\"login\":\"bo\"}]";

fn expectSent(h: *Harness, method: std.http.Method, path: []const u8, body: []const u8) !void {
    try std.testing.expectEqualStrings(body, h.mock.lastBody(method, path).?);
}

test "user view shows a profile, as JSON and by name too" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = api ++ "/user", .body = profile },
        .{ .path = api ++ "/users/a%2Fb", .body = "{\"login\":\"a/b\"}" },
        .{ .path = api ++ "/users/gone", .status = 404, .body = "{\"message\":\"no such user\"}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "user", "view" });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.arena.allocator(),
        \\me (Me Too) · they
        \\
        \\line
        \\two
        \\
        \\2 followers · 1 following
        \\Website:  https://me
        \\Joined:   2026-01-02T03:04:05Z
        \\{s}/me
        \\
    , .{try h.base()}), h.stdout());
    try h.expectRun(0, &.{ "user", "view", "a/b", "--json" });
    try h.expectOut("\"login\": \"a/b\"");
    try h.expectRun(1, &.{ "user", "view", "gone" });
    try h.expectErr("no such user");
    const before = h.mock.requests.items.len;
    try h.expectRun(0, &.{ "user", "view", "al", "--web" });
    try std.testing.expectEqual(before, h.mock.requests.items.len);
}

test "user lists people, with nobody said on standard error" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = api ++ "/users/search", .query = "q=a%20b", .body = "{\"ok\":true,\"data\":" ++ people ++ "}" },
        .{ .path = api ++ "/user/followers", .body = "[]" },
        .{ .path = api ++ "/users/al/following", .body = people },
        .{ .path = api ++ "/user/list_blocked", .body = "[{\"block_id\":7},{\"block_id\":8}]" },
        .{ .path = api ++ "/users/search", .query = "uid=7", .body = "{\"ok\":true,\"data\":[{\"login\":\"cy\"}]}" },
        .{ .path = api ++ "/users/search", .query = "uid=8", .body = "{\"ok\":true,\"data\":[]}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "user", "search", "a", "b" });
    try std.testing.expectEqualStrings("al\tAl B\nbo\t\n", h.stdout());
    try h.expectRun(0, &.{ "user", "following", "al", "-L", "1" });
    try std.testing.expectEqualStrings("al\tAl B\n", h.stdout());
    try h.expectRun(0, &.{ "user", "followers" });
    try std.testing.expectEqualStrings("No followers\n", h.stderr());
    try h.expectRun(0, &.{ "user", "followers", "--json" });
    try std.testing.expectEqualStrings("[]\n", h.stdout());
    try h.expectRun(0, &.{ "user", "blocked" });
    try std.testing.expectEqualStrings("cy\t\n", h.stdout());
    try h.expectErr("user 8 is blocked but no longer found");
}

test "user follow, unfollow, block and unblock" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .PUT, .path = api ++ "/user/following/bo", .status = 204 },
        .{ .method = .DELETE, .path = api ++ "/user/following/bo", .status = 204 },
        .{ .method = .PUT, .path = api ++ "/user/block/bo", .status = 204 },
        .{ .method = .PUT, .path = api ++ "/user/unblock/bo", .status = 204 },
    }, .{});
    defer h.deinit();
    for ([_][2][]const u8{ .{ "follow", "✓ Following bo\n" }, .{ "unfollow", "✓ No longer following bo\n" }, .{ "block", "✓ Blocked bo\n" }, .{ "unblock", "✓ Unblocked bo\n" } }) |c| {
        try h.expectRun(0, &.{ "user", c[0], "bo" });
        try std.testing.expectEqualStrings(c[1], h.stderr());
        try h.expectRun(1, &.{ "user", c[0] });
    }
    try std.testing.expectEqual(4, h.mock.requests.items.len);
}

test "user activity and starred" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = api ++ "/user", .body = profile },
        .{ .path = api ++ "/users/me/activities/feeds", .query = "only-performed-by=true", .body =
        \\[{"op_type":"comment_issue","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"content":"[\"5\",\"x\"]","created":"2026-09-29T10:00:00Z"},
        \\{"op_type":"push_tag","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"ref_name":"refs/tags/v1","created":"2026-09-29T09:00:00Z"},
        \\{"op_type":"create_repo","act_user":{"login":"me"},"repo":{"full_name":"a/b"},"created":"2026-09-29T08:00:00Z"}]
        },
        .{ .path = api ++ "/users/al/starred", .body = "[" ++ @import("fixtures.zig").repo ++ "]" },
        .{ .path = api ++ "/user/starred", .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "user", "activity" });
    try std.testing.expectEqualStrings("me\tcomment issue\ta/b#5\t2026-09-29T10:00:00Z\nme\tpush tag\ta/b v1\t2026-09-29T09:00:00Z\nme\tcreate repo\ta/b\t2026-09-29T08:00:00Z\n", h.stdout());
    try h.expectRun(0, &.{ "user", "starred", "al" });
    try h.expectOut("owner/repo\tA test repository\t");
    try h.expectRun(0, &.{ "user", "starred" });
    try h.expectErr("No starred repositories");
}

test "user edit sends what was given, an empty text included" {
    var h: Harness = undefined;
    const settings = api ++ "/user/settings";
    try h.init(&.{
        .{ .method = .PATCH, .path = settings, .body = "{}" },
        .{ .method = .POST, .path = api ++ "/user/emails", .status = 201, .body = "[]" },
        .{ .method = .DELETE, .path = api ++ "/user/emails", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "user", "edit", "--name", "Me", "--website", "", "--email-visibility", "hidden", "--activity-visibility", "public" });
    try expectSent(&h, .PATCH, settings, "{\"full_name\":\"Me\",\"website\":\"\",\"hide_email\":true,\"hide_activity\":false}");
    try h.expectRun(0, &.{ "user", "edit", "--add-email", "a@x,b@x", "--remove-email", "c@x" });
    try std.testing.expectEqual(1, h.mock.count(.PATCH, settings));
    try expectSent(&h, .POST, api ++ "/user/emails", "{\"emails\":[\"a@x\",\"b@x\"]}");
    try expectSent(&h, .DELETE, api ++ "/user/emails", "{\"emails\":[\"c@x\"]}");
    try h.expectRun(1, &.{ "user", "edit" });
    try h.expectErr("nothing to change");
    try h.expectRun(1, &.{ "user", "edit", "--email-visibility", "no" });
}
