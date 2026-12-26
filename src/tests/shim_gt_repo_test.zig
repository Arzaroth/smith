const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const git = @import("../git.zig");
const repo = "/api/v1/repos/o/r";

test "gt repo set-default saves the verified instance and repository in this clone" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = repo, .body = "{\"full_name\":\"o/r\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "set-default", "o/r" });
    try h.clone("proj", "o", "r");
    try gt.run(&h, 0, &.{ "repo", "set-default", "o/r" });
    try gt.run(&h, 0, &.{ "repo", "set-default", "--view" });
    try std.testing.expectEqualStrings(try std.mem.concat(h.ctx.alloc, u8, &.{ try h.base(), "/o/r\n" }), h.stdout());
    try gt.run(&h, 2, &.{ "repo", "set-default", "--unset", "o/r" });
    try gt.run(&h, 0, &.{ "repo", "set-default", "--unset" });
    try std.testing.expect(try git.capture(&h.ctx, &.{ "config", "--local", "--get", "gt.repository" }) == null);
}

test "gt repo deploy-key checks ownership and requires confirmation" {
    const key = repo ++ "/keys/12";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = key, .body = "{\"id\":12,\"repository\":{\"full_name\":\"o/other\"}}", .times = 1 },
        .{ .path = key, .body = "{\"id\":12}" },
        .{ .method = .DELETE, .path = key, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "repo", "deploy-key", "delete", "12", "--yes" });
    try gt.run(&h, 2, &.{ "repo", "deploy-key", "delete", "12" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, key));
    try gt.run(&h, 0, &.{ "repo", "deploy-key", "delete", "12", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, key));
}

test "gt repo edits preserve omitted settings and reject unsupported edits before writing" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = "{\"topics\":[\"one\",\"two\"]}" },
        .{ .method = .PATCH, .path = repo, .body = "{}" },
        .{ .method = .PUT, .path = repo ++ "/topics", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "edit", "--add-topic", "bad!" });
    try gt.run(&h, 2, &.{ "repo", "edit", "--remove-topic", "same", "--add-topic", "Same" });
    try gt.run(&h, 2, &.{ "repo", "edit", "--enable-issues", "--issue-creation", "writer" });
    try gt.run(&h, 2, &.{ "repo", "edit", "--enable-wiki", "-R", "o/r?wrong" });
    try gt.run(&h, 0, &.{ "repo", "edit", "--enable-wiki", "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.PATCH, repo));
    try gt.run(&h, 0, &.{ "repo", "edit", "--enable-wiki=false", "--add-topic", "THREE", "--remove-topic", "two" });
    try std.testing.expectEqualStrings("{\"has_wiki\":false}", h.mock.lastBody(.PATCH, repo).?);
    try std.testing.expectEqualStrings("{\"topics\":[\"one\",\"three\"]}", h.mock.lastBody(.PUT, repo ++ "/topics").?);
}

test "gt repo delete and archive never take yes from an inferred repository" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .DELETE, .path = repo, .status = 204 }}, .{});
    defer h.deinit();
    try h.env.put("GITEA_CLI_HOST", try h.base());
    try h.clone("proj", "o", "r");
    try gt.run(&h, 2, &.{ "repo", "delete", "--yes" });
    try gt.run(&h, 2, &.{ "repo", "archive", "--yes" });
    try gt.run(&h, 2, &.{ "repo", "delete", "--yes", "o/r", "--repo", "o/other" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, repo));
    try gt.run(&h, 0, &.{ "repo", "delete", "o/r", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, repo));
}

test "gt repo clone refuses a response that would send git to another host" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = repo, .body = "{\"full_name\":\"o/r\",\"clone_url\":\"https://other.invalid/o/r.git\",\"ssh_url\":\"git@other.invalid:o/r.git\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "clone", "o/r", "--depth", "-1" });
    try gt.run(&h, 2, &.{ "repo", "fork", "--clone", "--add-remote" });
    try gt.run(&h, 2, &.{ "repo", "sync", "--branch", "../other" });
    try std.testing.expectEqual(0, h.mock.count(.GET, repo));
    try gt.run(&h, 1, &.{ "repo", "clone", "o/r" });
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "remote") != null);
}

