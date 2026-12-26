const std = @import("std");
const Harness = @import("../testing/Harness.zig");

const commit =
    \\{"sha":"0123456789abcdef","html_url":"http://x/commit/0","author":null,"commit":{"message":"Add x\n\nWhy.\n","author":{"name":"Ann","email":"a@x","date":"2026-01-02T03:04:05Z"}},"stats":{"additions":3,"deletions":1},"files":[{"filename":"x","status":"added"}]}
;

test "commit list and view" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/commits", .query = "sha=dev&path=src%2Fx", .body = "[" ++ commit ++ "]" },
        .{ .path = "/api/v1/repos/o/r/git/commits/dev", .body = commit },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "commit", "list", "dev", "--path", "src/x", "-R", "o/r" });
    try std.testing.expectEqualStrings("0123456789\tAdd x\tAnn\t2026-01-02T03:04:05Z\n", h.stdout());
    try h.expectRun(0, &.{ "commit", "view", "dev", "-R", "o/r" });
    try h.expectOut("Why.\n\n3 additions, 1 deletions\nadded\tx\n");
    try h.expectRun(0, &.{ "commit", "view", "dev", "-R", "o/r", "--json" });
    try h.expectOut("html_url");
}

test "commit status exits as the checks came out" {
    inline for (.{ .{ "success", 0 }, .{ "pending", 8 }, .{ "failure", 1 } }) |case| {
        var h: Harness = undefined;
        try h.init(&.{
            .{ .path = "/api/v1/repos/o/r/git/commits/dev", .body = commit },
            .{ .path = "/api/v1/repos/o/r/commits/0123456789abcdef/status", .body = "{\"state\":\"x\",\"sha\":\"0\",\"statuses\":[{\"context\":\"ci\",\"status\":\"" ++ case[0] ++ "\"}]}" },
        }, .{});
        defer h.deinit();
        try h.expectRun(case[1], &.{ "commit", "status", "dev", "-R", "o/r" });
        try std.testing.expectEqualStrings("ci\t" ++ case[0] ++ "\t\t\n", h.stdout());
    }
}

test "commit status reports failures on later pages and includes every context in JSON" {
    const path = "/api/v1/repos/o/r/commits/0123456789abcdef/status";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/o/r/git/commits/dev", .body = commit },
        .{ .path = path, .query = "page=2", .body = "{\"state\":\"failure\",\"sha\":\"0\",\"total_count\":2,\"statuses\":[{\"context\":\"deploy\",\"status\":\"failure\"}]}" },
        .{ .path = path, .body = "{\"state\":\"failure\",\"sha\":\"0\",\"total_count\":2,\"statuses\":[{\"context\":\"build\",\"status\":\"success\"}]}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "commit", "status", "dev", "-R", "o/r", "--json" });
    try h.expectOut("deploy");
    try h.expectOut("build");
}

test "commit status fails closed on repeated or extra contexts across pages" {
    const path = "/api/v1/repos/o/r/commits/0123456789abcdef/status";
    const prefix = "{\"state\":\"success\",\"sha\":\"0\",\"total_count\":2,\"statuses\":[";
    const first = "{\"context\":\"build\",\"status\":\"success\"}";
    const second = "{\"context\":\"test\",\"status\":\"success\"}";
    const extra = "{\"context\":\"deploy\",\"status\":\"success\"}";
    inline for (.{ first, second ++ "," ++ extra }) |last| {
        var h: Harness = undefined;
        try h.init(&.{
            .{ .path = "/api/v1/repos/o/r/git/commits/dev", .body = commit },
            .{ .path = path, .query = "page=2", .body = prefix ++ last ++ "]}" },
            .{ .path = path, .body = prefix ++ first ++ "]}" },
        }, .{});
        defer h.deinit();
        try h.expectRun(1, &.{ "commit", "status", "dev", "-R", "o/r", "--json" });
        try h.expectErr("contexts changed");
        try std.testing.expectEqualStrings("", h.stdout());
    }
}
