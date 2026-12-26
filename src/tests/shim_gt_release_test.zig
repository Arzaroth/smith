const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");

const repo = "/api/v1/repos/o/r";
const releases = repo ++ "/releases";
const one =
    \\{"id":7,"tag_name":"v1","name":"One","body":"b","draft":false,"prerelease":false,"target_commitish":"main","html_url":"http://x/v1","assets":[{"id":3,"name":"a.txt","uuid":"u-3","size":1},{"id":4,"name":"b.bin","uuid":"u-4","size":2}]}
;
const draft =
    \\{"id":8,"tag_name":"v2","name":"Two","draft":true,"target_commitish":"main"}
;

test "release create titles the release by its tag, uploads files and prints its URL" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = releases, .status = 201, .body = "{\"id\":9,\"tag_name\":\"v3\",\"html_url\":\"http://x/v3\",\"assets\":[]}" },
        .{ .method = .POST, .path = releases ++ "/9/assets", .query = "name=ok", .status = 201, .body = "{\"id\":1,\"name\":\"ok\"}" },
        .{ .method = .POST, .path = releases ++ "/9/assets", .query = "name=bad", .status = 500 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "ok", .data = "1" });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "bad", .data = "1" });
    try gt.run(&h, 0, &.{ "release", "create", "v3", "ok" });
    try std.testing.expectEqualStrings("http://x/v3\n", h.stdout());
    try std.testing.expectEqualStrings("{\"tag_name\":\"v3\",\"name\":\"v3\",\"draft\":false,\"prerelease\":false}", h.mock.lastBody(.POST, releases).?);
    try gt.run(&h, 1, &.{ "release", "create", "v3", "bad", "--asset", "ok", "--json", "tag,assets" });
    try h.expectOut("\"name\":\"ok\"");
    try h.expectErr("bad was not uploaded");
    const before = h.mock.requests.items.len;
    try gt.run(&h, 1, &.{ "release", "create", "v3", "missing" });
    try gt.run(&h, 2, &.{ "release", "create", "v3", "--latest" });
    try h.expectErr("newest stable release");
    try gt.run(&h, 2, &.{ "release", "create" });
    try std.testing.expectEqual(before, h.mock.requests.items.len);
}

test "in a clone, release create does not let the server tag another commit" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repo, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = repo ++ "/branches/main", .body = "{\"commit\":{\"id\":\"ffff\"}}" },
    }, .{});
    defer h.deinit();
    try h.clone("c", "o", "r");
    try gt.setUp(&h);
    try gt.run(&h, 1, &.{ "release", "create", "v3" });
    try h.expectErr("not at HEAD");
    try h.git(&.{ "-C", "c", "tag", "v3" });
    try gt.run(&h, 1, &.{ "release", "create", "v3" });
    try h.expectErr("push it first: git push origin v3");
    try std.testing.expectEqual(0, h.mock.count(.POST, releases));
}

test "release edit keeps a published release at its commit" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = releases ++ "/tags/v1", .body = one },
        .{ .path = repo ++ "/tags/v1", .body = "{\"commit\":{\"sha\":\"abcd\"}}" },
        .{ .path = repo ++ "/commits", .query = "sha=", .body = "[]" },
        .{ .method = .PATCH, .path = releases ++ "/7", .body = one },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "release", "edit", "v1", "--tag", "v1.0" });
    try std.testing.expectEqualStrings("{\"tag_name\":\"v1.0\",\"target_commitish\":\"abcd\"}", h.mock.lastBody(.PATCH, releases ++ "/7").?);
    try gt.run(&h, 1, &.{ "release", "edit", "v1", "--target", "other" });
    try h.expectErr("cannot move it");
    try gt.run(&h, 2, &.{ "release", "edit", "v1" });
    try gt.run(&h, 2, &.{ "release", "edit", "v1", "--notes", "" });
    try gt.run(&h, 2, &.{ "release", "edit", "v1", "--draft", "false" });
}

test "release publish and delete" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = releases ++ "/tags/v1", .body = one },
        .{ .path = releases ++ "/tags/v2", .body = draft },
        .{ .method = .PATCH, .path = releases ++ "/8", .body = one },
        .{ .method = .DELETE, .path = releases ++ "/7", .status = 204 },
        .{ .method = .DELETE, .path = repo ++ "/tags/v1", .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "release", "publish", "v1", "v2" });
    try h.expectErr("already published");
    try std.testing.expectEqualStrings("{\"draft\":false}", h.mock.lastBody(.PATCH, releases ++ "/8").?);
    try gt.run(&h, 2, &.{ "release", "delete", "v1" });
    try gt.run(&h, 0, &.{ "release", "delete", "v1", "--delete-tag", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, repo ++ "/tags/v1"));
}

