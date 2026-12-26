const std = @import("std");
const gt = @import("shim_gt.zig");
const Harness = @import("../testing/Harness.zig");
const base = "/api/v1/packages/o";
const file = base ++ "/generic/demo/1/files";
const upload = "/api/packages/o/generic/demo/1/test.txt";

test "gt package upload checks every file before sending bytes and shares smith's registry" {
    var h: Harness = undefined;
    try h.init(&.{ .{ .path = file, .status = 404 }, .{ .method = .PUT, .path = upload, .status = 201 } }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "test.txt", .data = "abc" });
    const path = try h.path("test.txt");
    try gt.run(&h, 2, &.{ "package", "upload", "demo", "1", path, path });
    try gt.run(&h, 1, &.{ "package", "upload", "demo", "1", path, try h.path("absent") });
    try gt.run(&h, 0, &.{ "package", "upload", "demo", "1", path, "--dry-run" });
    try std.testing.expectEqual(0, h.mock.count(.PUT, upload));
    try gt.run(&h, 0, &.{ "package", "upload", "demo", "1", path });
    try std.testing.expectEqualStrings("abc", h.mock.lastBody(.PUT, upload).?);
    try std.testing.expectEqual(0, h.run(&.{ "package", "upload", "demo", "1", path, "--owner", "o" }));
    try std.testing.expectEqual(2, h.mock.count(.PUT, upload));
}

test "gt package version selection filters exact names and keeps file metadata" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = base, .body = "[{\"name\":\"demo-tools\",\"type\":\"generic\",\"version\":\"9\"},{\"name\":\"demo\",\"type\":\"generic\",\"version\":\"2\",\"created_at\":\"2026-10-25T01:50:00+02:00\"},{\"name\":\"demo\",\"type\":\"generic\",\"version\":\"1\",\"created_at\":\"2026-10-25T01:10:00+01:00\"}]" },
        .{ .path = file, .body = "[{\"name\":\"test.txt\",\"Size\":3}]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "package", "versions", "generic", "demo", "--json", "version" });
    try std.testing.expectEqualStrings("[{\"version\":\"2\"},{\"version\":\"1\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "package", "view", "generic", "demo", "--json", "files" });
    try std.testing.expectEqualStrings("{\"files\":[{\"id\":0,\"name\":\"test.txt\",\"properties\":{},\"sha256\":\"\",\"size\":3}]}\n", h.stdout());
    try gt.run(&h, 2, &.{ "package", "delete", "generic", "demo" });
    try gt.run(&h, 2, &.{ "package", "delete", "generic", "demo", "1", "--all", "--yes" });
    try gt.run(&h, 2, &.{ "package", "link", "generic", "demo", "other/project" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, base ++ "/generic/demo/1"));
}

test "native package resolves the effective owner when a token overrides the saved login" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"second\"}" },
        .{ .path = "/api/v1/packages/second", .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.env.put("SMITH_TOKEN", "override");
    try h.expectRun(0, &.{ "package", "list" });
    try std.testing.expectEqual(1, h.mock.count(.GET, "/api/v1/packages/second"));
}
