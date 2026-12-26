const std = @import("std");
const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Mock = @import("../testing/Mock.zig");
const fj = @import("shim_fj.zig");

const repository =
    \\{"full_name":"o/r","name":"r","owner":{"login":"o"},"description":"a tool\nof two lines","language":"Zig",
    \\"stars_count":1,"watchers_count":2,"forks_count":0,"open_issues_count":3,"open_pr_counter":1,"release_counter":0,
    \\"has_issues":true,"has_pull_requests":true,"has_releases":true,"html_url":"https://h/o/r"}
;

fn start(h: *Harness, routes: []const Mock.Route) !void {
    try h.init(routes, .{});
    errdefer h.deinit();
    try fj.setUp(h);
}

fn words(comptime n: usize) []const u8 {
    return if (n == 0) "" else "word " ++ words(n - 1);
}

fn expectBody(h: *Harness, method: std.http.Method, path: []const u8, body: []const u8) !void {
    try testing.expectEqualStrings(body, h.mock.lastBody(method, path) orelse return error.TestNoRequest);
}

test "fj repo view prints a repository's words and counts" {
    var h: Harness = undefined;
    try start(&h, &.{.{ .path = "/api/v1/repos/o/r", .body = repository }});
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "view", "o/r" });
    try testing.expectEqualStrings(
        \\o/r
        \\
        \\> a tool
        \\> of two lines
        \\
        \\Primary language is Zig
        \\1 star - 2 watching - 0 forks
        \\3 issues - 1 PR - 0 releases
        \\
        \\View online at https://h/o/r
        \\
    , h.stdout());
}

test "fj repo readme quotes Markdown as it is and breaks the lines of anything else" {
    const long = comptime words(20);
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/contents", .body =
        \\[{"name":"readme","type":"dir"},{"name":"README.md","type":"file"}]
        },
        .{ .path = "/api/v1/repos/o/r/raw/README.md", .body = "# r\n\n" ++ long ++ "\n\n" },
        .{ .path = "/api/v1/repos/o/s/contents", .body =
        \\[{"name":"README","type":"file"}]
        },
        .{ .path = "/api/v1/repos/o/s/raw/README", .body = "# s\n" ++ long ++ "\n" },
        .{ .path = "/api/v1/repos/o/t/contents", .body = "[]" },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "readme", "o/r" });
    try testing.expectEqualStrings("> # r\n> \n> " ++ long ++ "\n> \n\n", h.stdout());
    try fj.run(&h, 0, &.{ "repo", "readme", "o/s" });
    try testing.expectEqualStrings("> # s\n> " ++ comptime words(14) ++ "word\n> " ++ words(5) ++ "\n", h.stdout());
    try fj.run(&h, 1, &.{ "repo", "readme", "o/t" });
}

test "fj repo create sends what it was given, and adds the remote it was told to" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .POST, .path = "/api/v1/user/repos", .status = 201, .body =
        \\{"full_name":"me/new","html_url":"https://h/me/new","clone_url":"https://h/me/new.git","ssh_url":"ssh://git@h/me/new.git"}
        },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "create", "new", "-d", "a thing", "-P" });
    try h.expectOut("https://h/me/new");
    const sent = h.mock.lastBody(.POST, "/api/v1/user/repos").?;
    for ([_][]const u8{ "\"name\":\"new\"", "\"description\":\"a thing\"", "\"private\":true" }) |part|
        try testing.expect(std.mem.indexOf(u8, sent, part) != null);
    try h.git(&.{"init"});
    try fj.run(&h, 0, &.{ "repo", "create", "new", "--remote", "origin" });
    try fj.run(&h, 0, &.{ "-H", try h.base(), "repo", "create", "new", "--remote", "other", "--ssh" });
    const git = @import("../git.zig");
    try testing.expectEqualStrings("https://h/me/new.git", (try git.capture(&h.ctx, &.{ "remote", "get-url", "origin" })).?);
    try testing.expectEqualStrings("ssh://git@h/me/new.git", (try git.capture(&h.ctx, &.{ "remote", "get-url", "other" })).?);
}

