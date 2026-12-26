const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const Clone = @import("gt_pull_git.zig");
const pulls = @import("gt_pull_common.zig");
const git = @import("../git.zig");
const create = @import("gt_pull_create.zig");

pub const answers = [_]Tool.Answer{
    .{ .path = "pr backport", .takes = &(common.write_flags ++ [_][]const u8{ "branch", "keep", "continue", "to", "milestone", "yes" }), .run = run },
};

const nested = blk: {
    var list: [shapes.pull_fields.len - 5]shape.Field = undefined;
    var n = 0;
    for (shapes.pull_fields) |f| {
        if (@import("surface.zig").contains(&.{ "additions", "deletions", "changed_files", "blocked_by", "blocks" }, f.name)) continue;
        list[n] = f;
        n += 1;
    }
    break :blk list;
};

const fields = shape.sorted(&.{
    .{ .name = "branch" }, .{ .name = "commits", .as = .strings }, .{ .name = "picked", .as = .strings }, .{ .name = "pull", .as = .{ .one = &nested } }, .{ .name = "target" },
});
const key = "gitea-cli-backport";
const keys = [_][]const u8{ key, key ++ "-target", key ++ "-onto", key ++ "-from", key ++ "-picked" };

fn ids(ctx: *Ctx, text: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, text, " \n\t");
    while (lines.next()) |sha| {
        if (!code.fullSha(sha)) return ctx.fail("invalid commit in backport", .{});
        try out.append(ctx.alloc, sha);
    }
    if (out.items.len == 0) return ctx.fail("nothing to backport", .{});
    return out.items;
}

fn array(ctx: *Ctx, list: []const []const u8) !json.Value {
    var a: json.Array = .init(ctx.alloc);
    for (list) |s| try a.append(shapes.string(s));
    return .{ .array = a };
}

fn picks(c: Clone, merge: []const u8, base: []const u8, head: []const u8) ![]const []const u8 {
    const ctx = c.ctx;
    const parents = try c.read(&.{ "rev-list", "--parents", "--max-count=1", merge }) orelse return ctx.fail("unknown merge commit", .{});
    if (std.mem.count(u8, parents, " ") > 1) {
        if (eql(u8, merge, head) or std.mem.count(u8, parents, " ") != 2 or !std.mem.endsWith(u8, parents, head))
            return ctx.fail("cannot verify the mainline parent of this merge", .{});
        return ids(ctx, merge);
    }
    if (eql(u8, merge, head) and code.fullSha(base)) {
        const first = base;
        const range = try std.fmt.allocPrint(ctx.alloc, "{s}..{s}", .{ first, merge });
        return ids(ctx, try c.read(&.{ "rev-list", "--reverse", "--no-merges", range }) orelse "");
    }
    if (code.fullSha(base)) {
        const range = try std.fmt.allocPrint(ctx.alloc, "{s}..{s}", .{ base, head });
        const fmt = "--format=%H %an <%ae> %at %s";
        const original = try c.read(&.{ "log", "--no-merges", fmt, range }) orelse "";
        const count = std.mem.count(u8, original, "\n") + 1;
        if (count > 1) {
            const limit = try std.fmt.allocPrint(ctx.alloc, "--max-count={d}", .{count});
            const landed = try c.read(&.{ "log", "--first-parent", fmt, limit, merge }) orelse "";
            var available = std.mem.tokenizeScalar(u8, original, '\n');
            var lines = std.mem.tokenizeScalar(u8, landed, '\n');
            var matches: std.ArrayList([]const u8) = .empty;
            while (lines.next()) |line| {
                const i = std.mem.indexOfScalar(u8, line, ' ') orelse break;
                if (!code.fullSha(line[0..i])) break;
                while (available.next()) |v| {
                    const split = std.mem.indexOfScalar(u8, v, ' ') orelse continue;
                    if (eql(u8, v[split..], line[i..])) break;
                } else break;
                try matches.append(ctx.alloc, line[0..i]);
            }
            if (matches.items.len != 0 and matches.items.len != count) return ctx.fail("cannot verify the entire rebased pull request", .{});
            if (matches.items.len == count) {
                std.mem.reverse([]const u8, matches.items);
                return matches.items;
            }
        }
    }
    return ids(ctx, merge);
}

