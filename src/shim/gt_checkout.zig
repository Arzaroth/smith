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
const git = @import("../git.zig");
const Clone = @import("gt_pull_git.zig");
const pulls = @import("gt_pull_common.zig");
const same = std.ascii.eqlIgnoreCase;

pub const answers = [_]Tool.Answer{
    .{ .path = "pr checkout", .takes = &(common.write_flags ++ [_][]const u8{ "branch", "detach", "update", "force", "yes" }), .run = checkout },
    .{ .path = "pr clean", .takes = &(common.write_flags ++ [_][]const u8{ "ignore-sha", "yes" }), .run = clean },
};
const checkout_fields = shape.sorted(&.{
    .{ .name = "branch" }, .{ .name = "commit" }, .{ .name = "detached", .as = .boolean }, .{ .name = "remote" }, .{ .name = "tracking", .as = .text_or_null },
});
const clean_fields = shape.sorted(&.{
    .{ .name = "default_branch" }, .{ .name = "local_branch" }, .{ .name = "remote", .as = .text_or_null }, .{ .name = "remote_branch", .as = .text_or_null }, .{ .name = "remote_deleted", .as = .boolean }, .{ .name = "remote_skip_reason", .as = .text_or_null }, .{ .name = "remote_skipped", .as = .boolean }, .{ .name = "removed_remote", .as = .text_or_null },
});

const Head = struct {
    clone: Clone,
    n: u64,
    sha: []const u8,
    name: []const u8,
    origin: []const u8,
    base: []const u8,

    fn from(ctx: *Ctx, inv: *const Invocation, s: *pulls.Selected, pr: json.Value) !Head {
        const clone = Clone{ .ctx = ctx, .place = &s.place };
        try clone.requireInside("pull request branch changes");
        const sha = pulls.headSha(pr);
        if (!code.fullSha(sha)) return ctx.fail("pull request has no valid head commit", .{});
        const name = shapes.headName(pr);
        if (name.len > 0 and !try clone.validBranch(name)) return ctx.fail("invalid head branch", .{});
        const base = try clone.requireBaseRemote(inv);
        return .{ .clone = clone, .n = s.number, .sha = sha, .name = name, .origin = shapes.headRepository(pr), .base = base };
    }

    fn belongs(h: Head, b: Clone.Branch) !bool {
        if (b.number) |n| return n == h.n and try h.clone.owns(b.base_remote);
        if (h.name.len == 0 or !eql(u8, b.merge, h.name)) return false;
        return same(try h.clone.remoteRepository(b.remote) orelse return false, h.origin);
    }

    fn fallback(h: Head) ![]const u8 {
        return std.fmt.allocPrint(h.clone.ctx.alloc, "pr/{d}", .{h.n});
    }

    fn defaultName(h: Head, deleted: bool) ![]const u8 {
        if (!deleted and h.name.len > 0) {
            if (try h.available(h.name)) return h.name;
            if (!try h.clone.is(h.origin)) if (std.mem.indexOfScalar(u8, h.origin, '/')) |slash| {
                const fork = try std.fmt.allocPrint(h.clone.ctx.alloc, "{s}/{s}", .{ h.origin[0..slash], h.name });
                if (try h.clone.validBranch(fork) and try h.available(fork)) return fork;
            };
        }
        return h.fallback();
    }

    fn available(h: Head, name: []const u8) !bool {
        const tip = try h.clone.commitOf("refs/heads/{s}", .{name}) orelse return true;
        const b = try h.clone.branchConfig(name);
        return try h.belongs(b) or (b.number == null and b.remote.len == 0 and eql(u8, tip, h.sha));
    }

    fn remote(h: Head) !?[]const u8 {
        if (try h.clone.is(h.origin)) return h.base;
        var found: ?[]const u8 = null;
        for (try git.remotes(h.clone.ctx)) |r| {
            if (!same(try h.clone.remoteRepository(r.name) orelse continue, h.origin)) continue;
            if (found != null) return common.usage(h.clone.ctx, "multiple remotes for {s}", .{h.origin});
            found = r.name;
        }
        return found;
    }

    fn addFork(h: Head, pr: json.Value) !?[]const u8 {
        const c = h.clone;
        const ctx = c.ctx;
        const url = shape.text(pr, if (c.place.client.host.git_protocol == .ssh) "head.repo.ssh_url" else "head.repo.clone_url");
        if (url.len == 0 or h.origin.len == 0) return null;
        const parsed = git.parseRemoteUrl(url) orelse return ctx.fail("invalid pull request clone URL", .{});
        const name = try std.fmt.allocPrint(ctx.alloc, "pulls/{s}", .{h.origin});
        if (!c.place.client.host.matches(parsed.host) or !same(h.origin, try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ parsed.owner, parsed.repo })) or !try c.validBranch(name)) return ctx.fail("head repository does not match the clone URL", .{});
        if (!parsed.ssh and !std.mem.startsWith(u8, url, try c.place.client.host.webBase(ctx.alloc))) return ctx.fail("unexpected clone URL scheme", .{});
        try c.run(&.{ "remote", "add", "--", name, url });
        return name;
    }
};

