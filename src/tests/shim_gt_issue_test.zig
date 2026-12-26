const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const Mock = @import("../testing/Mock.zig");
const gt = @import("shim_gt.zig");

const one = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"open\",\"pull_request\":null}";
const issue = "/api/v1/repos/o/r/issues/1";

test "gt issue close goes on past an issue that fails and exits with its code" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .method = .PATCH, .path = issue, .body = "{\"id\":9,\"number\":1,\"title\":\"One\",\"state\":\"closed\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "issue", "close", "7", "1", "--json", "number,state" });
    try std.testing.expectEqualStrings("[{\"number\":1,\"state\":\"closed\"}]\n", h.stdout());
    try h.expectErr("#7: failed");
    try gt.run(&h, 0, &.{ "issue", "close", "o/r#1", "--json", "state" });
    try std.testing.expectEqualStrings("{\"state\":\"closed\"}\n", h.stdout());
}

test "gt issue close takes its comment back when the change fails" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4,\"html_url\":\"u\"}" },
        .{ .method = .PATCH, .path = issue, .status = 403, .body = "{\"message\":\"no\"}" },
        .{ .method = .DELETE, .path = "/api/v1/repos/o/r/issues/comments/4", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "issue", "close", "1", "-c", "Done" });
    try std.testing.expectEqualStrings("{\"body\":\"Done\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try std.testing.expectEqual(1, h.mock.count(.DELETE, "/api/v1/repos/o/r/issues/comments/4"));
}

test "gt refuses selections that repeat or span repositories before any request" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "issue", "close", "1", "#1" },
        &.{ "issue", "close", "a/b#1", "o/r#2" },
        &.{ "issue", "close", "a/b#1", "2" },
        &.{ "issue", "close", "one" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
}

test "gt --dry-run reads, reports the writes and sends none" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue, .body = one }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "close", "1", "--dry-run", "--json", "number" });
    try std.testing.expectEqualStrings(try std.fmt.allocPrint(h.ctx.alloc, "{{\"dry_run\":true,\"requests\":[{{\"body\":{{\"state\":\"closed\"}},\"method\":\"PATCH\",\"url\":\"{s}{s}\"}}]}}\n", .{ try h.base(), issue }), h.stdout());
    try std.testing.expectEqual(1, h.mock.requests.items.len);
}

test "gt --sudo acts as another user" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = issue, .body = one }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "reopen", "1", "--sudo", "bob" });
    try std.testing.expectEqualStrings("bob", h.mock.requests.items[0].header("sudo").?);
    try h.expectErr("Issue o/r#1 (One) is already open");
}

const repository = "/api/v1/repos/o/r";
const labels = "[{\"id\":2,\"name\":\"bug\"},{\"id\":3,\"name\":\"ui\"}]";
const label_routes = [_]Mock.Route{
    .{ .path = repository ++ "/labels", .body = labels },
    .{ .path = "/api/v1/orgs/o/labels", .status = 404, .body = "{}" },
};

test "gt issue create sends what the flags name and prints the URL" {
    var h: Harness = undefined;
    try h.init(&(label_routes ++ [_]Mock.Route{
        .{ .path = repository ++ "/milestones", .body = "[{\"id\":4,\"title\":\"v1\"}]" },
        .{ .path = issue, .body = one },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":8,\"title\":\"New\",\"html_url\":\"https://h/o/r/issues/8\",\"labels\":[{\"id\":2}],\"milestone\":{\"id\":4},\"assignees\":[{\"login\":\"bob\"}],\"pull_request\":null}" },
        .{ .method = .POST, .path = repository ++ "/issues/8/dependencies", .status = 201, .body = one },
    }), .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "create", "-t", "New", "-b", "Text", "-l", "BUG", "-m", "V1", "-a", "bob", "--blocked-by", "#1" });
    try std.testing.expectEqualStrings("https://h/o/r/issues/8\n", h.stdout());
    try std.testing.expectEqualStrings("{\"title\":\"New\",\"body\":\"Text\",\"assignees\":[\"bob\"],\"milestone\":4,\"labels\":[2]}", h.mock.lastBody(.POST, repository ++ "/issues").?);
    try std.testing.expectEqualStrings("{\"index\":1,\"owner\":\"o\",\"repo\":\"r\"}", h.mock.lastBody(.POST, repository ++ "/issues/8/dependencies").?);
}

