const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

const api = "/api/v1";
const me: Harness.Mock.Route = .{ .path = api ++ "/user", .body = "{\"login\":\"me\"}" };

fn expectOut(h: *Harness, text: []const u8) !void {
    try std.testing.expectEqualStrings(text, h.stdout());
}

fn expectSent(h: *Harness, method: std.http.Method, path: []const u8, body: []const u8) !void {
    try std.testing.expectEqualStrings(body, h.mock.lastBody(method, path).?);
}

fn counted(comptime total: []const u8, comptime body: []const u8) []const u8 {
    return std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ total, body.len, body });
}

test "fj org list and view read counts from the headers" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = api ++ "/orgs", .query = "page=2", .raw = counted("41", "[{\"name\":\"acme\"}]") },
        .{ .path = api ++ "/user/orgs", .body = "[{\"name\":\"mine\"}]" },
        .{ .path = api ++ "/orgs/acme", .body =
        \\{"name":"acme","full_name":"Acme Inc","visibility":"limited","website":"https://a","email":"","location":"Paris","description":"one\n\n"}
        },
        .{ .path = api ++ "/orgs/acme/members", .status = 403 },
        .{ .path = api ++ "/orgs/acme/public_members", .raw = counted("1", "[]") },
        .{ .path = api ++ "/orgs/acme/teams", .raw = counted("3", "[]") },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "list", "-p", "2" });
    try expectOut(&h, "- acme\n");
    try std.testing.expectEqualStrings("Page 2 of 3\n", h.stderr());
    try fj.run(&h, 0, &.{ "org", "list", "-o" });
    try expectOut(&h, "- mine\n");
    try fj.run(&h, 2, &.{ "org", "list", "-o", "-p", "1" });
    try fj.run(&h, 2, &.{ "org", "list", "-p", "x" });
    try fj.run(&h, 0, &.{ "org", "view", "acme" });
    try expectOut(&h, "Acme Inc (acme) - Limited\n 1  member - 3 teams\n\nhttps://a - Paris\n\n> one\n> \n\n\n");
}

test "fj org create and edit send only what was given, and refuse a bad name first" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = api ++ "/orgs", .status = 201, .body = "{\"name\":\"new\",\"full_name\":\"\",\"visibility\":\"private\"}" },
        .{ .method = .PATCH, .path = api ++ "/orgs/new", .body = "{}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "create", "new", "-v", "private", "-a", "false" });
    try expectOut(&h, "created new private org new\n");
    try expectSent(&h, .POST, api ++ "/orgs", "{\"username\":\"new\",\"visibility\":\"private\",\"repo_admin_change_team_access\":false}");
    try fj.run(&h, 0, &.{ "org", "edit", "new", "-l", "Rome" });
    try expectSent(&h, .PATCH, api ++ "/orgs/new", "{\"location\":\"Rome\"}");
    for ([_][]const u8{ "a--b", "a b", "a-" }) |name| try fj.run(&h, 1, &.{ "org", "create", name });
    try fj.run(&h, 2, &.{ "org", "create", "x", "-v", "secret" });
    try std.testing.expectEqual(1, h.mock.count(.POST, api ++ "/orgs"));
}

