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
const accounts = @import("gt_accounts.zig");
const repos = @import("gt_repo.zig");
const config = @import("../config.zig");
const git = @import("../git.zig");
const same = std.ascii.eqlIgnoreCase;

pub const answers = [_]Tool.Answer{
    .{ .path = "repo clone", .takes = &(accounts.item_flags ++ [_][]const u8{ "depth", "no-upstream", "upstream-remote-name", "find-instance" }), .run = clone },
    .{ .path = "repo fork", .takes = &(common.write_flags ++ [_][]const u8{ "add-remote", "clone", "fork-name", "org", "remote-name" }), .run = fork },
    .{ .path = "repo sync", .takes = &(common.write_flags ++ [_][]const u8{"branch"}), .run = sync },
};

pub fn remoteName(ctx: *Ctx, s: []const u8) ![]const u8 {
    if (!code.validRef(s) or std.mem.indexOfScalar(u8, s, '/') != null) return common.usage(ctx, "invalid remote name", .{});
    return s;
}

pub fn cloneUrl(c: Clone, item: json.Value) ![]const u8 {
    const h = c.place.client.host;
    const ssh = h.git_protocol == .ssh and c.ctx.getenv("GITEA_TOKEN") == null;
    const url = shape.text(item, if (ssh) "ssh_url" else "clone_url");
    const u = git.parseRemoteUrl(url) orelse return c.ctx.fail("invalid clone URL", .{});
    if (!target.segment(u.owner) or !target.segment(u.repo) or u.ssh != ssh or !same(shape.text(item, "full_name"), try std.mem.join(c.ctx.alloc, "/", &.{ u.owner, u.repo }))) return c.ctx.fail("clone URL does not match the repository", .{});
    if (ssh) {
        if (!h.matches(u.host) or url[0] == '-' or std.mem.indexOfAny(u8, url, " \r\n\t") != null or std.mem.indexOf(u8, url, "::") != null) return c.ctx.fail("unexpected SSH remote", .{});
    } else {
        const base = try h.webBase(c.ctx.alloc);
        const canonical = try std.mem.join(c.ctx.alloc, "/", &.{ base, u.owner, u.repo });
        if (!same(url, canonical) and !same(url, try std.mem.concat(c.ctx.alloc, u8, &.{ canonical, ".git" }))) return c.ctx.fail("unexpected HTTP remote", .{});
    }
    return url;
}

pub fn checkout(c: Clone, inv: *const Invocation, item: json.Value, dir: []const u8, upstream: ?[]const u8) !void {
    const ctx = c.ctx;
    const url = try cloneUrl(c, item);
    if (code.blank(dir)) return common.usage(ctx, "missing clone directory", .{});
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(ctx.alloc, &.{ "clone", "--quiet" });
    if ((try code.whole(ctx, inv, "depth") orelse 0) > 0) try args.appendSlice(ctx.alloc, &.{ "--depth", inv.get("depth").? });
    try args.appendSlice(ctx.alloc, inv.gitflags);
    try args.appendSlice(ctx.alloc, &.{ "--", url, dir });
    const result = try c.execAt(args.items, true);
    if (result.code != 0) return c.failure(args.items, result);
    const remote = upstream orelse return;
    const parent = shape.at(item, "parent");
    if (parent != .object or !shape.on(item, "fork")) return;
    const parent_url = try cloneUrl(c, parent);
    const add = try c.execAt(&.{ "-C", dir, "remote", "add", "-f", "--", remote, parent_url }, true);
    if (add.code != 0) return c.failure(&.{"remote"}, add);
    const branch = shape.text(item, "default_branch");
    if (!code.validRef(branch)) return;
    const ref = try std.mem.join(ctx.alloc, "/", &.{ remote, branch });
    if (try c.succeeds(&.{ "-C", dir, "show-ref", "--verify", "--quiet", try std.mem.concat(ctx.alloc, u8, &.{ "refs/remotes/", ref }) })) {
        const origin = try c.read(&.{ "-C", dir, "config", "--get", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch}) }) orelse return;
        try c.run(&.{ "-C", dir, "config", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.pushRemote", .{branch}), origin });
        try c.run(&.{ "-C", dir, "branch", "--set-upstream-to", ref, "--", branch });
    }
}