test "gt issue create fails when the server left something out, though the issue is there" {
    var h: Harness = undefined;
    try h.init(&(label_routes ++ [_]Mock.Route{
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":8,\"title\":\"New\",\"html_url\":\"u\",\"labels\":[],\"pull_request\":null}" },
    }), .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "issue", "create", "-t", "New", "-l", "bug" });
    try std.testing.expectEqualStrings("u\n", h.stdout());
    try h.expectErr("saved without the labels");
}

test "gt issue create and edit refuse mistakes before any write" {
    var h: Harness = undefined;
    try h.init(&label_routes, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const []const u8{
        &.{ "issue", "create", "-b", "x" },
        &.{ "issue", "create", "-t", " " },
        &.{ "issue", "create", "-t", "x", "-l", "," },
        &.{ "issue", "create", "-t", "x", "--deadline", "soon" },
        &.{ "issue", "create", "-t", "x", "--web", "-l", "bug" },
        &.{ "issue", "create", "-t", "x", "--blocked-by", "1", "--blocking", "1" },
        &.{ "issue", "edit", "1" },
        &.{ "issue", "edit", "1", "--milestone", "v1", "--remove-milestone" },
        &.{ "issue", "edit", "1", "--set-labels", "bug", "--add-label", "ui" },
        &.{ "issue", "edit", "1", "--add-assignee", "bob", "--remove-assignee", "Bob" },
        &.{ "issue", "edit", "1", "--add-blocking", "1" },
        &.{ "issue", "edit", "1", "2", "--editor" },
    }) |argv| try gt.run(&h, 2, argv);
    try std.testing.expectEqual(0, h.mock.requests.items.len);
    try gt.run(&h, 1, &.{ "issue", "create", "-t", "x", "--project", "Board" });
    try h.expectErr("project assignment is unavailable");
    try gt.run(&h, 1, &.{ "issue", "create", "-t", "x", "-l", "nope" });
    try h.expectErr("label \"nope\" was not found");
}

test "gt issue edit changes labels, assignees and dependencies next to the fields" {
    var h: Harness = undefined;
    try h.init(&(label_routes ++ [_]Mock.Route{
        .{ .path = issue, .body = "{\"number\":1,\"title\":\"One\",\"assignees\":[{\"login\":\"amy\"},{\"login\":\"bob\"}],\"labels\":[{\"id\":2}],\"pull_request\":null}" },
        .{ .method = .PATCH, .path = issue, .status = 201, .body = one },
        .{ .method = .POST, .path = issue ++ "/labels", .body = "[]" },
        .{ .method = .DELETE, .path = issue ++ "/labels/3", .status = 204 },
        .{ .method = .DELETE, .path = issue ++ "/blocks", .status = 200, .body = one },
    }), .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "issue", "edit", "1", "-t", "Two", "--add-label", "bug", "--remove-label", "ui", "--add-assignee", "bob", "--remove-assignee", "Carl", "--remove-blocking", "a/b#5", "--json", "number" });
    try std.testing.expectEqualStrings("{\"number\":1}\n", h.stdout());
    try std.testing.expectEqualStrings("{\"title\":\"Two\",\"assignees\":[\"amy\",\"bob\"]}", h.mock.lastBody(.PATCH, issue).?);
    try std.testing.expectEqualStrings("{\"labels\":[2]}", h.mock.lastBody(.POST, issue ++ "/labels").?);
    try std.testing.expectEqual(1, h.mock.count(.DELETE, issue ++ "/labels/3"));
    try std.testing.expectEqualStrings("{\"index\":5,\"owner\":\"a\",\"repo\":\"b\"}", h.mock.lastBody(.DELETE, issue ++ "/blocks").?);
}

