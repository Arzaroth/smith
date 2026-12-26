const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const git = @import("../git.zig");
const fixtures = @import("actions_test.zig");
const repo = "/api/v1/repos/o/r";
const pull = repo ++ "/pulls/3";

test "gt pr checkout and clean protect unrelated branches and a head which has moved" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "pr", "checkout", "3", "--branch", "tmp", "--detach" });
    try gt.run(&h, 2, &.{ "pr", "checkout", "3", "--force", "--update" });
    try gt.run(&h, 2, &.{ "pr", "checkout", "3" });
    try h.clone("proj", "o", "r");
    const sha = (try git.capture(&h.ctx, &.{ "rev-parse", "HEAD" })).?;
    const pr = try std.mem.concat(h.ctx.alloc, u8, &.{ "{\"number\":3,\"state\":\"closed\",\"head\":{\"sha\":\"", sha, "\",\"ref\":\"feat\",\"repo\":{\"full_name\":\"o/r\",\"permissions\":{\"push\":true}}}}" });
    try fixtures.setRoutes(&h, &.{
        .{ .path = pull, .body = pr },
        .{ .path = repo, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = repo ++ "/git/refs/pull/3/head", .body = "{\"object\":{\"sha\":\"different\"}}" },
    });
    try gt.run(&h, 1, &.{ "pr", "checkout", "3", "--branch", "main", "--force", "--yes" });
    try h.expectErr("does not belong");
    try h.git(&.{ "-C", "proj", "branch", "feat" });
    try gt.run(&h, 1, &.{ "pr", "clean", "3", "--yes" });
    try h.expectErr("remote branch changed");
    try h.git(&.{ "-C", "proj", "show-ref", "--verify", "--quiet", "refs/heads/feat" });
    try std.testing.expectEqualStrings("main", (try git.currentBranch(&h.ctx)).?);
}

test "gt pr clean deletes a matching local checkout only after confirmation" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("proj", "o", "r");
    try h.git(&.{ "-C", "proj", "switch", "-qc", "review" });
    try h.git(&.{ "-C", "proj", "config", "branch.review.gitea-cli-pr", "3" });
    try h.git(&.{ "-C", "proj", "config", "branch.review.gitea-cli-base-remote", "origin" });
    const sha = (try git.capture(&h.ctx, &.{ "rev-parse", "HEAD" })).?;
    const pr = try std.mem.concat(h.ctx.alloc, u8, &.{ "{\"number\":3,\"state\":\"closed\",\"head\":{\"sha\":\"", sha, "\",\"ref\":\"refs/pull/3/head\",\"label\":\"o:feat\"}}" });
    try fixtures.setRoutes(&h, &.{
        .{ .path = pull, .body = pr },
        .{ .path = repo, .body = "{\"default_branch\":\"main\"}" },
    });
    try gt.run(&h, 2, &.{ "pr", "clean", "3" });
    try std.testing.expectEqualStrings("review", (try git.currentBranch(&h.ctx)).?);
    try gt.run(&h, 0, &.{ "pr", "clean", "3", "--yes", "--json", "local_branch,remote_skipped" });
    try std.testing.expectEqualStrings("{\"local_branch\":\"review\",\"remote_skipped\":true}\n", h.stdout());
    try std.testing.expectEqualStrings("main", (try git.currentBranch(&h.ctx)).?);
    try std.testing.expect(try git.capture(&h.ctx, &.{ "rev-parse", "--verify", "--quiet", "refs/heads/review" }) == null);
}

test "gt pr backport requires explicit targets, a merged PR and permission to publish" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = pull, .body = "{\"merged\":false}" }}, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try h.clone("proj", "o", "r");
    try gt.run(&h, 2, &.{ "pr", "backport", "3" });
    try gt.run(&h, 2, &.{ "pr", "backport", "3", "--to", "topic", "--to", "topic", "--yes" });
    try gt.run(&h, 2, &.{ "pr", "backport", "3", "--to", "one", "--to", "two", "--keep", "--yes" });
    try gt.run(&h, 2, &.{ "pr", "backport", "3", "--continue", "--yes" });
    try gt.run(&h, 2, &.{ "pr", "backport", "3", "--to", "topic" });
    try std.testing.expectEqual(0, h.mock.count(.GET, pull));
    try gt.run(&h, 1, &.{ "pr", "backport", "3", "--to", "topic", "--yes" });
    try gt.run(&h, 1, &.{ "pr", "backport", "--continue", "--yes" });
    try std.testing.expectEqualStrings("main", (try git.currentBranch(&h.ctx)).?);
    try std.testing.expectEqual(0, h.mock.count(.POST, repo ++ "/pulls"));
}