test "fj repo clone names the directory after the repository and a fork's parent upstream" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.git(&.{ "init", "--bare", "server.git" });
    const url = try h.slashPath("server.git");
    h.mock.routes = &.{
        .{ .path = "/api/v1/repos/me/r", .body = try std.fmt.allocPrint(h.arena.allocator(),
            \\{{"full_name":"me/r","name":"r","clone_url":"{s}","ssh_url":"{s}/no",
            \\"parent":{{"full_name":"o/r","name":"r","owner":{{"login":"o"}},"clone_url":"{s}","ssh_url":"{s}/no"}}}}
        , .{ url, url, url, url }) },
        .{ .path = "/api/v1/repos/me/evil", .body = try std.fmt.allocPrint(h.arena.allocator(),
            \\{{"full_name":"me/evil","name":"../evil","clone_url":"{s}"}}
        , .{url}) },
    };
    h.mock.used = try h.arena.allocator().alloc(u32, 2);
    @memset(h.mock.used, 0);
    try fj.run(&h, 0, &.{ "repo", "clone", "me/r" });
    try h.expectErr("");
    const git = @import("../git.zig");
    try testing.expectEqualStrings(url, (try git.capture(&h.ctx, &.{ "-C", "r", "remote", "get-url", "origin" })).?);
    try testing.expectEqualStrings(url, (try git.capture(&h.ctx, &.{ "-C", "r", "remote", "get-url", "upstream" })).?);
    try fj.run(&h, 0, &.{ "repo", "clone", "me/r", "named" });
    try h.tmp.dir.access(testing.io, "named/.git", .{});
    try fj.run(&h, 1, &.{ "repo", "clone", "me/evil" });
}

test "fj repo clone --ssh hands git the identity file" {
    if (@import("../platform.zig").windows) return error.SkipZigTest;
    var h: Harness = undefined;
    try start(&h, &.{.{ .path = "/api/v1/repos/o/r", .body =
        \\{"full_name":"o/r","name":"r","clone_url":"no","ssh_url":"ssh://git@h.test/o/r.git"}
    }});
    defer h.deinit();
    const program = try h.script("fake-ssh", "echo \"$@\" >> \"$HOME/ssh-args\"\nexit 1\n");
    try h.env.put("GIT_SSH_COMMAND", program);
    try fj.run(&h, 1, &.{ "repo", "clone", "o/r", "--ssh", "--identity-file", "my key" });
    const seen = try h.tmp.dir.readFileAlloc(testing.io, "ssh-args", h.arena.allocator(), .limited(4096));
    const wanted = try std.fmt.allocPrint(h.arena.allocator(), "-i {s} -o IdentitiesOnly=yes", .{try h.path("my key")});
    try testing.expect(std.mem.indexOf(u8, seen, wanted) != null);
}

test "fj repo delete does nothing without a yes" {
    var h: Harness = undefined;
    try start(&h, &.{ .{ .path = "/api/v1/repos/o/r", .body = repository }, .{ .method = .DELETE, .path = "/api/v1/repos/o/r", .status = 204 } });
    defer h.deinit();
    for ([_][]const u8{ "", "n\n", "yeah\n" }) |answer| {
        h.ctx.stdin_data = answer;
        try fj.run(&h, 0, &.{ "repo", "delete", "o/r" });
        try h.expectOut("Did not delete");
    }
    try testing.expectEqual(0, h.mock.count(.DELETE, "/api/v1/repos/o/r"));
    h.ctx.stdin_data = "yes\n";
    try fj.run(&h, 0, &.{ "repo", "delete", "o/r" });
    try testing.expect(std.mem.endsWith(u8, h.stdout(), "Deleted o/r\n"));
}

test "fj repo edit checks the avatar first, and sends only what was given" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .PATCH, .path = "/api/v1/repos/o/r", .body = "{\"full_name\":\"o/s\",\"name\":\"s\",\"owner\":{\"login\":\"o\"}}" },
        .{ .method = .POST, .path = "/api/v1/repos/o/s/avatar", .status = 204 },
    });
    defer h.deinit();
    try fj.run(&h, 1, &.{ "repo", "edit", "o/r", "--name", "s", "--avatar", "missing.png" });
    try testing.expectEqual(0, h.mock.requests.items.len);
    try h.tmp.dir.writeFile(testing.io, .{ .sub_path = "a.png", .data = "png" });
    try fj.run(&h, 0, &.{ "repo", "edit", "o/r", "--name", "s", "-d", "", "--avatar", "a.png" });
    try expectBody(&h, .PATCH, "/api/v1/repos/o/r", "{\"description\":\"\",\"name\":\"s\"}");
    try expectBody(&h, .POST, "/api/v1/repos/o/s/avatar", "{\"image\":\"cG5n\"}");
}

