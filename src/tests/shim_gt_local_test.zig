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

test "gt aliases have dynamic fields and cannot run smith shell aliases" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try std.testing.expectEqual(0, h.run(&.{ "alias", "set", "co", "pr checkout" }));
    try gt.run(&h, 2, &.{ "alias", "set", "danger", "!echo no" });
    try gt.run(&h, 2, &.{ "alias", "set", "issue", "pr list" });
    try gt.run(&h, 0, &.{ "alias", "set", "co", "version" });
    try gt.run(&h, 0, &.{ "alias", "set", "v", "co" });
    try gt.run(&h, 2, &.{ "alias", "set", "co", "v", "--clobber" });
    try gt.run(&h, 0, &.{"v"});
    try std.testing.expect(std.mem.startsWith(u8, h.stdout(), "gt version"));
    try gt.run(&h, 0, &.{ "alias", "list", "--json", "v,co" });
    try std.testing.expectEqualStrings("{\"co\":\"version\",\"v\":\"co\"}\n", h.stdout());
    try gt.run(&h, 2, &.{ "alias", "delete", "--all" });
    try gt.run(&h, 0, &.{ "alias", "delete", "v", "co" });
    try std.testing.expectEqualStrings("pr checkout", (try @import("../settings.zig").load(&h.ctx)).alias("co").?.expansion);
}

test "gt config separates instance and global preferences and validates field selection" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.run(&h, 0, &.{ "config", "set", "editor", "vim" });
    try gt.run(&h, 0, &.{ "config", "get", "editor", "--show-source", "--json", "editor" });
    try std.testing.expectEqualStrings("{\"editor\":{\"source\":\"config.zon\",\"value\":\"vim\"}}\n", h.stdout());
    try gt.run(&h, 2, &.{ "config", "get", "editor", "--json", "browser" });
    try gt.run(&h, 2, &.{ "config", "set", "ssh_host", "key.example" });
    try gt.run(&h, 0, &.{ "config", "set", "ssh_host", "key.example", "--host", try h.base() });
    try gt.run(&h, 0, &.{ "config", "list", "--json", "ssh_host,editor" });
    try std.testing.expectEqualStrings("{\"editor\":\"vim\",\"ssh_host\":\"key.example\"}\n", h.stdout());
    try gt.run(&h, 2, &.{ "config", "set", "insecure", "true" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt preference sources follow the loaded snapshot across a mode migration" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.run(&h, 0, &.{ "config", "set", "editor", "vim" });
    const before = try @import("../settings.zig").loadWithSource(&h.ctx);
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try gt.run(&h, 0, &.{ "config", "set", "editor", "nano" });
    try std.testing.expectEqualStrings("vim", before.prefs.editor.?);
    try std.testing.expectEqualStrings("config.zon", before.source);
    try gt.run(&h, 0, &.{ "config", "get", "editor", "--show-source" });
    try std.testing.expectEqualStrings("nano\tconfig-v2.zon\n", h.stdout());
}

test "gt command coverage includes every runnable path" {
    try std.testing.expectEqual(0, @import("../shim/gt.zig").tool.pending());
}

test "gt browse prints escaped URLs for source ranges without opening the browser" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/repos/o/r/issues/2", .body = "{\"pull_request\":{}}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "browse", "-n", "-b", "feature/a", "my dir/a:1-3" });
    try std.testing.expect(std.mem.endsWith(u8, h.stdout(), "/o/r/src/branch/feature/a/my%20dir/a?display=source#L1-L3\n"));
    try gt.run(&h, 0, &.{ "browse", "-n", "2" });
    try std.testing.expect(std.mem.endsWith(u8, h.stdout(), "/o/r/pulls/2\n"));
    try gt.run(&h, 2, &.{ "browse", "-n", "--actions", "--releases" });
    try gt.run(&h, 2, &.{ "browse", "-n", "--blame" });
}

test "gt doctor reports an account failure as a failed check" {
    var h: Harness = undefined;
    try h.init(&.{ .{ .path = "/api/v1/version", .body = "{\"version\":\"1\"}" }, .{ .path = "/api/v1/user", .status = 401, .body = "{}" } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "doctor", "--json", "repo,checks" });
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "\"name\":\"Account\",\"status\":\"failed\"") != null);
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/repos/o/r"));
}

