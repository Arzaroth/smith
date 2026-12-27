const std = @import("std");
const Ctx = @import("../Ctx.zig");
const Args = @import("../cli.zig").Args;
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const api = @import("../api.zig");
const shape = @import("../shim/shape.zig");
const common = @import("common.zig");
const stack = @import("stack.zig");
const File = @import("../state.zig").File;
const Str = []const u8;
const fmt = std.fmt.allocPrint;
const same = std.ascii.eqlIgnoreCase;

fn sameTarget(r: repo.Repo, url: Str) bool {
    if (!git.rootRemote(url)) return false;
    const u = git.parseRemoteUrl(url) orelse return false;
    const host = if (u.ssh) r.host.matches(u.host) else same(r.host.name, u.host) and same(r.host.scheme, u.scheme);
    return host and same(r.owner, u.owner) and same(r.name, u.repo);
}
fn remote(ctx: *Ctx, r: repo.Repo) !Str {
    const name = r.remote orelse try repo.remoteFor(ctx, r.host, r.owner, r.name) orelse return ctx.fail("no remote for this repository", .{});
    _ = try git.safeName(ctx, "remote", name);
    const url = try stack.capture(ctx, &.{ "remote", "get-url", "--push", "--all", name });
    const fetch = try stack.capture(ctx, &.{ "remote", "get-url", name });
    if (std.mem.indexOfScalar(u8, url, '\n') != null or !sameTarget(r, url) or !sameTarget(r, fetch)) return ctx.fail("remote does not match the selected repository", .{});
    return name;
}
fn fetchTip(ctx: *Ctx, name: Str, branch: Str) !Str {
    try git.run(ctx, &.{ "fetch", "--no-tags", name, try fmt(ctx.alloc, "refs/heads/{s}", .{try git.safeName(ctx, "branch", branch)}) });
    return stack.rev(ctx, "FETCH_HEAD");
}
fn fastForward(ctx: *Ctx, name: Str, l: *stack.Layer, current: Str) !void {
    const ref = try fmt(ctx.alloc, "refs/heads/{s}", .{try git.safeName(ctx, "layer", l.branch)});
    const ls = try stack.capture(ctx, &.{ "ls-remote", "--heads", name, ref });
    const advertised = std.mem.sliceTo(ls, '\t');
    if (l.pending_push.len != 0 and eq(advertised, l.pending_push)) {
        l.pushed = l.pending_push;
        l.pending_push = "";
        return;
    }
    if (eq(advertised, l.pushed)) return;
    if (ls.len == 0) return ctx.fail("published branch {s} has been deleted remotely", .{l.branch});
    if (l.pushed.len == 0 and l.pending_push.len == 0) return ctx.fail("remote branch {s} already exists", .{l.branch});
    const tip = try fetchTip(ctx, name, l.branch);
    const local = try stack.branchTip(ctx, l.branch);
    const pending = l.pending_push.len != 0 and try git.capture(ctx, &.{ "merge-base", "--is-ancestor", l.pending_push, tip }) != null;
    if (!pending) {
        if (l.pushed.len == 0) return ctx.fail("remote branch {s} already exists", .{l.branch});
        if (!eq(tip, local) and try git.capture(ctx, &.{ "merge-base", "--is-ancestor", l.pushed, tip }) == null) return ctx.fail("remote history changed for {s}, inspect it before syncing", .{l.branch});
    }
    if (try git.capture(ctx, &.{ "merge-base", "--is-ancestor", tip, local }) == null) {
        if (try git.capture(ctx, &.{ "merge-base", "--is-ancestor", local, tip }) == null) return ctx.fail("local and remote changes diverged on {s}", .{l.branch});
        if (eq(current, l.branch)) {
            try stack.clean(ctx);
            try git.run(ctx, &.{ "merge", "--ff-only", tip });
        } else try git.run(ctx, &.{ "update-ref", ref, tip, local });
    }
    l.pushed = tip;
    l.pending_push = "";
}
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
pub fn prepare(ctx: *Ctx, args: *const Args, s: *stack.Stack, file: File, state: *stack.State, current: Str) !Str {
    if (args.has("skip-push")) return if (args.has("update-base")) stack.branchTip(ctx, s.base) else s.root;
    const r = try repo.resolve(ctx, args);
    const name = try remote(ctx, r);
    const key = try r.webUrl(ctx.alloc, "", .{});
    if (s.repository.len != 0 and !same(s.repository, key)) return ctx.fail("the stack belongs to another repository", .{});
    s.repository = key;
    var client = try r.client(ctx);
    try stack.checkWorktrees(ctx, s.layers, current);
    var completed: usize = 0;
    for (s.layers, 0..) |*l, i| {
        if (l.pull != 0) {
            const pr = try client.getValue(try r.path(ctx.alloc, "/pulls/{d}", .{l.pull}));
            if (!eq(shape.text(pr, "head.ref"), l.branch)) return ctx.fail("unexpected source branch on pull request #{d}", .{l.pull});
            if (shape.on(pr, "merged")) {
                if (i != completed or !eq(shape.text(pr, "base.ref"), s.base)) return ctx.fail("pull request #{d} merged out of order, inspect the stack", .{l.pull});
                if (!eq(l.pushed, try stack.branchTip(ctx, l.branch))) return ctx.fail("{s} has local changes since it was merged", .{l.branch});
                completed += 1;
                continue;
            }
        }
        try fastForward(ctx, name, l, current);
    }
    const root = if (completed != 0 or args.has("update-base")) try fetchTip(ctx, name, s.base) else s.root;
    if (completed != 0) {
        for (s.layers[0..completed]) |l| try ctx.out.print("Merged #{d}, keeping local branch {s}\n", .{ l.pull, l.branch });
        s.layers = s.layers[completed..];
        s.root = root;
    }
    try file.write(state.*);
    return root;
}
fn values(ctx: *Ctx, args: *const Args, key: Str) ![]const Str {
    var list: std.ArrayList(Str) = .empty;
    for (try args.all(ctx.alloc, key)) |item| {
        var it = std.mem.tokenizeScalar(u8, item, ',');
        while (it.next()) |v| try list.append(ctx.alloc, std.mem.trim(u8, v, " \t"));
    }
    return list.items;
}
fn template(ctx: *Ctx, args: *const Args) !Str {
    const name = args.get("template") orelse return "";
    const path = try std.fs.path.join(ctx.alloc, &.{ ctx.cwd orelse ".", name });
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, if (std.fs.path.isAbsolute(name)) name else path, ctx.alloc, .limited(1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => stack.capture(ctx, &.{ "show", try fmt(ctx.alloc, "HEAD:.forgejo/PULL_REQUEST_TEMPLATE/{s}.md", .{try common.fileName(ctx, name)}) }),
        else => return e,
    };
}
pub fn push(ctx: *Ctx, args: *const Args, s: *stack.Stack, file: File, state: *stack.State) !void {
    const r = try repo.resolve(ctx, args);
    const target = try remote(ctx, r);
    if (!same(s.repository, try r.webUrl(ctx.alloc, "", .{}))) return ctx.fail("repository changed during sync", .{});
    const create = !args.has("skip-mr-creation");
    const retarget = !args.has("skip-mr-retargeting");
    var client = try r.client(ctx);
    const preamble = if (create) try template(ctx, args) else "";
    const labels = if (create) try common.labelIds(ctx, &client, r, try values(ctx, args, "label")) else &.{};
    const assignees = try values(ctx, args, "assignee");
    const reviewers = try values(ctx, args, "reviewer");
    const pulls = if (create or retarget) try client.listValues(try r.path(ctx.alloc, "/pulls?state=open", .{}), std.math.maxInt(u32), null) else &.{};
    const full = try r.fullName(ctx.alloc);
    var cmd: std.ArrayList(Str) = .empty;
    try cmd.appendSlice(ctx.alloc, &.{ "push", "--atomic" });
    if (args.has("no-verify")) try cmd.append(ctx.alloc, "--no-verify");
    const tips = try ctx.alloc.alloc(Str, s.layers.len);
    for (s.layers, tips) |l, *tip| {
        tip.* = try stack.branchTip(ctx, l.branch);
        try cmd.append(ctx.alloc, try fmt(ctx.alloc, "--force-with-lease=refs/heads/{s}:{s}", .{ l.branch, l.pushed }));
    }
    try cmd.append(ctx.alloc, target);
    for (s.layers, tips) |l, tip| try cmd.append(ctx.alloc, try fmt(ctx.alloc, "{s}:refs/heads/{s}", .{ tip, l.branch }));
    for (s.layers, tips) |*l, tip| l.pending_push = tip;
    try file.write(state.*);
    try git.run(ctx, cmd.items);
    for (s.layers, tips) |*l, tip| {
        l.pushed = tip;
        l.pending_push = "";
    }
    try file.write(state.*);
    var base = s.base;
    for (s.layers, tips) |*l, tip| {
        defer base = l.branch;
        var existing: ?std.json.Value = null;
        for (pulls) |p| {
            if (!std.mem.eql(u8, shape.text(p, "head.ref"), l.branch) or !same(shape.text(p, "head.repo.full_name"), full)) continue;
            existing = p;
            l.pull = shape.int(p, "number");
            if (retarget and !std.mem.eql(u8, shape.text(p, "base.ref"), base))
                try client.sendNoContent(.PATCH, try r.path(ctx.alloc, "/pulls/{d}", .{shape.int(p, "number")}), .{ .base = base });
            break;
        } else if (create and l.pull == 0) {
            const title = try stack.capture(ctx, &.{ "log", "-1", "--format=%s", tip });
            const text = try stack.capture(ctx, &.{ "log", "-1", "--format=%b", tip });
            const body = if (preamble.len == 0) text else try fmt(ctx.alloc, "{s}\n\n{s}", .{ preamble, text });
            if (reviewers.len != 0 and l.pending_reviewers.len == 0) {
                l.pending_reviewers = reviewers;
                try file.write(state.*);
            }
            const made = try client.sendValue(.POST, try r.path(ctx.alloc, "/pulls", .{}), .{ .head = l.branch, .base = base, .title = title, .body = body, .labels = labels, .assignees = assignees });
            l.pull = shape.int(made, "number");
            try file.write(state.*);
            try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
        }
        if (create and l.pending_reviewers.len != 0) {
            var missing: std.ArrayList(Str) = .empty;
            for (l.pending_reviewers) |user| {
                if (existing) |pr| {
                    for (shape.elements(pr, "requested_reviewers")) |account| {
                        if (same(shape.text(account, "login"), user)) break;
                    } else try missing.append(ctx.alloc, user);
                } else try missing.append(ctx.alloc, user);
            }
            if (missing.items.len != 0) try client.sendNoContent(.POST, try r.path(ctx.alloc, "/pulls/{d}/requested_reviewers", .{l.pull}), .{ .reviewers = missing.items });
            l.pending_reviewers = &.{};
            try file.write(state.*);
        }
    }
}