const Plan = struct {
    branch: []const u8,
    to: []const u8,
    onto: []const u8,
    from: []const u8,
    picked: []const []const u8,

    fn restore(plan: Plan, c: Clone) !void {
        if (code.fullSha(plan.from) and try c.commitOf("refs/heads/{s}", .{plan.from}) == null) {
            try c.run(&.{ "switch", "--quiet", "--no-overwrite-ignore", "--detach", plan.from });
        } else {
            if (!try c.validBranch(plan.from) or try c.commitOf("refs/heads/{s}", .{plan.from}) == null) return c.ctx.fail("original branch is no longer available", .{});
            try c.run(&.{ "switch", "--quiet", "--no-overwrite-ignore", "--", plan.from });
        }
    }

    fn perform(plan: Plan, c: Clone, n: u64, remote: []const u8, keep: bool) !void {
        const ctx = c.ctx;
        if (try c.isAncestor(plan.picked[plan.picked.len - 1], plan.onto)) return ctx.fail("{s} already includes the pull request", .{plan.to});
        try c.run(&.{ "switch", "--quiet", "--no-overwrite-ignore", "--no-track", "-c", plan.branch, plan.onto });
        const values = [_][]const u8{ try std.fmt.allocPrint(ctx.alloc, "{d}", .{n}), plan.to, plan.onto, plan.from, try std.mem.join(ctx.alloc, " ", plan.picked) };
        for (keys, values) |k, v| try c.record(plan.branch, k, v);
        try c.record(plan.branch, Clone.base_remote_key, remote);
        const parents = try c.read(&.{ "rev-list", "--parents", "--max-count=1", plan.picked[0] }) orelse return ctx.fail("missing backport commit", .{});
        const options: []const []const u8 = if (std.mem.count(u8, parents, " ") > 1) &.{ "cherry-pick", "-m", "1", "-x" } else &.{ "cherry-pick", "-x" };
        const args = try std.mem.concat(ctx.alloc, []const u8, &.{ options, plan.picked });
        var result = try Clone.exec(ctx, args, ctx.env);
        while (result.code != 0) {
            if (try c.commitOf("CHERRY_PICK_HEAD", .{}) == null) return c.failure(args, result);
            if (try c.succeeds(&.{ "diff", "--cached", "--quiet", "HEAD" }) and eql(u8, try c.read(&.{ "diff", "--name-only", "--diff-filter=U" }) orelse "?", "")) {
                result = try Clone.exec(ctx, &.{ "cherry-pick", "--skip" }, ctx.env);
                continue;
            }
            if (keep) return ctx.fail("resolve the conflicts on {s}, finish git cherry-pick and run gt pr backport --continue", .{plan.branch});
            try c.run(&.{ "cherry-pick", "--abort" });
            try plan.restore(c);
            if (eql(u8, try c.commitOf("refs/heads/{s}", .{plan.branch}) orelse "", plan.onto)) try c.run(&.{ "branch", "-D", "--", plan.branch });
            return ctx.fail("conflicts backporting to {s}", .{plan.to});
        }
    }

    fn finish(plan: Plan, c: Clone, inv: *const Invocation, pr: json.Value, n: u64, milestone: ?i64) !json.Value {
        const ctx = c.ctx;
        const t = c.place;
        if (!code.fullSha(plan.onto) or !try c.validBranch(plan.to) or !try c.validBranch(plan.branch) or eql(u8, plan.to, plan.branch)) return ctx.fail("invalid backport settings", .{});
        const tip = try c.commitOf("refs/heads/{s}", .{plan.branch}) orelse return ctx.fail("missing backport branch", .{});
        if (!try c.isAncestor(plan.onto, tip)) return ctx.fail("the branch no longer starts at the selected target", .{});
        const range = try std.fmt.allocPrint(ctx.alloc, "{s}..{s}", .{ plan.onto, tip });
        const commits = try c.read(&.{ "rev-list", "--reverse", range }) orelse "";
        try plan.restore(c);
        const created = try ids(ctx, commits);
        var labels: std.ArrayList(i64) = .empty;
        const existing = shape.at(pr, "labels");
        if (existing == .array) for (existing.array.items) |label| {
            if (!shape.on(label, "is_archived")) try labels.append(ctx.alloc, shape.int(label, "id"));
        };
        const suffix = try std.fmt.allocPrint(ctx.alloc, "(#{d})", .{n});
        const original = shape.text(pr, "title");
        const title = if (std.mem.endsWith(u8, original, suffix)) original else try std.mem.join(ctx.alloc, " ", &.{ original, suffix });
        const text = std.mem.trim(u8, shape.text(pr, "body"), " \t\r\n");
        const body = try std.fmt.allocPrint(ctx.alloc, "Backport #{d} by @{s}{s}{s}", .{ n, shape.text(pr, "user.login"), if (text.len == 0) "" else "\n\n", text });
        if (!eql(u8, tip, try c.commitOf("refs/heads/{s}", .{plan.branch}) orelse "")) return ctx.fail("the backport branch changed", .{});
        const head = try create.publishBranch(ctx, inv, t, plan.to, plan.branch, tip);
        const item = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/pulls", .{}), .{ .base = plan.to, .head = head, .title = title, .body = body, .labels = labels.items, .milestone = milestone, .allow_maintainer_edit = true });
        const number = pulls.numberOf(item);
        if (number == 0) return ctx.fail("server did not return a backport number", .{});
        try c.record(plan.branch, Clone.number_key, try std.fmt.allocPrint(ctx.alloc, "{d}", .{number}));
        for (keys) |k| try c.forget(plan.branch, k);
        var obj: json.ObjectMap = .empty;
        try obj.put(ctx.alloc, "branch", shapes.string(plan.branch));
        try obj.put(ctx.alloc, "target", shapes.string(plan.to));
        try obj.put(ctx.alloc, "picked", try array(ctx, plan.picked));
        try obj.put(ctx.alloc, "commits", try array(ctx, created));
        try obj.put(ctx.alloc, "pull", item);
        return .{ .object = obj };
    }
};

fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const continuing = inv.on("continue");
    const targets = try code.repeated(ctx, inv, "to");
    const branch = try code.notBlank(ctx, inv, "branch");
    if (continuing and (targets.len > 0 or branch != null or inv.on("keep") or inv.arg(0) != null)) return common.usage(ctx, "--continue takes no pull request or branch options", .{});
    if (!continuing and targets.len == 0) return common.usage(ctx, "specify a target with --to", .{});
    if (targets.len > 1 and (branch != null or inv.on("keep"))) return common.usage(ctx, "--branch and --keep take one target", .{});
    try code.requireRefs(ctx, "target", targets);
    try code.requireDistinct(ctx, "target", targets);
    if (branch) |name| try code.requireRefs(ctx, "branch", &.{name});
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return common.usage(ctx, "pr backport requires a clone", .{});
    if (!inv.on("yes") and !ctx.interactive()) return common.usage(ctx, "pass --yes to publish a backport", .{});
    const from = try Clone.currentBranch(ctx) orelse try code.localCommit(ctx, "HEAD") orelse return ctx.fail("missing HEAD", .{});
    var s = if (continuing) pulls.Selected{ .place = try target.repository(ctx, inv, null), .number = 0 } else try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &s.place;
    const c = Clone{ .ctx = ctx, .place = t };
    const remote = try c.requireBaseRemote(inv);
    if (try c.dirty() or try c.commitOf("CHERRY_PICK_HEAD", .{}) != null) return ctx.fail("finish current work before backporting", .{});
    if (continuing) {
        const todo = try c.read(&.{ "rev-parse", "--path-format=absolute", "--git-path", "sequencer/todo" }) orelse return ctx.fail("cannot check the Git sequencer", .{});
        if (std.Io.Dir.cwd().access(ctx.io, todo, .{})) |_| {
            return ctx.fail("finish git cherry-pick --continue first", .{});
        } else |err| if (err != error.FileNotFound) return ctx.fail("cannot check the Git sequencer", .{});
        s.number = std.fmt.parseInt(u64, try c.setting(from, key), 10) catch 0;
        if (s.number == 0 or !try c.owns(try c.setting(from, Clone.base_remote_key))) return ctx.fail("no backport in progress for this repository", .{});
    }
    const pr = try pulls.view(ctx, t, s.number);
    const merge = shape.text(pr, "merge_commit_sha");
    if (!shape.on(pr, "merged") or !code.fullSha(merge)) return ctx.fail("backport requires a merged pull request", .{});
    const milestone = if (inv.get("milestone")) |name| try @import("gt_pull_metadata.zig").milestone(ctx, t, name) else null;
    var results: std.ArrayList(json.Value) = .empty;
    var failed = false;
    if (continuing) {
        const plan = Plan{ .branch = from, .to = try c.setting(from, keys[1]), .onto = try c.setting(from, keys[2]), .from = try c.setting(from, keys[3]), .picked = try ids(ctx, try c.setting(from, keys[4])) };
        try results.append(ctx.alloc, try plan.finish(c, inv, pr, s.number, milestone));
    } else {
        const base = shape.text(pr, "base.ref");
        if (!try c.validBranch(base)) return ctx.fail("missing base branch", .{});
        const latest = try c.fetchCommit(remote, .isolated, try std.mem.concat(ctx.alloc, u8, &.{ "refs/heads/", base }));
        if (!try c.isAncestor(merge, latest)) return ctx.fail("merge commit is absent from the base branch", .{});
        const head = try c.fetchCommit(remote, .isolated, try std.fmt.allocPrint(ctx.alloc, "refs/pull/{d}/head", .{s.number}));
        const picked = try picks(c, merge, shape.text(pr, "merge_base"), head);
        var plans: std.ArrayList(Plan) = .empty;
        for (targets) |to| {
            const name = branch orelse try std.fmt.allocPrint(ctx.alloc, "backport-{d}-{s}", .{ s.number, try std.mem.replaceOwned(u8, ctx.alloc, to, "/", "-") });
            if (!try c.validBranch(name) or !try c.validBranch(to) or eql(u8, name, to)) return common.usage(ctx, "choose a different branch for the backport to {s}", .{to});
            for (plans.items) |plan| if (eql(u8, plan.branch, name)) return common.usage(ctx, "target names yield the same backport branch", .{});
            if (!try code.exists(t, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, to)}))) return common.usage(ctx, "unknown target {s}", .{to});
            if (try c.commitOf("refs/heads/{s}", .{name}) != null or try code.exists(t, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, name)}))) {
                try ctx.err.print("branch {s} already exists\n", .{name});
                failed = true;
                continue;
            }
            const onto = try c.fetchCommit(remote, .isolated, try std.mem.concat(ctx.alloc, u8, &.{ "refs/heads/", to }));
            try plans.append(ctx.alloc, .{ .branch = name, .to = to, .onto = onto, .from = from, .picked = picked });
        }
        for (plans.items) |plan| {
            plan.perform(c, s.number, remote, inv.on("keep")) catch |err| {
                if (err != error.Reported or inv.on("keep") or !eql(u8, from, try Clone.currentBranch(ctx) orelse "") or try c.dirty()) return err;
                failed = true;
                continue;
            };
            try results.append(ctx.alloc, try plan.finish(c, inv, pr, s.number, milestone));
        }
    }
    if (p.out != null) _ = try p.list(results.items, fields, &.{}) else for (results.items) |v| try ctx.out.print("{s}\n", .{shape.text(v, "pull.html_url")});
    return if (failed) 1 else 0;
}