test "gt issue delete asks first and leaves pull requests alone" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .path = repository ++ "/issues/2", .body = "{\"number\":2,\"title\":\"PR\",\"pull_request\":{}}" },
        .{ .method = .DELETE, .path = issue, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "issue", "delete", "1" });
    try gt.run(&h, 1, &.{ "issue", "delete", "1", "2", "--yes" });
    try h.expectErr("gt pr delete 2");
    try std.testing.expectEqual(0, h.mock.count(.DELETE, issue));
    try gt.run(&h, 0, &.{ "issue", "delete", "1", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, issue));
}

test "gt issue deadlines accept Unix timestamps up to nanoseconds" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const tool = @import("../shim/Tool.zig").byName("gt").?;
    const common = @import("../shim/gt_common.zig");
    for ([_][]const u8{ "1775000000", "1775000000000", "1775000000000000", "1775000000000000000" }) |value| {
        const inv = try @import("../shim/surface.zig").parse(h.ctx.alloc, tool.grammar, &.{ "issue", "create", "--deadline", value }, h.ctx.err);
        try std.testing.expectEqualStrings("2026-03-31T23:59:59Z", (try common.deadline(&h.ctx, &inv)).?);
    }
    const inv = try @import("../shim/surface.zig").parse(h.ctx.alloc, tool.grammar, &.{ "issue", "create", "--deadline", "999999999999" }, h.ctx.err);
    try std.testing.expectError(error.Usage, common.deadline(&h.ctx, &inv));
}

test "gt issue and pr edit refuse conflicting names after resolving the account and label scope" {
    var h: Harness = undefined;
    try h.init(&label_routes, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const u8{ "issue", "pr" }) |kind| {
        try gt.run(&h, 2, &.{ kind, "edit", "1", "--add-assignee", "@me", "--remove-assignee", "ME" });
        try gt.run(&h, 2, &.{ kind, "edit", "1", "--add-label", "repo:bug", "--remove-label", "bug" });
    }
    try gt.run(&h, 2, &.{ "pr", "edit", "1", "--add-reviewer", "@me", "--remove-reviewer", "me" });
    try gt.run(&h, 2, &.{ "pr", "edit", "1", "--add-reviewer", "@me,me" });
    for (h.mock.requests.items) |req| try std.testing.expect(req.method == .GET);
}

test "gt issue and pr edits abort when shared labels cannot be checked" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repository ++ "/labels", .body = labels },
        .{ .path = "/api/v1/orgs/o/labels", .status = 500, .body = "{\"message\":\"shared labels unavailable\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for ([_][]const u8{ "issue", "pr" }) |kind| {
        try gt.run(&h, 1, &.{ kind, "edit", "1", "--remove-label", "bug" });
        try h.expectErr("shared labels unavailable");
        try gt.run(&h, 1, &.{ kind, "edit", "1", "--remove-label", "repo:absent" });
        try h.expectErr("not found");
    }
    try std.testing.expectEqual(2, h.mock.count(.GET, "/api/v1/orgs/o/labels"));
    for (h.mock.requests.items) |req| try std.testing.expect(req.method == .GET);
}

test "gt issue create requires a positive issue number before adding dependencies and checks the requested day" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = one },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":-1}", .times = 1 },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{}", .times = 1 },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":8,\"due_date\":\"2026-04-06T23:59:59Z\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    for (0..2) |_| {
        try gt.run(&h, 1, &.{ "issue", "create", "-t", "New", "--blocked-by", "1" });
        try h.expectErr("valid issue number");
    }
    try std.testing.expectEqual(0, h.mock.count(.POST, repository ++ "/issues/0/dependencies"));
    try gt.run(&h, 1, &.{ "issue", "create", "-t", "New", "--deadline", "2026-04-07" });
    try h.expectErr("saved without the due date");
}
