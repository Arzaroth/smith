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

const stack = @import("../cmd/stack.zig");
const reorder = [_][]const u8{ "stack", "reorder", "smith/demo/2", "smith/demo/1" };
const resume_stack = [_][]const u8{ "stack", "reorder", "--continue" };
const abort_stack = [_][]const u8{ "stack", "reorder", "--abort" };

test "stack rejects merge-only changes before replay" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/b", "second");
    try h.expectRun(0, &.{ "stack", "save", "-m", "second", "b" });
    try h.git(&.{ "-C", "work", "switch", "-c", "side" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "side" });
    try h.git(&.{ "-C", "work", "switch", "smith/demo/2" });
    try h.git(&.{ "-C", "work", "merge", "--no-ff", "--no-commit", "side" });
    try put(&h, "work/b", "only in merge");
    try h.git(&.{ "-C", "work", "commit", "-am", "merge" });
    try h.expectRun(1, &reorder);
    try h.expectErr("merge commits");
    try branch(&h, "smith/demo/2");
    try testing.expectEqualStrings("only in merge", try stack.capture(&h.ctx, &.{ "show", "HEAD:b" }));
}

test "stack recovery rejects unrelated rebase state and detached descendants" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/a", "second");
    try h.expectRun(0, &.{ "stack", "save", "-m", "second", "a" });
    try h.expectRun(1, &reorder);
    try put(&h, "work/.git/rebase-merge/smith-step", "another");
    try h.expectRun(1, &resume_stack);
    try h.expectErr("another rebase");
    try h.expectRun(1, &abort_stack);
    try h.git(&.{ "-C", "work", "rebase", "--abort" });
    try h.git(&.{ "-C", "work", "switch", "--detach", "main" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "unrelated" });
    try h.expectRun(1, &resume_stack);
    try h.expectErr("no active rebase");
    try h.expectRun(0, &abort_stack);
    try branch(&h, "smith/demo/2");
}

test "stack recovery adopts a committed ref transaction and refuses a false abort" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/b", "second");
    try h.expectRun(0, &.{ "stack", "save", "-m", "second", "b" });
    var before = try readState(&h);
    const old = try h.ctx.alloc.alloc([]const u8, 2);
    for (reorder[2..], old) |name, *sha| sha.* = try stack.branchTip(&h.ctx, name);
    try h.expectRun(0, &reorder);
    const after = try readState(&h);
    const tips = try h.ctx.alloc.alloc([]const u8, 2);
    for (reorder[2..], tips) |name, *sha| sha.* = try stack.branchTip(&h.ctx, name);
    before.replay = .{ .stack = "demo", .original = "smith/demo/2", .worktree = try stack.capture(&h.ctx, &.{ "rev-parse", "--absolute-git-dir" }), .root = before.stacks[0].root, .order = after.stacks[0].layers, .step = 2, .tips = tips, .old = old };
    {
        const file = try stack.storage(&h.ctx);
        defer file.close();
        try file.write(before);
    }
    try h.expectRun(1, &abort_stack);
    try h.expectErr("already committed");
    try h.expectRun(0, &resume_stack);
    const recovered = try readState(&h);
    try testing.expect(recovered.replay == null);
    try testing.expectEqualStrings("smith/demo/2", recovered.stacks[0].layers[0].branch);
    try testing.expectEqualStrings(tips[0], recovered.stacks[0].layers[1].parent);
}

fn readState(h: *Harness) !stack.State {
    const file = try stack.storage(&h.ctx);
    defer file.close();
    return file.read(stack.State, .{});
}

test "stack sync reconciles an unacknowledged push and retries missing reviewers" {
    const pulls = "/api/v1/repos/o/r/pulls";
    const reviewers = pulls ++ "/7/requested_reviewers";
    const pr =
        \\{"number":7,"head":{"ref":"smith/demo/1","repo":{"full_name":"o/r"}},"base":{"ref":"main"},"requested_reviewers":[{"login":"alice"}]}
    ;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pulls, .body = "[]", .times = 1 },
        .{ .path = pulls, .body = "[" ++ pr ++ "]" },
        .{ .path = pulls ++ "/7", .body = pr },
        .{ .method = .POST, .path = pulls, .body = pr, .status = 201 },
        .{ .method = .POST, .path = reviewers, .status = 422, .times = 1 },
        .{ .method = .POST, .path = reviewers, .status = 204 },
    }, .{});
    defer h.deinit();
    try publicationRemote(&h);
    try h.git(&.{ "-C", "work", "push", "../remote", "HEAD:refs/heads/smith/demo/1" });
    const sha = try stack.rev(&h.ctx, "HEAD");
    const state = try readState(&h);
    state.stacks[0].layers[0].pending_push = sha;
    {
        const file = try stack.storage(&h.ctx);
        defer file.close();
        try file.write(state);
    }
    try h.expectRun(1, &.{ "stack", "sync", "--reviewer", "alice,bob" });
    try testing.expectEqual(1, h.mock.count(.POST, reviewers));
    try h.expectRun(0, &.{ "stack", "sync" });
    try testing.expectEqual(1, h.mock.count(.POST, pulls));
    try testing.expectEqual(2, h.mock.count(.POST, reviewers));
    try testing.expectEqualStrings("{\"reviewers\":[\"bob\"]}", h.mock.lastBody(.POST, reviewers).?);
    try put(&h, "work/a", "rewritten");
    try h.expectRun(0, &.{ "stack", "amend", "-a" });
    try h.git(&.{ "-C", "work", "push", "--force", "../remote", "HEAD:refs/heads/smith/demo/1" });
    try h.expectRun(0, &.{ "stack", "sync" });
    try testing.expectEqual(2, h.mock.count(.POST, reviewers));
    try testing.expectEqualStrings(try stack.rev(&h.ctx, "HEAD"), (try readState(&h)).stacks[0].layers[0].pushed);
}

