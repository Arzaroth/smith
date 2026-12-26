const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const devs = "{\"id\":2,\"name\":\"devs\",\"permission\":\"none\",\"units_map\":{\"repo.wiki\":\"read\",\"repo.code\":\"write\"}}";
const owners = "{\"id\":1,\"name\":\"Owners\",\"permission\":\"owner\",\"includes_all_repositories\":true}";
const search: Harness.Mock.Route = .{ .path = "/api/v1/orgs/acme/teams/search", .body = "{\"ok\":true,\"data\":[" ++ owners ++ "," ++ devs ++ "]}" };

test "gt org create sends what was given and prints the organization's page" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = "/api/v1/orgs", .status = 201, .body = "{\"id\":3,\"username\":\"new\",\"visibility\":\"limited\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "org", "create", "new", "--visibility", "limited", "-d", "about" });
    try std.testing.expectEqualStrings("{\"username\":\"new\",\"description\":\"about\",\"visibility\":\"limited\",\"repo_admin_change_team_access\":false}", h.mock.lastBody(.POST, "/api/v1/orgs").?);
    try h.expectOut(try std.fmt.allocPrint(h.ctx.alloc, "{s}/new\n", .{try h.base()}));
    try gt.run(&h, 0, &.{ "org", "create", "new", "--json", "id,name" });
    try std.testing.expectEqualStrings("{\"id\":3,\"name\":\"new\"}\n", h.stdout());
}

test "gt org and team commands refuse bad input before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "org", "view", " " },
        &.{ "org", "edit", "acme" },
        &.{ "org", "edit", "acme", "--visibility", "secret" },
        &.{ "team", "view", "devs" },
        &.{ "team", "create", "acme" },
        &.{ "team", "create", "acme/a", "b" },
        &.{ "team", "create", "acme", "a", "--unit", "repo.nope=read" },
        &.{ "team", "create", "acme", "a", "--unit", "repo.ext_wiki=write" },
        &.{ "team", "create", "acme", "a", "--unit", "repo.code=read", "--permission", "admin" },
        &.{ "team", "edit", "acme/devs" },
        &.{ "team", "edit", "acme/devs", "--unit-replace" },
        &.{ "team", "edit", "acme/devs", "--name", " " },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt org delete keeps an organization that owns repositories and asks first" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/orgs/acme", .body = "{\"name\":\"acme\"}" },
        .{ .path = "/api/v1/orgs/acme/repos", .body = "[{\"id\":1}]", .times = 1 },
        .{ .path = "/api/v1/orgs/acme/repos", .status = 500, .times = 1 },
        .{ .path = "/api/v1/orgs/acme/repos", .body = "{}", .times = 1 },
        .{ .path = "/api/v1/orgs/acme/repos", .body = "[]" },
        .{ .method = .DELETE, .path = "/api/v1/orgs/acme", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for (0..3) |_| try gt.run(&h, 1, &.{ "org", "delete", "acme", "--yes" });
    try gt.run(&h, 2, &.{ "org", "delete", "acme" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/orgs/acme"));
    try gt.run(&h, 0, &.{ "org", "delete", "acme", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/orgs/acme"));
}

test "gt org member list tells public members from concealed ones" {
    const everyone = "[{\"id\":1,\"login\":\"me\"},{\"id\":2,\"login\":\"bob\"}]";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\",\"is_admin\":true}", .times = 2 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
        .{ .path = "/api/v1/orgs/acme/members", .body = everyone },
        // Admins see concealed members here too.
        .{ .path = "/api/v1/orgs/acme/public_members", .body = everyone, .times = 1 },
        .{ .path = "/api/v1/orgs/acme/public_members", .body = "[{\"id\":2,\"login\":\"bob\"}]" },
        .{ .path = "/api/v1/orgs/acme/public_members/bob", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const all = "[{\"username\":\"me\",\"visibility\":\"concealed\"},{\"username\":\"bob\",\"visibility\":\"public\"}]\n";
    try gt.run(&h, 0, &.{ "org", "member", "list", "acme", "--json", "username,visibility" });
    try std.testing.expectEqualStrings(all, h.stdout());
    try gt.run(&h, 0, &.{ "org", "member", "list", "acme", "--public", "--json", "username" });
    try std.testing.expectEqualStrings("[{\"username\":\"bob\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "org", "member", "list", "acme", "--json", "username,visibility" });
    try std.testing.expectEqualStrings(all, h.stdout());
}

test "gt org member remove does not take an outsider's redirect for an answer" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
        .{ .path = "/api/v1/orgs/acme", .body = "{\"name\":\"acme\"}" },
        .{ .path = "/api/v1/orgs/acme/members/bob", .status = 303, .location = "/api/v1/orgs/acme/public_members/bob" },
        .{ .path = "/api/v1/orgs/acme/public_members/bob", .status = 404 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "org", "member", "remove", "acme", "bob", "--yes" });
    try h.expectErr("only members of acme");
}

test "gt team create fills in every unit, or takes only those named" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = "/api/v1/orgs/acme/teams", .status = 201, .body = devs }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "team", "create", "acme/devs", "--unit", "repo.code=write,repo.wiki=read" });
    try std.testing.expectEqualStrings("{\"name\":\"devs\",\"permission\":\"read\",\"can_create_org_repo\":false,\"includes_all_repositories\":false,\"units_map\":{\"repo.code\":\"write\",\"repo.wiki\":\"read\"}}", h.mock.lastBody(.POST, "/api/v1/orgs/acme/teams").?);
    try h.expectOut(try std.fmt.allocPrint(h.ctx.alloc, "{s}/org/acme/teams/devs\n", .{try h.base()}));
    try gt.run(&h, 0, &.{ "team", "create", "acme", "--name", "devs", "--permission", "write", "--json", "access,organization,units" });
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, "/api/v1/orgs/acme/teams").?, "\"repo.actions\":\"write\",\"repo.ext_issues\":\"read\"") != null);
    try std.testing.expectEqualStrings("{\"access\":\"custom\",\"organization\":\"acme\",\"units\":{\"repo.code\":\"write\",\"repo.wiki\":\"read\"}}\n", h.stdout());
}