test "fj org visibility does what it says" {
    var h: Harness = undefined;
    const public = api ++ "/orgs/acme/public_members/me";
    try h.init(&.{
        me,
        .{ .path = api ++ "/orgs/acme/members/me", .status = 204 },
        .{ .path = api ++ "/orgs/other/members/me", .status = 404 },
        .{ .path = public, .status = 404 },
        .{ .path = api ++ "/orgs/failed/members/me", .status = 500 },
        .{ .path = api ++ "/orgs/denied/members/me", .status = 204 },
        .{ .path = api ++ "/orgs/denied/public_members/me", .status = 403 },
        .{ .method = .PUT, .path = public, .status = 204 },
        .{ .method = .DELETE, .path = public, .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 1, &.{ "org", "visibility", "failed", "--set", "private" });
    try fj.run(&h, 1, &.{ "org", "visibility", "denied" });
    try fj.run(&h, 0, &.{ "org", "visibility", "acme" });
    try expectOut(&h, "You are a private member of acme\n");
    try fj.run(&h, 0, &.{ "org", "visibility", "acme", "--set", "public" });
    try expectOut(&h, "You are now a public member of acme\n");
    try std.testing.expectEqual(1, h.mock.count(.PUT, public));
    try std.testing.expectEqual(0, h.mock.count(.DELETE, public));
    try fj.run(&h, 0, &.{ "org", "visibility", "acme", "-s", "private" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, public));
    try fj.run(&h, 0, &.{ "org", "visibility", "other", "-s", "private" });
    try expectOut(&h, "You are not a member of other\n");
}

test "fj org labels are found by name and painted" {
    var h: Harness = undefined;
    const labels = api ++ "/orgs/acme/labels";
    const scoped = "{\"id\":7,\"name\":\"kind/ui\",\"color\":\"00ff00\",\"exclusive\":true}";
    try h.init(&.{
        .{ .path = labels, .body = "[" ++ scoped ++ "]" },
        .{ .method = .POST, .path = labels, .status = 201, .body = "{\"id\":8,\"name\":\"a/b\",\"color\":\"0000ff\",\"exclusive\":false}" },
        .{ .method = .PATCH, .path = labels ++ "/7", .body = "{\"id\":7,\"name\":\"ui\",\"color\":\"00ff00\"}" },
        .{ .method = .DELETE, .path = labels ++ "/7", .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "label", "list", "acme" });
    try expectOut(&h, "kind/ui\n");
    try fj.run(&h, 0, &.{ "org", "label", "add", "acme", "a/b", "#0000ff" });
    try expectOut(&h, "Created new label \x1b[48;2;0;0;255m a/b \n");
    try expectSent(&h, .POST, labels, "{\"name\":\"a/b\",\"color\":\"0000ff\",\"exclusive\":false,\"is_archived\":false}");
    try fj.run(&h, 0, &.{ "org", "label", "edit", "acme", "kind/ui", "--description", "updated" });
    try expectSent(&h, .PATCH, labels ++ "/7", "{\"description\":\"updated\"}");
    try fj.run(&h, 0, &.{ "org", "label", "edit", "acme", "kind/ui", "-n", "ui", "-a", "true" });
    try expectOut(&h, "Changed label \x1b[48;2;0;216;0m kind \x1b[48;2;0;255;0m ui  to \x1b[48;2;0;255;0m ui \n");
    try expectSent(&h, .PATCH, labels ++ "/7", "{\"name\":\"ui\",\"exclusive\":false,\"is_archived\":true}");
    try fj.run(&h, 0, &.{ "org", "label", "rm", "acme", "kind/ui" });
    try fj.run(&h, 1, &.{ "org", "label", "rm", "acme", "Kind/ui" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, labels ++ "/7"));
}

test "fj org repo create adds the remote it is told to, never over another" {
    var h: Harness = undefined;
    const repos = api ++ "/orgs/acme/repos";
    try h.init(&.{
        .{ .method = .POST, .path = repos, .status = 201, .body = "{\"html_url\":\"http://x/acme/new\",\"clone_url\":\"http://x/acme/new.git\",\"ssh_url\":\"git@x:acme/new.git\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "repo", "create", "acme", "new", "-P" });
    try expectOut(&h, "created new repo at http://x/acme/new\n");
    try expectSent(&h, .POST, repos, "{\"name\":\"new\",\"private\":true,\"auto_init\":false,\"default_branch\":\"main\",\"readme\":\"\",\"template\":false,\"trust_model\":\"default\"}");
    try fj.run(&h, 1, &.{ "org", "repo", "create", "acme", "new", "-r", "up" });
    try h.clone("work", "acme", "old");
    try fj.run(&h, 1, &.{ "org", "repo", "create", "acme", "new", "--push" });
    try fj.run(&h, 0, &.{ "org", "-R", "origin", "repo", "create", "acme", "new" });
    try std.testing.expectEqual(2, h.mock.count(.POST, repos));
    try fj.run(&h, 0, &.{ "org", "-R", "origin", "repo", "create", "acme", "new", "-r", "up" });
    try fj.run(&h, 0, &.{ "org", "repo", "create", "acme", "new", "-r", "over-ssh", "-S" });
    try h.git(&.{ "-C", "work", "config", "--get", "remote.up.url", "^http://x/acme/new.git$" });
    try h.git(&.{ "-C", "work", "config", "--get", "remote.over-ssh.url", "^git@x:acme/new.git$" });
}

const teams_body =
    \\[{"id":3,"name":"devs","permission":"write","description":"d","units_map":{"repo.code":"write","repo.wiki":"read"}},
    \\{"id":4,"name":"boss","permission":"admin","units_map":{}},{"id":1,"name":"Owners","permission":"owner"}]
;

test "fj org teams sort by permission and list what they reach" {
    var h: Harness = undefined;
    const teams = api ++ "/orgs/acme/teams";
    try h.init(&.{
        .{ .path = teams, .body = teams_body },
        .{ .method = .POST, .path = teams, .status = 201, .body = "{\"name\":\"ops\",\"organization\":{\"name\":\"acme\"}}" },
        .{ .path = api ++ "/teams/4", .body = "{\"id\":4,\"permission\":\"admin\"}" },
        .{ .method = .PATCH, .path = api ++ "/teams/4", .body = "{}" },
        .{ .path = api ++ "/teams/3", .body = "{\"permission\":\"write\",\"units_map\":{\"repo.code\":\"write\",\"repo.issues\":\"read\"}}" },
        .{ .method = .PATCH, .path = api ++ "/teams/3", .body = "{}" },
        .{ .method = .DELETE, .path = api ++ "/teams/3", .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "team", "list", "acme" });
    try expectOut(&h, "- Owners\n- boss\n- devs\n");
    try fj.run(&h, 0, &.{ "org", "team", "view", "acme", "devs", "-p" });
    try expectOut(&h, "devs in org acme \n\n> d\n\n\nRead/Write:\n- Wikis\n\nRead/Write:\n- Code\n\n");
    try fj.run(&h, 0, &.{ "org", "team", "create", "acme", "ops", "-A", "-r", "code,issues", "-w", "code" });
    try expectOut(&h, "created new admin team ops in org acme\n");
    try expectSent(&h, .POST, teams, "{\"name\":\"ops\",\"can_create_org_repo\":false,\"includes_all_repositories\":false,\"permission\":\"admin\",\"units_map\":{\"repo.code\":\"write\",\"repo.issues\":\"read\"}}");
    try fj.run(&h, 0, &.{ "org", "team", "edit", "acme", "devs", "--include-all-repos", "true" });
    try expectSent(&h, .PATCH, api ++ "/teams/3", "{\"name\":\"devs\",\"includes_all_repositories\":true,\"permission\":\"write\",\"units_map\":{\"repo.code\":\"write\",\"repo.issues\":\"read\"}}");
    try fj.run(&h, 2, &.{ "org", "team", "edit", "acme", "boss", "--include-all-repos", "true", "--read-permissions", "code" });
    try h.expectErr("--admin false");
    try std.testing.expectEqual(0, h.mock.count(.PATCH, api ++ "/teams/4"));
    try fj.run(&h, 0, &.{ "org", "team", "edit", "acme", "boss", "-A", "false", "-w", "code" });
    try expectSent(&h, .PATCH, api ++ "/teams/4", "{\"name\":\"boss\",\"permission\":\"write\",\"units_map\":{\"repo.code\":\"write\"}}");

    for ([_][]const u8{ "", "n\n", "YES\n" }) |answer| {
        h.ctx.stdin_data = answer;
        try fj.run(&h, 0, &.{ "org", "team", "delete", "acme", "devs" });
        try expectOut(&h, "Are you sure you want to delete acme/devs?Team not deleted.\n");
    }
    try std.testing.expectEqual(0, h.mock.count(.DELETE, api ++ "/teams/3"));
    h.ctx.stdin_data = "y\n";
    try fj.run(&h, 0, &.{ "org", "team", "delete", "acme", "devs" });
    try expectOut(&h, "Are you sure you want to delete acme/devs?Team deleted.\n");
}

test "fj org team repositories and members" {
    var h: Harness = undefined;
    const team = api ++ "/teams/3";
    try h.init(&.{
        .{ .path = api ++ "/orgs/acme/teams", .body = teams_body },
        .{ .path = team ++ "/repos", .query = "page=2&limit=20", .raw = counted("21", "[{\"full_name\":\"acme/tools\"}]") },
        .{ .path = team ++ "/members", .raw = counted("2", "[{\"login\":\"al\",\"full_name\":\"Al B\"},{\"login\":\"bo\",\"full_name\":\"\"}]") },
        .{ .method = .PUT, .path = team ++ "/repos/acme/tools", .status = 204 },
        .{ .method = .DELETE, .path = team ++ "/members/bo", .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "org", "team", "repo", "list", "acme", "devs", "-p", "2" });
    try expectOut(&h, "- acme/tools\n");
    try std.testing.expectEqualStrings("Page 2 of 2\n", h.stderr());
    try fj.run(&h, 0, &.{ "org", "team", "member", "list", "acme", "devs" });
    try expectOut(&h, "- Al B (al)\n- bo\n");
    try fj.run(&h, 0, &.{ "org", "team", "repo", "add", "acme", "devs", "tools" });
    try expectOut(&h, "Added acme/tools to team devs\n");
    try fj.run(&h, 0, &.{ "org", "team", "member", "rm", "acme", "devs", "bo" });
    try expectOut(&h, "Removed bo from team devs\n");
    try fj.run(&h, 1, &.{ "org", "team", "member", "rm", "acme", "none", "bo" });
}