test "gt schema covers each fixed JSON shape and resolves command aliases offline" {
    const tool = @import("../shim/gt.zig").tool;
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    try gt.run(&h, 0, &.{"schema"});
    const report = try std.json.parseFromSliceLeaky(std.json.Value, h.ctx.alloc, h.stdout(), .{});
    const rows = report.object.get("commands").?.array.items;
    var count: usize = 0;
    for (tool.grammar.surface.commands) |cmd| {
        if (!cmd.runs) try std.testing.expect(tool.grammar.surface.isGroup(cmd.path));
        if (cmd.types.len == 0) continue;
        try std.testing.expectEqual(cmd.json.len, cmd.types.len);
        const row = rows[count].object;
        try std.testing.expectEqualStrings(cmd.path, row.get("command").?.string[3..]);
        try std.testing.expectEqual(cmd.json.len, row.get("fields").?.array.items.len);
        count += 1;
    }
    try std.testing.expectEqual(count, rows.len);
    try gt.run(&h, 0, &.{ "schema", "issue", "ls", "--jq", ".commands[0].command" });
    try std.testing.expectEqualStrings("gt issue list\n", h.stdout());
    try gt.run(&h, 2, &.{ "schema", "alias", "list" });
    try gt.run(&h, 2, &.{ "schema", "unknown" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt help and manual resolve nested commands without executing them" {
    var h: Harness = undefined;
    try h.init(&.{}, .{ .config = false });
    defer h.deinit();
    try gt.run(&h, 0, &.{ "help", "repo", "delete" });
    try h.expectOut("gt repo delete");
    try gt.run(&h, 0, &.{ "help", "formatting" });
    try h.expectOut("--csv");
    try gt.run(&h, 2, &.{ "help", "unknown" });
    try gt.run(&h, 0, &.{ "man", "issue", "ls" });
    try h.expectOut(".TH GT 1");
    try h.expectOut("gt issue list");
    try gt.run(&h, 0, &.{ "man", "-o", "page.1", "pr", "view" });
    try gt.run(&h, 1, &.{ "man", "-o", "page.1" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt Git helper confines the response to the requested login and origin" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const tool = @import("../shim/gt.zig").tool;
    const url = try h.base();
    const query = try std.fmt.allocPrint(h.ctx.alloc, "url={s}/o/r.git\n\n", .{url});
    for ([_][]const u8{ "store", "erase" }) |op| {
        h.ctx.stdin_data = query;
        try std.testing.expectEqual(0, tool.run(&h.ctx, &.{ "auth", "git-credential", op }));
        try std.testing.expectEqual(0, h.stdout().len);
    }
    for ([_][]const u8{ "url=https://wrong.invalid/o/r\n\n", "username=other\n", "protocol=ssh\nhost=localhost\n\n" }) |request| {
        h.ctx.stdin_data = try std.mem.concat(h.ctx.alloc, u8, &.{ request, query });
        try std.testing.expectEqual(0, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
        try std.testing.expectEqual(0, h.stdout().len);
    }
    for ([_][]const u8{ "host=a\nhost=b\n", "url=https://a/x/%2f\n", "url=https://a\nhost=b\n", "url=https://a\npath=../x\n" }) |request| {
        h.ctx.stdin_data = request;
        try std.testing.expectEqual(2, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
        try std.testing.expectEqual(0, h.stdout().len);
    }
    h.ctx.stdin_data = query;
    try std.testing.expectEqual(0, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
    try std.testing.expect(std.mem.startsWith(u8, h.stdout(), "username=me\npassword="));
    try std.testing.expect(std.mem.endsWith(u8, h.stdout(), "\n\n"));
}

test "gt auth logout removes a scoped login with no readable username after confirmation" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/forgejo/v1/version", .body = @import("fixtures.zig").version },
        .{ .path = "/api/v1/user", .status = 403, .body = "{}" },
    }, .{ .config = false });
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "limited";
    try gt.run(&h, 0, &.{ "auth", "login", "--with-token", "--credential-store", "file" });
    try std.testing.expect((try config.load(&h.ctx)).hosts[0].user == null);
    try gt.run(&h, 2, &.{ "auth", "logout" });
    try gt.run(&h, 0, &.{ "auth", "logout", "--yes" });
    try std.testing.expectEqual(0, (try config.load(&h.ctx)).hosts.len);
}

test "gt auth refuses a logout confirmation after a switch or replacement" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    var cfg = try config.load(&h.ctx);
    const named = cfg.hosts[0];
    var unnamed = named;
    unnamed.user = null;
    try cfg.put(h.ctx.alloc, unnamed);
    try config.save(&h.ctx, cfg);
    const auth = @import("../cmd/auth.zig");
    try std.testing.expectError(error.Reported, auth.logoutConfirmed(&h.ctx, named));
    try cfg.put(h.ctx.alloc, named);
    try config.save(&h.ctx, cfg);
    try std.testing.expectError(error.Reported, auth.logoutConfirmed(&h.ctx, unnamed));
    var other = named;
    other.token = "changed";
    try cfg.put(h.ctx.alloc, other);
    try config.save(&h.ctx, cfg);
    try std.testing.expectError(error.Reported, auth.logoutConfirmed(&h.ctx, named));
    try std.testing.expectEqual(2, (try config.load(&h.ctx)).hosts.len);
}

test "gt auth login refuses an account added between discovery and the save lock" {
    var h: Harness = undefined;
    var routes = [_]Harness.Mock.Route{
        .{ .path = "/api/forgejo/v1/version", .body = @import("fixtures.zig").version },
        .{ .path = "/api/v1/user", .status = 403, .body = "{}" },
    };
    try h.init(&routes, .{});
    defer h.deinit();
    try gt.setUp(&h);
    var raced = (try config.load(&h.ctx)).hosts[0];
    raced.user = null;
    var writer: std.Io.Writer.Allocating = .init(h.ctx.alloc);
    try std.zon.stringify.serialize(config.Config{ .hosts = &.{raced} }, .{}, &writer.writer);
    routes[1].write_before_reply = .{ .sub_path = try h.path("config/hosts.zon"), .data = writer.written() };
    h.ctx.stdin_data = "limited";
    try gt.run(&h, 1, &.{ "auth", "login", "--with-token", "--credential-store", "file" });
    try h.expectErr("login changed");
    try std.testing.expect(@import("../oauth.zig").sameLogin((try config.load(&h.ctx)).hosts[0], raced));
}

test "gt Git helper verifies environment credentials even when Git supplies no username" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"bob\"}", .times = 2 },
        .{ .path = "/api/v1/user", .status = 403, .body = "{}" },
    }, .{});
    defer h.deinit();
    const tool = @import("../shim/gt.zig").tool;
    const query = try std.fmt.allocPrint(h.ctx.alloc, "url={s}/o/r.git\n\n", .{try h.base()});
    const host = (try config.load(&h.ctx)).hosts[0];
    try h.env.put("SMITH_TOKEN", "generic");
    try h.env.put(try config.tokenVariable(h.ctx.alloc, host.name), "specific");
    h.ctx.stdin_data = try std.mem.concat(h.ctx.alloc, u8, &.{ "username=me\n", query });
    try std.testing.expectEqual(0, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
    try std.testing.expectEqual(0, h.stdout().len);
    h.ctx.stdin_data = query;
    try std.testing.expectEqual(0, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
    try std.testing.expect(std.mem.eql(u8, h.stdout(), "username=bob\npassword=specific\n\n"));
    h.out.clearRetainingCapacity();
    h.ctx.stdin_data = query;
    try std.testing.expectEqual(1, tool.run(&h.ctx, &.{ "auth", "git-credential", "get" }));
    try std.testing.expectEqual(0, h.stdout().len);
    try std.testing.expectEqual(3, h.mock.count(.GET, "/api/v1/user"));
}

test "gt verifies an overridden identity before resolving a named account's repository" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"bob\"}", .times = 2 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
        .{ .path = "/api/v1/repos/me/project/issues", .body = "[]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "list", "--user", "me", "--repo", "project" });
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/user"));
    try h.env.put("SMITH_TOKEN", "override");
    try gt.run(&h, 1, &.{ "issue", "list", "--user", "me", "--repo", "project" });
    try h.expectErr("requested account");
    try h.env.put("GITEA_CLI_USER", "me");
    try gt.run(&h, 1, &.{ "issue", "list", "--repo", "project", "--sudo", "me" });
    try h.expectErr("requested account");
    try std.testing.expectEqual(0, h.mock.count(.GET, "/api/v1/repos/bob/project/issues"));
    try std.testing.expectEqual(1, h.mock.count(.GET, "/api/v1/repos/me/project/issues"));
    try gt.run(&h, 0, &.{ "issue", "list", "--repo", "project" });
    try std.testing.expectEqual(2, h.mock.count(.GET, "/api/v1/repos/me/project/issues"));
    try std.testing.expectEqual(3, h.mock.count(.GET, "/api/v1/user"));
}