test "assets are found by ID or name, replaced after their upload, and renamed" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = releases ++ "/tags/v1", .body = one },
        .{ .method = .POST, .path = releases ++ "/7/assets", .status = 201, .body = "{\"id\":5,\"name\":\"a.txt\"}" },
        .{ .method = .DELETE, .path = releases ++ "/7/assets/3", .status = 204 },
        .{ .method = .PATCH, .path = releases ++ "/7/assets/4", .body = "{\"id\":4,\"name\":\"c\"}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a.txt", .data = "1" });
    try gt.run(&h, 1, &.{ "release", "upload", "v1", "a.txt" });
    try std.testing.expectEqual(0, h.mock.count(.POST, releases ++ "/7/assets"));
    try gt.run(&h, 0, &.{ "release", "upload", "v1", "a.txt", "--clobber" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, releases ++ "/7/assets/3"));
    try gt.run(&h, 0, &.{ "release", "asset", "edit", "v1", "4", "--name", "c" });
    try gt.run(&h, 1, &.{ "release", "asset", "edit", "v1", "4", "--name", "a.txt" });
    try gt.run(&h, 2, &.{ "release", "asset", "edit", "v1", "4", "--name", "../x" });
    try gt.run(&h, 1, &.{ "release", "delete-asset", "v1", "3", "--yes" });
    try gt.run(&h, 1, &.{ "release", "delete-asset", "v1", "a.txt ", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, releases ++ "/7/assets/3"));
    try gt.run(&h, 0, &.{ "release", "asset", "delete", "v1", "3", "--yes" });
    try gt.run(&h, 0, &.{ "release", "asset", "list", "v1", "--limit", "1", "--page", "2", "--json", "name" });
    try std.testing.expectEqualStrings("[{\"name\":\"b.bin\"}]\n", h.stdout());
}

test "release download saves what was picked, where --cwd does not reach" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = releases ++ "/tags/v1", .body = one },
        .{ .path = releases ++ "/latest", .body = one },
        .{ .path = "/attachments/u-3", .body = "A", .content_type = "text/plain" },
        .{ .path = "/attachments/u-4", .body = "BB", .content_type = "text/plain" },
        .{ .path = repo ++ "/archive/refs/tags/v1.tar.gz", .body = "tar", .content_type = "application/gzip" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.tmp.dir.createDirPath(std.testing.io, "elsewhere");
    try gt.run(&h, 0, &.{ "release", "download", "v1", "a.txt", "--output", "-" });
    try std.testing.expectEqualStrings("A", h.stdout());
    try gt.run(&h, 0, &.{ "release", "download", "--pattern", "*.b[a-z]n", "--dir", "out" });
    try h.tmp.dir.access(std.testing.io, "out/b.bin", .{});
    try std.testing.expectError(error.FileNotFound, h.tmp.dir.access(std.testing.io, "out/a.txt", .{}));
    try gt.run(&h, 2, &.{ "release", "download", "v1", "--dir", "out" });
    try gt.run(&h, 0, &.{ "release", "download", "v1", "--dir", "out", "--skip-existing" });
    try h.expectErr("skipped b.bin");
    try gt.run(&h, 0, &.{ "release", "download", "v1", "--archive", "tar.gz" });
    try h.tmp.dir.access(std.testing.io, "r-v1.tar.gz", .{});
    try gt.run(&h, 2, &.{ "release", "download", "v1", "--output", "one" });
    try gt.run(&h, 2, &.{ "release", "download", "v1", "--pattern", "[" });
    try gt.run(&h, 1, &.{ "release", "download", "v1", "--pattern", "*.zip" });
    try gt.run(&h, 0, &.{ "--cwd", try h.path("elsewhere"), "release", "download", "v1", "a.txt", "--output", "here" });
    try h.tmp.dir.access(std.testing.io, "here", .{});
}

test "release create pins the verified HEAD when the tag is absent" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.clone("c", "o", "r");
    try gt.setUp(&h);
    const sha = (try @import("../shim/gt_code.zig").localCommit(&h.ctx, "HEAD")).?;
    try @import("actions_test.zig").setRoutes(&h, &.{
        .{ .path = repo, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = repo ++ "/branches/main", .status = 404, .times = 1 },
        .{ .path = repo ++ "/branches/main", .body = try std.fmt.allocPrint(h.ctx.alloc, "{{\"commit\":{{\"id\":\"{s}\"}}}}", .{sha}) },
        .{ .method = .POST, .path = releases, .status = 201, .body = one },
    });
    try gt.run(&h, 1, &.{ "release", "create", "v1" });
    try std.testing.expectEqual(0, h.mock.count(.POST, releases));
    try gt.run(&h, 0, &.{ "release", "create", "v1" });
    const body = try std.json.parseFromSliceLeaky(std.json.Value, h.ctx.alloc, h.mock.lastBody(.POST, releases).?, .{});
    try std.testing.expectEqualStrings(sha, body.object.get("target_commitish").?.string);
}