test "gt repo sync starts a mirror update only when no branch is selected" {
    var h: Harness = undefined;
    try h.init(&.{ .{ .path = repo, .body = "{\"mirror\":true}" }, .{ .method = .POST, .path = repo ++ "/mirror-sync", .status = 200 } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "sync", "--branch", "main" });
    try gt.run(&h, 0, &.{ "repo", "sync", "--json", "branch,remote" });
    try std.testing.expectEqualStrings("{\"branch\":\"\",\"remote\":\"\"}\n", h.stdout());
    try std.testing.expectEqual(1, h.mock.count(.POST, repo ++ "/mirror-sync"));
}

test "gt repo create validates local options first, and a dry run makes no remote" {
    var h: Harness = undefined;
    try h.init(&.{ .{ .path = "/api/v1/user", .body = "{\"login\":\"o\"}" }, .{ .method = .POST, .path = "/api/v1/user/repos", .times = 1, .body = "{\"full_name\":\"me/new\"}" }, .{ .method = .POST, .path = "/api/v1/user/repos", .body = "{\"full_name\":\"me/new\",\"private\":true}" } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "create", "new", "--push" });
    try gt.run(&h, 2, &.{ "repo", "create", "new", "--source", ".", "--dry-run" });
    try gt.run(&h, 2, &.{ "repo", "create", "new", "--clone", "--dry-run" });
    try gt.run(&h, 2, &.{ "repo", "create", "new", "--template", "o/model", "--as-template" });
    try gt.run(&h, 0, &.{ "repo", "create", "new", "--private", "--dry-run", "--json", "name" });
    try std.testing.expectEqual(0, h.mock.count(.POST, "/api/v1/user/repos"));
    try gt.run(&h, 1, &.{ "repo", "create", "new", "--private", "--json", "full_name" });
    try gt.run(&h, 0, &.{ "repo", "create", "new", "--private", "--json", "full_name" });
    try std.testing.expectEqualStrings("{\"full_name\":\"me/new\"}\n", h.stdout());
    try std.testing.expectEqual(2, h.mock.count(.POST, "/api/v1/user/repos"));
}

test "gt repo migration validates sources and withholds credentials on errors and dry runs" {
    const path = "/api/v1/repos/migrate";
    const source = "https://source.example/a/test.git";
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = path, .status = 400, .body = "{\"message\":\"echoed input\"}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "repo", "migrate", "https://u:pw@example.org/r" });
    try gt.run(&h, 2, &.{ "repo", "migrate", source, "--mirror", "--issues" });
    try gt.run(&h, 2, &.{ "repo", "migrate", source, "--timeout", "-1s" });
    try gt.run(&h, 0, &.{ "repo", "migrate", source, "--auth-token", "echoed input", "--dry-run", "--json", "name" });
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "echoed input") == null);
    try std.testing.expect(std.mem.indexOf(u8, h.stdout(), "[REDACTED]") != null);
    try std.testing.expectEqual(0, h.mock.count(.POST, path));
    try gt.run(&h, 1, &.{ "repo", "migrate", source, "--auth-token", "echoed input" });
    try std.testing.expect(std.mem.indexOf(u8, h.stderr(), "echoed input") == null);
    try std.testing.expectEqual(1, h.mock.count(.POST, path));
}

test "gt repo edit cannot replace an omitted topic list" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = repo, .body = "{}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "repo", "edit", "--description", "about", "--add-topic", "zig" });
    try std.testing.expectEqual(0, h.mock.count(.PATCH, repo));
    try std.testing.expectEqual(0, h.mock.count(.PUT, repo ++ "/topics"));
}

test "gt clone rejects a URL rewritten by the current Git configuration" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    const base_url = try h.base();
    try h.git(&.{ "-C", "work", "config", "url.https://elsewhere.invalid/.insteadOf", base_url });
    const check = @import("../git.zig").checkRewrites;
    try std.testing.expectError(error.Reported, check(&h.ctx, try std.mem.concat(h.ctx.alloc, u8, &.{ base_url, "/o/r.git" })));
    try check(&h.ctx, "https://other.invalid/o/r.git");
}