fn locate(ctx: *Ctx, inv: *const Invocation) !target.Place {
    const raw = inv.arg(0).?;
    if (!inv.on("find-instance")) return target.repository(ctx, inv, raw);
    if (inv.given("host")) return common.usage(ctx, "choose --host or --find-instance", .{});
    const spec = @import("../repo.zig").parseSpec(raw);
    if (target.instance(ctx, inv) != null or (spec != null and spec.?.host != null)) return target.repository(ctx, inv, raw);
    var found: ?target.Place = null;
    for ((try config.load(ctx)).hosts) |h| {
        if (!h.active) continue;
        const full = if (spec != null) raw else try std.mem.join(ctx.alloc, "/", &.{ h.user orelse continue, raw });
        var t = try target.repository(ctx, inv, try std.mem.join(ctx.alloc, "/", &.{ h.name, full }));
        if (!try code.exists(&t, try t.repo.path(ctx.alloc, "", .{}))) continue;
        if (found != null) return common.usage(ctx, "repository exists on several instances, specify --host", .{});
        found = t;
    }
    return found orelse ctx.fail("no configured instance has that repository", .{});
}

fn clone(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if ((try code.whole(ctx, inv, "depth") orelse 0) < 0) return common.usage(ctx, "--depth must be nonnegative", .{});
    if (inv.on("no-upstream") and inv.given("upstream-remote-name")) return common.usage(ctx, "conflicting upstream options", .{});
    const upstream = try remoteName(ctx, inv.get("upstream-remote-name") orelse "upstream");
    if (inv.given("upstream-remote-name") and eql(u8, upstream, "origin")) return common.usage(ctx, "upstream and origin need different names", .{});
    var t = try locate(ctx, inv);
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    if (!same(shape.text(item, "full_name"), try t.repo.fullName(ctx.alloc))) return ctx.fail("unexpected repository", .{});
    try checkout(.{ .ctx = ctx, .place = &t }, inv, item, inv.arg(1) orelse t.repo.name, if (inv.on("no-upstream")) null else upstream);
    return accounts.changed(&p, item, shapes.repository_fields);
}

fn fork(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const add = inv.on("add-remote");
    if ((add and inv.on("clone")) or (!add and inv.given("remote-name")) or (!inv.on("clone") and inv.gitflags.len > 0)) return common.usage(ctx, "invalid fork checkout options", .{});
    const remote = try remoteName(ctx, inv.get("remote-name") orelse "origin");
    const org = try code.notBlank(ctx, inv, "org");
    const name = if (inv.get("fork-name")) |s| try repos.checkedName(ctx, s) else null;
    var t = try repos.selected(ctx, inv);
    const c = Clone{ .ctx = ctx, .place = &t };
    const owner = org orelse try target.me(ctx, &t.client);
    if (!target.segment(owner) or same(owner, t.repo.owner)) return common.usage(ctx, "a fork needs a different owner", .{});
    var rename = false;
    const full = try std.mem.join(ctx.alloc, "/", &.{ owner, name orelse t.repo.name });
    var reuse = false;
    if (add) {
        _ = try c.requireBaseRemote(inv);
        for (try git.remotes(ctx)) |r| {
            if (same(try c.remoteRepository(r.name) orelse "", full)) reuse = true;
            if (!eql(u8, r.name, remote)) continue;
            if (reuse and same(try c.remoteRepository(remote) orelse "", full)) continue;
            if (inv.given("remote-name") or !try c.owns(remote) or try c.succeeds(&.{ "remote", "get-url", "upstream" })) return ctx.fail("remote already exists", .{});
            rename = true;
        }
    }
    const existing = try code.find(&t, try std.mem.concat(ctx.alloc, u8, &.{ "/repos/", full }));
    const item = if (existing) |v| blk: {
        if (!same(shape.text(v, "parent.full_name"), try c.baseName())) return ctx.fail("the destination already exists", .{});
        break :blk v;
    } else try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/forks", .{}), .{ .organization = org, .name = name });
    if (!same(shape.text(item, "full_name"), full)) return ctx.fail("server returned a different fork", .{});
    if (inv.on("clone")) try checkout(c, inv, item, name orelse t.repo.name, "upstream");
    if (add and !reuse) {
        const url = try cloneUrl(c, item);
        if (rename) try c.run(&.{ "remote", "rename", "origin", "upstream" });
        errdefer if (rename) c.run(&.{ "remote", "rename", "upstream", "origin" }) catch {};
        try c.run(&.{ "remote", "add", "--", remote, url });
    }
    return accounts.created(&p, item, shapes.repository_fields, shape.text(item, "html_url"));
}

