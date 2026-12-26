const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const git = @import("../git.zig");
const testing = std.testing;
const glab = [_][]const u8{ "--mode", "glab", "stack" };

fn put(h: *Harness, name: []const u8, data: []const u8) !void {
    try h.tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = data });
}
fn branch(h: *Harness, expected: []const u8) !void {
    try testing.expectEqualStrings(expected, try git.currentBranch(&h.ctx) orelse return error.Detached);
}
fn start(h: *Harness) !void {
    try h.clone("work", "o", "r");
    try h.expectRun(0, &.{ "stack", "create", "demo" });
    try put(h, "work/a", "first\n");
    try h.expectRun(0, &(glab ++ [_][]const u8{ "save", "-m", "first", "a" }));
}
test "glab and gh operate on one native stack and preserve user branches" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/b", "second\n");
    try h.expectRun(0, &.{ "--mode", "gh", "stack", "save", "--description", "second", "b" });
    try h.expectRun(0, &(glab ++ [_][]const u8{"prev"}));
    try branch(&h, "smith/demo/1");
    try put(&h, "work/a", "changed\n");
    try h.expectRun(0, &.{ "stack", "amend", "-a", "-m", "amended" });
    try h.expectRun(0, &(glab ++ [_][]const u8{ "sync", "--skip-push" }));
    try h.expectRun(0, &.{ "stack", "next" });
    try h.git(&.{ "-C", "work", "merge-base", "--is-ancestor", "smith/demo/1", "HEAD" });
    try h.expectRun(1, &.{ "stack", "reorder", "smith/demo/1", "smith/demo/1" });
    try h.expectRun(0, &(glab ++ [_][]const u8{ "reorder", "smith/demo/2", "smith/demo/1" }));
    try h.expectRun(0, &.{ "stack", "first" });
    try branch(&h, "smith/demo/2");
    try testing.expect(try git.capture(&h.ctx, &.{ "show", "HEAD:a" }) == null);
    try h.expectRun(0, &(glab ++ [_][]const u8{"last"}));
    try branch(&h, "smith/demo/1");
    try h.expectRun(0, &.{ "stack", "list" });
    try h.expectOut("* 2 smith/demo/1");
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    h.ctx.stdin_data = "1\n";
    try h.expectRun(0, &(glab ++ [_][]const u8{"move"}));
    try branch(&h, "smith/demo/2");
    h.ctx.stdin_tty = false;
    h.ctx.stdout_tty = false;
    try h.expectRun(0, &.{ "stack", "switch", "demo" });
    try h.expectRun(0, &(glab ++ [_][]const u8{ "infer", "--all", "--name", "rebuilt", "main..HEAD" }));
    try branch(&h, "smith/rebuilt/2");
    try h.expectRun(1, &.{ "stack", "delete", "rebuilt" });
    try h.expectRun(0, &.{ "stack", "delete", "rebuilt", "--yes" });
    try h.git(&.{ "-C", "work", "show-ref", "--verify", "refs/heads/smith/rebuilt/2" });
    try h.expectRun(0, &(glab ++ [_][]const u8{ "switch", "demo" }));
    try branch(&h, "smith/demo/1");
    try testing.expectEqual(0, h.mock.requests.items.len);
}
test "glab stack replay conflicts leave refs untouched until continue and support abort" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/a", "second\n");
    try h.expectRun(0, &.{ "stack", "save", "-a", "-m", "second" });
    const original = try git.capture(&h.ctx, &.{ "rev-parse", "HEAD" });
    try h.expectRun(0, &.{ "stack", "prev" });
    try put(&h, "work/a", "new\n");
    try h.expectRun(0, &.{ "stack", "amend", "-a" });
    const sync = [_][]const u8{ "stack", "sync", "--skip-push" };
    try h.expectRun(1, &sync);
    try h.expectErr("--continue");
    try h.expectRun(1, &.{ "stack", "delete", "demo", "-y" });
    try h.expectRun(0, &(glab ++ [_][]const u8{ "reorder", "--abort" }));
    try branch(&h, "smith/demo/1");
    try testing.expectEqualStrings(original.?, (try git.capture(&h.ctx, &.{ "rev-parse", "smith/demo/2" })).?);
    try h.expectRun(1, &sync);
    try put(&h, "work/a", "resolved\n");
    try h.git(&.{ "-C", "work", "add", "a" });
    try h.expectRun(0, &.{ "stack", "reorder", "--continue" });
    try branch(&h, "smith/demo/1");
    try testing.expectEqualStrings("resolved", (try git.capture(&h.ctx, &.{ "show", "smith/demo/2:a" })).?);
    try h.git(&.{ "-C", "work", "merge-base", "--is-ancestor", "smith/demo/1", "smith/demo/2" });
}
test "glab stack refuses an unrelated push destination before writing" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try h.git(&.{ "-C", "work", "remote", "set-url", "--push", "origin", "git@127.0.0.1:archive/o/r.git" });
    try h.expectRun(1, &(glab ++ [_][]const u8{"sync"}));
    try h.expectErr("remote does not match");
    try h.git(&.{ "-C", "work", "remote", "set-url", "--push", "origin", "https://other.invalid/o/r" });
    try h.expectRun(1, &(glab ++ [_][]const u8{"sync"}));
    try h.expectErr("remote does not match");
    try testing.expectEqual(0, h.mock.requests.items.len);
}