fn publicationRemote(h: *Harness) !void {
    const ssh = try h.script("ssh",
        \\#!/bin/sh
        \\case "$2" in
        \\git-upload-pack*) exec git-upload-pack "$HOME/remote" ;;
        \\git-receive-pack*) exec git-receive-pack "$HOME/remote" ;;
        \\*) exit 1 ;;
        \\esac
        \\
    );
    try h.env.put("GIT_SSH", ssh);
    try h.env.put("GIT_SSH_VARIANT", "simple");
    try start(h);
    try h.git(&.{ "init", "--bare", "remote" });
    try h.git(&.{ "-C", "work", "remote", "set-url", "origin", "git@127.0.0.1:o/r.git" });
}

test "stack first publication recovers a remote advance and refuses unrelated history" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try publicationRemote(&h);
    const sync = [_][]const u8{ "stack", "sync", "--skip-mr-creation", "--skip-mr-retargeting" };
    const pending = try stack.rev(&h.ctx, "HEAD");
    const state = try readState(&h);
    state.stacks[0].layers[0].pending_push = pending;
    {
        const file = try stack.storage(&h.ctx);
        defer file.close();
        try file.write(state);
    }
    try h.git(&.{ "-C", "work", "push", "../remote", "main:refs/heads/smith/demo/1" });
    try h.expectRun(1, &sync);
    try testing.expectEqualStrings(pending, try stack.rev(&h.ctx, "HEAD"));
    try testing.expectEqualStrings("", (try readState(&h)).stacks[0].layers[0].pushed);
    try h.git(&.{ "-C", "work", "switch", "-c", "contributor" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "remote edit" });
    const advance = try stack.rev(&h.ctx, "HEAD");
    try h.git(&.{ "-C", "work", "push", "../remote", "HEAD:refs/heads/smith/demo/1" });
    try h.git(&.{ "-C", "work", "switch", "smith/demo/1" });
    try h.expectRun(0, &sync);
    try testing.expectEqualStrings(advance, try stack.rev(&h.ctx, "HEAD"));
    const layer = (try readState(&h)).stacks[0].layers[0];
    try testing.expectEqualStrings(advance, layer.pushed);
    try testing.expectEqualStrings("", layer.pending_push);
}

test "stack recovers a rebase before marker creation with rebase.rebaseMerges enabled" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try h.git(&.{ "-C", "work", "config", "rebase.rebaseMerges", "true" });
    try put(&h, "work/a", "second");
    try h.expectRun(0, &.{ "stack", "save", "-m", "second", "a" });
    try h.expectRun(1, &reorder);
    try h.expectErr("--continue");
    const dir = "work/.git/rebase-merge/";
    try h.tmp.dir.deleteFile(testing.io, dir ++ "smith-step");
    for ([_][]const u8{ "onto", "orig-head", "head-name" }) |name| {
        const path = try std.mem.concat(h.ctx.alloc, u8, &.{ dir, name });
        const saved = try h.tmp.dir.readFileAlloc(testing.io, path, h.ctx.alloc, .limited(256));
        try put(&h, path, "unrelated\n");
        try h.expectRun(1, &abort_stack);
        try h.expectRun(1, &resume_stack);
        try put(&h, path, saved);
    }
    try h.expectRun(0, &abort_stack);
    try branch(&h, "smith/demo/2");
    try h.expectRun(1, &reorder);
    try h.tmp.dir.deleteFile(testing.io, dir ++ "smith-step");
    try put(&h, "work/a", "resolved");
    try h.git(&.{ "-C", "work", "add", "a" });
    try h.expectRun(1, &resume_stack);
    try h.expectErr("--continue");
    try put(&h, "work/a", "final");
    try h.git(&.{ "-C", "work", "add", "a" });
    try h.expectRun(0, &resume_stack);
    try testing.expectEqualStrings("final", try stack.capture(&h.ctx, &.{ "show", "smith/demo/1:a" }));
}

test "stack refuses a shorter rebase with the same destination and original tip" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try start(&h);
    try put(&h, "work/b", "keep");
    try h.expectRun(0, &.{ "stack", "save", "-m", "keep", "b" });
    const first = try stack.rev(&h.ctx, "HEAD");
    try put(&h, "work/a", "second");
    try h.git(&.{ "-C", "work", "commit", "-am", "second" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "last" });
    const tip = try stack.rev(&h.ctx, "HEAD");
    const root = try stack.rev(&h.ctx, "main");
    try h.expectRun(1, &reorder);
    const dir = "work/.git/rebase-merge/";
    try h.tmp.dir.deleteFile(testing.io, dir ++ "smith-step");
    try h.expectRun(0, &abort_stack);
    try h.expectRun(1, &reorder);
    try h.git(&.{ "-C", "work", "rebase", "--abort" });
    try testing.expect(try git.capture(&h.ctx, &.{ "rebase", "--merge", "--onto", root, first, tip }) == null);
    try testing.expectEqualStrings(root, try stack.rev(&h.ctx, "HEAD"));
    try put(&h, "work/a", "resolved");
    try h.git(&.{ "-C", "work", "add", "a" });
    try h.expectRun(1, &resume_stack);
    try h.expectErr("replay range");
    try h.expectRun(1, &abort_stack);
    try h.expectErr("replay range");
    try testing.expectError(error.FileNotFound, h.tmp.dir.access(testing.io, dir ++ "smith-step", .{}));
    try testing.expectEqualStrings(tip, try stack.rev(&h.ctx, "smith/demo/2"));
    try h.git(&.{ "-C", "work", "rebase", "--abort" });
    try h.expectRun(0, &abort_stack);
}