fn checkout(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const detach = inv.on("detach");
    const update = inv.on("update");
    const force = inv.on("force");
    const explicit = try code.notBlank(ctx, inv, "branch");
    if ((detach and (update or force or explicit != null)) or (force and update)) return common.usage(ctx, "conflicting checkout flags", .{});
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return common.usage(ctx, "pr checkout requires a clone", .{});
    var s = try pulls.select(ctx, inv, inv.arg(0), true);
    const pr = try pulls.view(ctx, &s.place, s.number);
    const h = try Head.from(ctx, inv, &s, pr);
    const c = h.clone;
    if (try c.dirty()) return ctx.fail("commit or stash changes before switching branches", .{});
    const gone = shapes.deletedHead(pr);
    const name: []const u8 = if (detach) "" else explicit orelse try h.defaultName(gone);
    if (!detach and !try c.validBranch(name)) return common.usage(ctx, "invalid branch name", .{});
    const old = if (detach) null else try c.commitOf("refs/heads/{s}", .{name});
    if (old != null) {
        const known = try h.belongs(try c.branchConfig(name));
        if (!known and (force or explicit != null or !try h.available(name))) return ctx.fail("branch {s} does not belong to pull request #{d}", .{ name, h.n });
        if (!eql(u8, try Clone.currentBranch(ctx) orelse "", name) and try c.worktreeOf(name) != null) return ctx.fail("branch {s} is in use in another worktree", .{name});
    }
    var added: ?[]const u8 = null;
    errdefer if (added) |remote| {
        _ = c.dropCheckoutRemote(remote) catch false;
    };
    var head_remote: ?[]const u8 = null;
    if (!detach and !gone and h.name.len > 0) {
        head_remote = try h.remote();
        if (head_remote == null) {
            added = try h.addFork(pr);
            head_remote = added;
        }
    }
    const remote = head_remote orelse h.base;
    const source = if (head_remote != null) try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{h.name}) else try std.fmt.allocPrint(ctx.alloc, "refs/pull/{d}/head", .{h.n});
    const expected = if (head_remote != null) h.origin else try c.baseName();
    if (!same(try c.remoteRepository(remote) orelse "", expected)) return ctx.fail("fetch remote changed", .{});
    try c.reach(remote, &.{ "fetch", "--quiet", "--no-tags", "--refmap=", "--", remote, source });
    const fetched = try c.commitOf("FETCH_HEAD", .{}) orelse return ctx.fail("no fetched commit", .{});
    if (!eql(u8, h.sha, fetched)) return ctx.fail("pull request changed while fetching", .{});
    var commit = fetched;
    var obj: json.ObjectMap = .empty;
    if (detach) {
        try c.run(&.{ "switch", "--quiet", "--no-overwrite-ignore", "--detach", commit });
    } else {
        if (old) |previous| {
            if (!eql(u8, previous, fetched)) {
                if (try c.isAncestor(previous, fetched)) {
                    if (!update and !force) return ctx.fail("branch is behind, use --update", .{});
                } else if (force) {
                    try common.confirm(ctx, inv, "Discard local commits on {s}?", .{name});
                } else if (try c.isAncestor(fetched, previous)) {
                    const recorded = try c.setting(name, "gitea-cli-pr-head");
                    if (recorded.len != 0 and (!code.fullSha(recorded) or !try c.isAncestor(recorded, fetched))) return ctx.fail("the pull request was rewritten", .{});
                    commit = previous;
                } else return ctx.fail("local branch has diverged", .{});
            }
            if (!eql(u8, previous, try c.commitOf("refs/heads/{s}", .{name}) orelse "")) return ctx.fail("local branch changed during checkout", .{});
        }
        try c.run(&.{ "switch", "--quiet", "--no-overwrite-ignore", "--no-track", if (old != null) "-C" else "-c", name, commit });
        if (head_remote != null) {
            const tracking = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ remote, h.name });
            const ref = try std.mem.concat(ctx.alloc, u8, &.{ "refs/remotes/", tracking });
            try c.run(&.{ "update-ref", ref, fetched });
            try c.record(name, "remote", remote);
            try c.record(name, "merge", source);
            try obj.put(ctx.alloc, "tracking", shapes.string(tracking));
        }
        try c.record(name, Clone.number_key, try std.fmt.allocPrint(ctx.alloc, "{d}", .{h.n}));
        try c.record(name, Clone.base_remote_key, h.base);
        try c.record(name, "gitea-cli-pr-head", fetched);
    }
    try obj.put(ctx.alloc, "branch", shapes.string(name));
    try obj.put(ctx.alloc, "commit", shapes.string(commit));
    try obj.put(ctx.alloc, "detached", .{ .bool = detach });
    try obj.put(ctx.alloc, "remote", shapes.string(remote));
    return p.one(.{ .object = obj }, checkout_fields);
}

