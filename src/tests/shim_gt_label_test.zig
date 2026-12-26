const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const labels = "/api/v1/repos/o/r/labels";
const entry = "{\"id\":12,\"name\":\"kind/ui\",\"color\":\"#abcdef\",\"is_archived\":true,\"exclusive\":true,\"description\":\"a;b\"}";
const entries = "[" ++ entry ++ "]";
const row = "#abcdef kind/ui ;a;b ;exclusive,archived\n";

test "gt label export round trips archived scoped labels and refuses to replace a file" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = labels, .body = entries },
        .{ .path = "/api/v1/orgs/acme/labels", .body = "[]" },
        .{ .path = "/api/v1/orgs/acme/labels", .method = .POST, .body = entry },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "label", "export" });
    try std.testing.expectEqualStrings(row, h.stdout());
    try gt.run(&h, 0, &.{ "label", "export", "-O", "labels.txt" });
    try gt.run(&h, 1, &.{ "label", "export", "-O", "labels.txt" });
    try gt.run(&h, 0, &.{ "label", "import", "labels.txt", "--org", "acme", "--json", "id,name" });
    try std.testing.expectEqualStrings("[{\"id\":12,\"name\":\"kind/ui\"}]\n", h.stdout());
    try std.testing.expectEqualStrings("{\"name\":\"kind/ui\",\"color\":\"abcdef\",\"description\":\"a;b\",\"exclusive\":true,\"is_archived\":true}", h.mock.lastBody(.POST, "/api/v1/orgs/acme/labels").?);
    try gt.run(&h, 0, &.{ "label", "clone", "o/r", "--org", "acme", "--json", "name" });
    try std.testing.expectEqualStrings("[{\"name\":\"kind/ui\"}]\n", h.stdout());
}

test "gt label changes validate all rows and delete targets before writing" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = labels, .body = entries },
        .{ .path = labels ++ "/12", .method = .PATCH, .body = entry },
        .{ .path = labels ++ "/12", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    h.ctx.stdin_data = "#abcdef first\n#ghij second\n";
    try gt.run(&h, 2, &.{ "label", "import", "-" });
    try std.testing.expectEqual(0, h.mock.count(.POST, labels));
    try gt.run(&h, 1, &.{ "label", "create", "KIND/UI" });
    try gt.run(&h, 0, &.{ "label", "create", "KIND/UI", "--force", "--description", "changed" });
    try std.testing.expectEqualStrings("{\"description\":\"changed\",\"is_archived\":true}", h.mock.lastBody(.PATCH, labels ++ "/12").?);
    try gt.run(&h, 0, &.{ "label", "edit", "12", "--archived=false" });
    try std.testing.expectEqualStrings("{\"is_archived\":false}", h.mock.lastBody(.PATCH, labels ++ "/12").?);
    try gt.run(&h, 1, &.{ "label", "delete", "12", "unknown", "-y" });
    try gt.run(&h, 2, &.{ "label", "delete", "12", "kind/ui", "-y" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, labels ++ "/12"));
    try gt.run(&h, 0, &.{ "label", "delete", "12", "-y" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, labels ++ "/12"));
}