test "fj repo units changes one unit" {
    var h: Harness = undefined;
    try start(&h, &.{.{ .method = .PATCH, .path = "/api/v1/repos/o/r", .body = repository }});
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "units", "o/r", "issues", "-e", "false" });
    try expectBody(&h, .PATCH, "/api/v1/repos/o/r", "{\"has_issues\":false}");
    try fj.run(&h, 0, &.{ "repo", "units", "o/r", "prs", "--default-merge-style", "squash" });
    try expectBody(&h, .PATCH, "/api/v1/repos/o/r", "{\"default_merge_style\":\"squash\"}");
    try fj.run(&h, 2, &.{ "repo", "units", "o/r", "prs", "--default-merge-style", "nonsense" });
}

test "fj repo labels finds a label by its name" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r/labels", .body =
        \\[{"id":4,"name":"bug","color":"ff0000","description":"broken"},{"id":5,"name":"kind/x","color":"646464","exclusive":true,"is_archived":true}]
        },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/labels/4", .status = 204 },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "labels", "o/r", "view", "-a" });
    try h.expectOut("\x1b[48;2;255;0;0m bug ");
    try h.expectOut("\x1b[48;2;85;85;85m kind \x1b[48;2;100;100;100m x ");
    try h.expectOut("(archived)");
    try fj.run(&h, 0, &.{ "repo", "labels", "o/r", "delete", "bug" });
    try testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/repos/o/r/labels/4"));
    try fj.run(&h, 1, &.{ "repo", "labels", "o/r", "delete", "nope" });
}

test "fj repo migrate asks for the credentials and never repeats them" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .method = .POST, .path = "/api/v1/repos/migrate", .status = 500, .times = 1, .body = "{\"message\":\"cannot clone https://me:p%20w@h/o/r.git (p w)\"}" },
        .{ .method = .POST, .path = "/api/v1/repos/migrate", .status = 201, .body = "{\"html_url\":\"https://h/me/r\"}" },
    });
    defer h.deinit();
    h.ctx.stdin_data = "me\np w\n";
    try fj.run(&h, 1, &.{ "repo", "migrate", "-l", "h/o/r", "r" });
    try testing.expect(std.mem.indexOf(u8, h.stderr(), "cannot clone") == null);
    try testing.expectEqualStrings("Username:Password:Migrating...\n", h.stdout());
    try fj.run(&h, 0, &.{ "repo", "migrate", "-s", "forgejo", "-i", "wiki,prs", "h/o/r", "acme/r" });
    const sent = h.mock.lastBody(.POST, "/api/v1/repos/migrate").?;
    for ([_][]const u8{ "\"clone_addr\":\"https://h/o/r.git\"", "\"repo_owner\":\"acme\"", "\"service\":\"forgejo\"", "\"wiki\":true", "\"pull_requests\":true", "\"issues\":false" }) |part|
        try testing.expect(std.mem.indexOf(u8, sent, part) != null);
    try fj.run(&h, 1, &.{ "repo", "migrate", "-i", "wiki", "h/o/r", "r" });
}

test "fj repo star, watch and their status" {
    var h: Harness = undefined;
    try start(&h, &.{
        .{ .path = "/api/v1/repos/o/r", .body = repository },
        .{ .path = "/api/v1/user/starred/o/r", .status = 404 },
        .{ .method = .PUT, .path = "/api/v1/user/starred/o/r", .status = 204 },
        .{ .path = "/api/v1/repos/o/r/subscription", .body = "{}" },
        .{ .path = "/api/v1/user/starred", .body = "[" ++ repository ++ "]" },
    });
    defer h.deinit();
    try fj.run(&h, 0, &.{ "repo", "star", "o/r" });
    try testing.expectEqualStrings("Starred o/r!\n", h.stdout());
    try fj.run(&h, 0, &.{ "repo", "unstar", "o/r" });
    try testing.expectEqualStrings("You already don't star this repo\n", h.stdout());
    try fj.run(&h, 0, &.{ "repo", "watch", "o/r" });
    try testing.expectEqualStrings("You already watch this repo\n", h.stdout());
    try fj.run(&h, 0, &.{ "repo", "star-status", "--list" });
    try testing.expectEqualStrings("You star 1 repo\nStarred o/r\n", h.stdout());
}