fn localBranch(ctx: *Ctx, h: Head, default: []const u8, ignore: bool) ![]const u8 {
    const refs = try h.clone.read(&.{ "for-each-ref", "--format=%(objectname) %(refname:strip=2)", "refs/heads/" }) orelse return ctx.fail("cannot list branches", .{});
    var lines = std.mem.tokenizeScalar(u8, refs, '\n');
    var chosen: ?[]const u8 = null;
    var rank: u8 = 0;
    var ambiguous = false;
    const fallback = try h.fallback();
    while (lines.next()) |line| {
        const split = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        const name = line[split + 1 ..];
        if (eql(u8, name, default) or (!ignore and !eql(u8, line[0..split], h.sha))) continue;
        const b = try h.clone.branchConfig(name);
        const related = try h.belongs(b);
        if (b.number != null and !related) continue;
        const score: u8 = if (related and b.number != null) 3 else if (related) 2 else if ((eql(u8, name, h.name) or eql(u8, name, fallback) or (h.name.len == 0 and !ignore)) and b.remote.len == 0) 1 else continue;
        if (score < rank) continue;
        ambiguous = score == rank;
        chosen = name;
        rank = score;
    }
    if (ambiguous) return common.usage(ctx, "multiple local branches match this pull request", .{});
    return chosen orelse common.usage(ctx, "no matching local branch for this pull request", .{});
}

fn clean(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return common.usage(ctx, "pr clean requires a clone", .{});
    var s = try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &s.place;
    const pr = try pulls.view(ctx, t, s.number);
    if (!eql(u8, shape.text(pr, "state"), "closed") and !shape.on(pr, "merged")) return ctx.fail("close or merge the pull request first", .{});
    const h = try Head.from(ctx, inv, &s, pr);
    const c = h.clone;
    const info = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const default = shape.text(info, "default_branch");
    if (!try c.validBranch(default)) return ctx.fail("no valid default branch", .{});
    const name = try localBranch(ctx, h, default, inv.on("ignore-sha"));
    const old = try c.commitOf("refs/heads/{s}", .{name}) orelse return ctx.fail("missing local branch", .{});
    if (!inv.on("ignore-sha") and !eql(u8, old, h.sha)) return ctx.fail("local branch changed", .{});
    if (try c.dirty()) return ctx.fail("commit or stash changes first", .{});
    if (!eql(u8, try Clone.currentBranch(ctx) orelse "", name) and try c.worktreeOf(name) != null) return ctx.fail("branch is in use in another worktree", .{});
    const exists = h.name.len > 0 and !shapes.deletedHead(pr);
    if (exists) {
        if (try pulls.headMoved(ctx, t, pr)) return ctx.fail("the remote branch changed", .{});
        if (eql(u8, h.name, shape.text(pr, "head.repo.default_branch")) or (try c.is(h.origin) and eql(u8, h.name, default))) return ctx.fail("cannot delete the default branch", .{});
        if (try pulls.otherFromHead(ctx, t, pr) != null) return ctx.fail("another open pull request uses this branch", .{});
    }
    const push = exists and shape.on(pr, "head.repo.permissions.push");
    const remote = if (push) try h.remote() orelse return common.usage(ctx, "missing Git remote for the head repository", .{}) else "";
    if (push) try c.checkPush(remote, h.origin);
    try common.confirm(ctx, inv, "Delete local branch {s}{s}{s}{s}{s}?", .{ name, if (push) " and remote branch " else "", remote, if (push) "/" else "", if (push) h.name else "" });
    if (!eql(u8, old, try c.commitOf("refs/heads/{s}", .{name}) orelse "")) return ctx.fail("local branch changed before cleanup", .{});
    const removed = try c.deleteBranch(name, default, h.base);
    var obj: json.ObjectMap = .empty;
    if (push) {
        const lease = try std.fmt.allocPrint(ctx.alloc, "--force-with-lease=refs/heads/{s}:{s}", .{ h.name, h.sha });
        const ref = try std.fmt.allocPrint(ctx.alloc, ":refs/heads/{s}", .{h.name});
        try c.checkPush(remote, h.origin);
        try c.reach(remote, &.{ "push", "--quiet", lease, "--", remote, ref });
        try obj.put(ctx.alloc, "remote", shapes.string(remote));
        try obj.put(ctx.alloc, "remote_branch", shapes.string(h.name));
    } else try obj.put(ctx.alloc, "remote_skip_reason", shapes.string("remote head was already deleted or push is unavailable"));
    if (try c.dropCheckoutRemote(removed.tracked)) try obj.put(ctx.alloc, "removed_remote", shapes.string(removed.tracked));
    try obj.put(ctx.alloc, "default_branch", shapes.string(default));
    try obj.put(ctx.alloc, "local_branch", shapes.string(name));
    try obj.put(ctx.alloc, "remote_deleted", .{ .bool = push });
    try obj.put(ctx.alloc, "remote_skipped", .{ .bool = !push });
    return p.one(.{ .object = obj }, clean_fields);
}