const sync_fields = shape.sorted(&.{ .{ .name = "branch" }, .{ .name = "commit" }, .{ .name = "previous" }, .{ .name = "remote" } });
fn sync(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const wanted = try code.notBlank(ctx, inv, "branch");
    if (wanted) |b| try code.requireRefs(ctx, "branch", &.{b});
    var t = try repos.selected(ctx, inv);
    const c = Clone{ .ctx = ctx, .place = &t };
    const inside = try c.inside();
    const remote = if (inside) try c.baseRemote(inv) else null;
    var row: json.ObjectMap = .empty;
    if (remote == null) {
        if (inside and inv.arg(0) == null) return common.usage(ctx, "no matching remote", .{});
        const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
        if (!shape.on(item, "mirror")) {
            if (shape.on(item, "fork")) return ctx.fail("Forgejo cannot sync a fork through the API, use a clone", .{});
            return common.usage(ctx, "sync requires a clone or mirror", .{});
        }
        if (wanted != null) return common.usage(ctx, "a mirror syncs all branches", .{});
        _ = try t.client.call(.POST, try t.repo.path(ctx.alloc, "/mirror-sync", .{}), .{});
        const source = shape.text(item, "original_url");
        if (std.mem.indexOfAny(u8, source, "@?#") == null) try row.put(ctx.alloc, "remote", shapes.string(source));
    } else {
        const r = remote.?;
        const b = wanted orelse shape.text(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "default_branch");
        if (!try c.validBranch(b) or !try c.owns(r)) return ctx.fail("invalid branch or remote", .{});
        const ref = try std.mem.concat(ctx.alloc, u8, &.{ "refs/heads/", b });
        const checked = eql(u8, b, try Clone.currentBranch(ctx) orelse "");
        if ((checked and try c.dirty()) or (!checked and try c.worktreeOf(b) != null)) return ctx.fail("branch has local work or is checked out elsewhere", .{});
        const old = try c.commitOf("{s}", .{ref}) orelse "";
        try c.reach(r, &.{ "fetch", "--quiet", "--no-tags", "--", r, ref });
        var tip = try c.commitOf("FETCH_HEAD", .{}) orelse return ctx.fail("missing fetched head", .{});
        if (old.len > 0 and !try c.isAncestor(old, tip)) {
            if (!try c.isAncestor(tip, old)) return ctx.fail("branch has diverged", .{});
            tip = old;
        }
        if (!eql(u8, old, tip)) {
            if (checked) {
                if (!eql(u8, b, try Clone.currentBranch(ctx) orelse "") or !eql(u8, old, try c.commitOf("HEAD", .{}) orelse "") or try c.dirty()) return ctx.fail("checkout changed during sync", .{});
                try c.run(&.{ "merge", "--quiet", "--ff-only", "--no-overwrite-ignore", "--no-edit", tip });
            } else {
                if (try c.worktreeOf(b) != null) return ctx.fail("branch now checked out elsewhere", .{});
                try c.run(&.{ "update-ref", ref, tip, old });
            }
            if (old.len == 0) {
                try c.record(b, "remote", r);
                try c.record(b, "merge", ref);
            }
        }
        try row.put(ctx.alloc, "branch", shapes.string(b));
        try row.put(ctx.alloc, "remote", shapes.string(r));
        try row.put(ctx.alloc, "previous", shapes.string(old));
        try row.put(ctx.alloc, "commit", shapes.string(tip));
    }
    return accounts.changed(&p, .{ .object = row }, sync_fields);
}