test "gt team edit merges units into the team's own" {
    var h: Harness = undefined;
    try h.init(&.{ search, .{ .path = "/api/v1/teams/2", .body = devs }, .{ .method = .PATCH, .path = "/api/v1/teams/2", .body = devs } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "team", "edit", "acme/DEVS", "--unit", "repo.wiki=none" });
    try std.testing.expectEqualStrings("{\"units_map\":{\"repo.wiki\":\"none\",\"repo.code\":\"write\"}}", h.mock.lastBody(.PATCH, "/api/v1/teams/2").?);
    try gt.run(&h, 0, &.{ "team", "edit", "acme/2", "--unit", "repo.wiki=none", "--unit-replace" });
    try std.testing.expectEqualStrings("{\"units_map\":{\"repo.wiki\":\"none\"}}", h.mock.lastBody(.PATCH, "/api/v1/teams/2").?);
    try gt.run(&h, 0, &.{ "team", "edit", "acme/devs", "--permission", "write" });
    try std.testing.expectEqual(3, h.mock.count(.PATCH, "/api/v1/teams/2"));
    try gt.run(&h, 2, &.{ "team", "edit", "acme/owners", "--permission", "read" });
    try gt.run(&h, 2, &.{ "team", "delete", "acme/owners", "--yes" });
    try gt.run(&h, 1, &.{ "team", "view", "acme/nope" });
}

test "gt team members and repositories go on past one that fails" {
    var h: Harness = undefined;
    try h.init(&.{
        search,
        .{ .method = .PUT, .path = "/api/v1/teams/2/members/bob", .status = 204 },
        .{ .method = .DELETE, .path = "/api/v1/teams/2/members/bob", .status = 204 },
        .{ .path = "/api/v1/teams/2/members/bob", .body = "{\"login\":\"bob\"}" },
        .{ .path = "/api/v1/users/eve", .body = "{\"login\":\"eve\"}" },
        .{ .method = .PUT, .path = "/api/v1/teams/2/repos/acme/tools", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "team", "member", "add", "acme/devs", "nobody", "bob" });
    try std.testing.expectEqual(1, h.mock.count(.PUT, "/api/v1/teams/2/members/bob"));
    try gt.run(&h, 1, &.{ "team", "member", "remove", "acme/devs", "nobody", "eve", "bob", "--yes" });
    try h.expectErr("eve is not a member of team acme/devs");
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/teams/2/members/bob"));
    try gt.run(&h, 1, &.{ "team", "repo", "add", "acme/devs", "nope", "ACME/tools" });
    try std.testing.expectEqual(1, h.mock.count(.PUT, "/api/v1/teams/2/repos/acme/tools"));
    try gt.run(&h, 2, &.{ "team", "repo", "add", "acme/devs", "o/r" });
    try gt.run(&h, 2, &.{ "team", "repo", "remove", "acme/owners", "tools", "--yes" });
}

test "gt team delete resolves literal names separately from numeric IDs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/orgs/acme/teams/search", .body = "{\"data\":[{\"id\":12,\"name\":\"dev\"},{\"id\":13,\"name\":\"1_2\"},{\"id\":14,\"name\":\"12\"}]}" },
        .{ .method = .DELETE, .path = "/api/v1/teams/13", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "team", "delete", "acme/12", "--yes" });
    try h.expectErr("ambiguous team");
    try gt.run(&h, 0, &.{ "team", "delete", "acme/1_2", "--yes" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/teams/12"));
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/teams/13"));
}

test "gt team delete never uses a partial search at the page cap" {
    const teams = "/api/v1/orgs/acme/teams/search";
    const page = "{\"data\":[" ++ devs ++ @import("fixtures.zig").repeat(",{\"id\":9,\"name\":\"other\"}", 49) ++ "]}";
    var h: Harness = undefined;
    try h.init(&.{.{ .path = teams, .body = page }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "team", "delete", "acme/2", "--yes" });
    try h.expectErr("stopped after 100 pages");
    try std.testing.expectEqual(100, h.mock.count(.GET, teams));
    try std.testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/teams/2"));
}
