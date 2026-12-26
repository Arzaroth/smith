//! The clone that gt's pull request commands work in: what its branches and
//! remotes say about pull requests, and git run with the login's credentials.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const git = @import("../git.zig");
const common = @import("gt_common.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");

const Clone = @This();
const eql = std.mem.eql;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

ctx: *Ctx,
place: *target.Place,

/// What `gt pr checkout` records about a branch, by the names gt uses.
pub const number_key = "gitea-cli-pr";
pub const base_remote_key = "gitea-cli-base-remote";
pub const head_key = "gitea-cli-pr-head";

pub const Result = struct { code: u8, out: []const u8, err: []const u8 };

pub fn exec(ctx: *Ctx, args: []const []const u8, env: *const std.process.Environ.Map) !Result {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(ctx.alloc, "git");
    if (ctx.cwd) |d| try argv.appendSlice(ctx.alloc, &.{ "-C", d });
    try argv.appendSlice(ctx.alloc, args);
    const r = ctx.run(.{ .argv = argv.items, .environ_map = env }) catch |e| return ctx.fail("cannot run git: {t}", .{e});
    return .{
        .code = if (r.term == .exited) r.term.exited else 255,
        .out = std.mem.trim(u8, r.stdout, " \r\n\t"),
        .err = std.mem.trim(u8, r.stderr, " \r\n\t"),
    };
}

/// Trimmed output, or null when git exits with a failure.
pub fn read(c: *const Clone, args: []const []const u8) !?[]const u8 {
    return git.capture(c.ctx, args);
}

pub fn succeeds(c: *const Clone, args: []const []const u8) !bool {
    return (try exec(c.ctx, args, c.ctx.env)).code == 0;
}

pub fn failure(c: *const Clone, args: []const []const u8, r: Result) Ctx.Error {
    for (args) |a| if (a.len > 0 and a[0] != '-') return c.ctx.fail("git {s} failed: {s}", .{ a, if (r.err.len > 0) r.err else r.out });
    return c.ctx.fail("git failed: {s}", .{r.err});
}

/// Changes the clone; a failure is reported in git's words.
pub fn run(c: *const Clone, args: []const []const u8) !void {
    const r = try exec(c.ctx, args, c.ctx.env);
    if (r.code != 0) return c.failure(args, r);
}

/// Like `run`, for commands that reach `remote`.
pub fn reach(c: *const Clone, remote: []const u8, args: []const []const u8) !void {
    const r = try c.tryReach(remote, args);
    if (r.code != 0) return c.failure(args, r);
}

/// The token goes in the child's environment, where other users cannot read
/// it, unlike an argument.
pub fn tryReach(c: *const Clone, remote: []const u8, args: []const []const u8) !Result {
    return c.execAt(args, try c.remoteRepository(remote) != null);
}

pub fn execAt(c: *const Clone, args: []const []const u8, authenticated: bool) !Result {
    const ctx = c.ctx;
    var env = try ctx.env.clone(ctx.alloc);
    if (env.get("GIT_TERMINAL_PROMPT") == null and !ctx.interactive()) try env.put("GIT_TERMINAL_PROMPT", "0");
    if (c.place.client.host.token) |token| if (authenticated) {
        const count = std.fmt.parseInt(usize, env.get("GIT_CONFIG_COUNT") orelse "0", 10) catch 0;
        const plain = try std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ c.place.client.host.user orelse "smith", token });
        const encoded = try ctx.alloc.alloc(u8, std.base64.standard.Encoder.calcSize(plain.len));
        _ = std.base64.standard.Encoder.encode(encoded, plain);
        try env.put(try std.fmt.allocPrint(ctx.alloc, "GIT_CONFIG_KEY_{d}", .{count}), try std.fmt.allocPrint(ctx.alloc, "http.{s}/.extraHeader", .{try c.place.client.host.webBase(ctx.alloc)}));
        try env.put(try std.fmt.allocPrint(ctx.alloc, "GIT_CONFIG_VALUE_{d}", .{count}), try std.fmt.allocPrint(ctx.alloc, "Authorization: Basic {s}", .{encoded}));
        try env.put("GIT_CONFIG_COUNT", try std.fmt.allocPrint(ctx.alloc, "{d}", .{count + 1}));
    };
    return exec(ctx, args, &env);
}

pub fn inside(c: *const Clone) !bool {
    return eql(u8, try c.read(&.{ "rev-parse", "--is-inside-work-tree" }) orelse "", "true");
}

pub fn requireInside(c: *const Clone, comptime what: []const u8) !void {
    if (!try c.inside()) return common.usage(c.ctx, what ++ " requires a local clone; run it in one or select one with --cwd", .{});
}

/// The checked-out branch. `--short` would answer `heads/NAME` for a branch
/// that shares its name with a tag.
pub fn currentBranch(ctx: *Ctx) !?[]const u8 {
    const ref = try git.capture(ctx, &.{ "symbolic-ref", "--quiet", "HEAD" }) orelse return null;
    return if (std.mem.startsWith(u8, ref, "refs/heads/")) ref["refs/heads/".len..] else null;
}

pub fn commitOf(c: *const Clone, comptime fmt: []const u8, args: anytype) !?[]const u8 {
    return c.read(&.{ "rev-parse", "--verify", "--quiet", try std.fmt.allocPrint(c.ctx.alloc, fmt ++ "^{{commit}}", args) });
}

pub fn isAncestor(c: *const Clone, older: []const u8, newer: []const u8) !bool {
    return c.succeeds(&.{ "merge-base", "--is-ancestor", older, newer });
}

pub fn dirty(c: *const Clone) !bool {
    const status = try c.read(&.{ "status", "--porcelain=v1", "--untracked-files=no" }) orelse return c.ctx.fail("could not read the state of the working tree", .{});
    return status.len > 0;
}

pub fn validBranch(c: *const Clone, name: []const u8) !bool {
    return name.len > 0 and name[0] != '-' and try c.succeeds(&.{ "check-ref-format", try std.fmt.allocPrint(c.ctx.alloc, "refs/heads/{s}", .{name}) });
}

pub const Branch = struct {
    name: []const u8,
    /// The remote and branch it tracks; empty when it tracks nothing, or a
    /// local branch.
    remote: []const u8 = "",
    merge: []const u8 = "",
    push_remote: []const u8 = "",
    /// The pull request it was checked out from, and the remote of that pull
    /// request's repository.
    number: ?u64 = null,
    base_remote: []const u8 = "",
};

pub fn setting(c: *const Clone, branch: []const u8, key: []const u8) ![]const u8 {
    return try c.read(&.{ "config", "--get", try std.fmt.allocPrint(c.ctx.alloc, "branch.{s}.{s}", .{ branch, key }) }) orelse "";
}

pub fn record(c: *const Clone, branch: []const u8, key: []const u8, value: []const u8) !void {
    try c.run(&.{ "config", try std.fmt.allocPrint(c.ctx.alloc, "branch.{s}.{s}", .{ branch, key }), value });
}

pub fn forget(c: *const Clone, branch: []const u8, key: []const u8) !void {
    _ = try c.succeeds(&.{ "config", "--unset", try std.fmt.allocPrint(c.ctx.alloc, "branch.{s}.{s}", .{ branch, key }) });
}

pub fn branchConfig(c: *const Clone, name: []const u8) !Branch {
    var b: Branch = .{ .name = name, .remote = try c.setting(name, "remote"), .push_remote = try c.setting(name, "pushRemote"), .base_remote = try c.setting(name, base_remote_key) };
    if (b.push_remote.len == 0) b.push_remote = try c.read(&.{ "config", "--get", "remote.pushDefault" }) orelse "";
    if (eql(u8, b.remote, ".")) b.remote = "";
    if (b.remote.len > 0) b.merge = trimPrefix(try c.setting(name, "merge"), "refs/heads/");
    const n = std.fmt.parseInt(u64, try c.setting(name, number_key), 10) catch 0;
    if (n > 0) b.number = n;
    return b;
}

pub fn trimPrefix(s: []const u8, prefix: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, s, prefix)) s[prefix.len..] else s;
}

pub const Destination = struct { remote: []const u8, branch: []const u8 };

pub fn pushTarget(c: *const Clone, b: Branch) !Destination {
    const push = try std.fmt.allocPrint(c.ctx.alloc, "{s}@{{push}}", .{b.name});
    if (try c.read(&.{ "rev-parse", "--symbolic-full-name", "--verify", "--quiet", "--end-of-options", push })) |ref| if (std.mem.startsWith(u8, ref, "refs/remotes/")) {
        const dest = ref["refs/remotes/".len..];
        for ([_][]const u8{ b.push_remote, b.remote }) |name| {
            if (name.len > 0 and dest.len > name.len + 1 and std.mem.startsWith(u8, dest, name) and dest[name.len] == '/')
                return .{ .remote = name, .branch = dest[name.len + 1 ..] };
        }
        if (std.mem.indexOfScalar(u8, dest, '/')) |i| return .{ .remote = dest[0..i], .branch = dest[i + 1 ..] };
    };
    if (b.push_remote.len > 0 and !eql(u8, b.push_remote, ".")) return .{ .remote = b.push_remote, .branch = b.name };
    return .{ .remote = b.remote, .branch = b.merge };
}

/// `OWNER/NAME` of a URL on this server.
fn located(c: *const Clone, url: []const u8) !?[]const u8 {
    if (!git.rootRemote(url)) return null;
    const u = git.parseRemoteUrl(url) orelse return null;
    const h = c.place.client.host;
    if (u.ssh) {
        if (!h.matches(u.host)) return null;
    } else {
        if (!eqlIgnoreCase(h.name, u.host) or !eqlIgnoreCase(h.scheme, u.scheme)) return null;
    }
    if (!target.segment(u.owner) or !target.segment(u.repo)) return null;
    return try std.fmt.allocPrint(c.ctx.alloc, "{s}/{s}", .{ u.owner, u.repo });
}

/// The repository of this server that a remote fetches from.
pub fn remoteRepository(c: *const Clone, name: []const u8) !?[]const u8 {
    if (name.len == 0) return null;
    for (try git.remotes(c.ctx)) |r| if (eql(u8, r.name, name)) return c.located(r.url);
    return null;
}

/// The repository of this server that a remote pushes to; null when it has
/// several that differ.
pub fn pushRepository(c: *const Clone, name: []const u8) !?[]const u8 {
    return c.pushTargetRepository(name, false);
}

fn pushTargetRepository(c: *const Clone, name: []const u8, verify_ssh: bool) !?[]const u8 {
    if (name.len == 0) return null;
    const urls = try c.read(&.{ "remote", "get-url", "--push", "--all", "--", name }) orelse return null;
    var found: ?[]const u8 = null;
    var lines = std.mem.tokenizeScalar(u8, urls, '\n');
    while (lines.next()) |url| {
        const this = try c.located(url) orelse return null;
        if (verify_ssh) {
            const parsed = git.parseRemoteUrl(url) orelse return null;
            if (parsed.ssh) {
                const path = try std.fmt.allocPrint(c.ctx.alloc, "/repos/{s}", .{this});
                const repo = try c.place.client.getValue(path);
                const ssh = @import("shape.zig").text(repo, "ssh_url");
                const trusted = git.parseRemoteUrl(ssh) orelse return null;
                if (!trusted.ssh or !git.rootRemote(ssh) or trusted.ssh_port != parsed.ssh_port or
                    !eqlIgnoreCase(trusted.host, parsed.host) or !eqlIgnoreCase(trusted.owner, parsed.owner) or
                    !eqlIgnoreCase(trusted.repo, parsed.repo)) return null;
            }
        }
        if (found) |f| if (!eqlIgnoreCase(f, this)) return null;
        found = this;
    }
    return found;
}

pub fn fetchCommit(c: *const Clone, remote: []const u8, mode: enum { isolated, tracking }, source: []const u8) ![]const u8 {
    if (!try c.owns(remote)) return c.ctx.fail("the base remote changed", .{});
    const ref = try std.mem.concat(c.ctx.alloc, u8, &.{ "refs/smith/fetch/", try c.ctx.nonce() });
    const spec = try std.mem.concat(c.ctx.alloc, u8, &.{ source, ":", ref });
    try c.reach(remote, if (mode == .isolated)
        &.{ "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--refmap=", "--", remote, spec }
    else
        &.{ "fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--", remote, spec });
    const sha = try c.commitOf("{s}", .{ref}) orelse return c.ctx.fail("missing fetched commit", .{});
    try c.run(&.{ "update-ref", "-d", ref, sha });
    return sha;
}

pub fn checkPush(c: *const Clone, remote: []const u8, expected: []const u8) !void {
    const destination = try c.pushTargetRepository(remote, true) orelse "";
    if (!eqlIgnoreCase(destination, expected)) return c.ctx.fail("Git remote \"{s}\" does not push exclusively to {s}", .{ remote, expected });
}

pub fn owns(c: *const Clone, remote: []const u8) !bool {
    return c.is(try c.remoteRepository(remote) orelse return false);
}

pub fn baseName(c: *const Clone) ![]const u8 {
    return c.place.repo.fullName(c.ctx.alloc);
}

pub fn is(c: *const Clone, repository: []const u8) !bool {
    return eqlIgnoreCase(repository, try c.baseName());
}

pub const BaseRemote = union(enum) { one: []const u8, none, several: []const []const u8 };

/// The remote that is the pull request's repository: `--remote`, else the
/// one the branch tracks, `upstream`, `origin` or the only one.
pub fn findBaseRemote(c: *const Clone, inv: *const surface.Invocation) !BaseRemote {
    if (inv.get("remote")) |name| return if (try c.owns(name)) .{ .one = name } else .none;
    var matching: std.ArrayList([]const u8) = .empty;
    for (try git.remotes(c.ctx)) |r| {
        const repository = try c.located(r.url) orelse continue;
        if (try c.is(repository)) try matching.append(c.ctx.alloc, r.name);
    }
    if (matching.items.len == 0) return .none;
    const tracked = if (try currentBranch(c.ctx)) |b| try c.setting(b, "remote") else "";
    for ([_][]const u8{ tracked, "upstream", "origin" }) |name| if (surface.contains(matching.items, name)) return .{ .one = name };
    return if (matching.items.len == 1) .{ .one = matching.items[0] } else .{ .several = matching.items };
}

pub fn baseRemote(c: *const Clone, inv: *const surface.Invocation) !?[]const u8 {
    return switch (try c.findBaseRemote(inv)) {
        .one => |name| name,
        else => null,
    };
}

pub fn requireBaseRemote(c: *const Clone, inv: *const surface.Invocation) ![]const u8 {
    const name = try c.baseName();
    switch (try c.findBaseRemote(inv)) {
        .one => |remote| return remote,
        .none => {
            if (inv.get("remote")) |remote| return common.usage(c.ctx, "Git remote \"{s}\" does not point at {s}", .{ remote, name });
            return common.usage(c.ctx, "no Git remote points at {s}; add one or run this in a clone of it", .{name});
        },
        .several => |names| return common.usage(c.ctx, "several Git remotes point at {s} ({s}); choose one with --remote", .{ name, try std.mem.join(c.ctx.alloc, ", ", names) }),
    }
}

/// Where a branch is checked out, if it is in any worktree.
pub fn worktreeOf(c: *const Clone, branch: []const u8) !?[]const u8 {
    const listing = try c.read(&.{ "worktree", "list", "--porcelain" }) orelse return null;
    const wanted = try std.fmt.allocPrint(c.ctx.alloc, "branch refs/heads/{s}", .{branch});
    var path: []const u8 = "";
    var lines = std.mem.splitScalar(u8, listing, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "worktree ")) path = line["worktree ".len..];
        if (eql(u8, line, wanted)) return path;
    }
    return null;
}

fn switchAway(c: *const Clone, branch: []const u8, remote: []const u8) !void {
    if (try c.commitOf("refs/heads/{s}", .{branch}) != null) {
        if (try c.worktreeOf(branch) != null) return c.run(&.{ "switch", "--quiet", "--detach", try std.fmt.allocPrint(c.ctx.alloc, "refs/heads/{s}", .{branch}) });
        return c.run(&.{ "switch", "--quiet", "--", branch });
    }
    const own = try std.fmt.allocPrint(c.ctx.alloc, "refs/remotes/{s}/{s}", .{ remote, branch });
    if (remote.len == 0 or try c.commitOf("{s}", .{own}) == null)
        return c.ctx.fail("branch {s} is not here; fetch it from {s} first", .{ branch, remote });
    try c.run(&.{ "switch", "--quiet", "--track", "--create", branch, own });
}

pub const Removed = struct { switched: bool, tracked: []const u8 };

/// Deletes a local branch, first leaving it for `base` when it is checked out.
pub fn deleteBranch(c: *const Clone, branch: []const u8, base: []const u8, base_remote: []const u8) !Removed {
    if (eql(u8, branch, base)) return c.ctx.fail("refusing to delete {s}, the branch to return to", .{base});
    if (!try c.validBranch(branch) or !try c.validBranch(base)) return c.ctx.fail("refusing branch names that git would not take", .{});
    if (try c.dirty()) return c.ctx.fail("the working tree has changes; commit or stash them first", .{});
    const here = eql(u8, try currentBranch(c.ctx) orelse "", branch);
    if (here) try c.switchAway(base, base_remote);
    const tracked = try c.setting(branch, "remote");
    try c.run(&.{ "branch", "--quiet", "-D", "--", branch });
    return .{ .switched = here, .tracked = tracked };
}

/// Drops a remote that a checkout added for a fork once nothing tracks it.
pub fn dropCheckoutRemote(c: *const Clone, remote: []const u8) !bool {
    if (!std.mem.startsWith(u8, remote, "pulls/")) return false;
    if (try c.read(&.{ "config", "--get-regexp", "^branch\\..*\\.remote$" })) |all| {
        var lines = std.mem.tokenizeScalar(u8, all, '\n');
        while (lines.next()) |line| if (std.mem.indexOfScalar(u8, line, ' ')) |i| if (eql(u8, line[i + 1 ..], remote)) return false;
    }
    return c.succeeds(&.{ "remote", "remove", remote });
}

/// Brings the checked-out `branch` up to the remote's, when that is a
/// fast-forward; anything else is a warning.
pub fn fastForward(c: *const Clone, branch: []const u8, remote: []const u8) !void {
    const ctx = c.ctx;
    if (!eql(u8, try currentBranch(ctx) orelse "", branch)) return;
    const ref = try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{branch});
    const fetched = try c.tryReach(remote, &.{ "fetch", "--quiet", "--no-tags", "--", remote, ref });
    if (fetched.code != 0) return common.warn(ctx, "Did not fast-forward {s}: {s}", .{ branch, fetched.err });
    const merged = try exec(ctx, &.{ "merge", "--quiet", "--ff-only", "--no-edit", "FETCH_HEAD" }, ctx.env);
    if (merged.code != 0) try common.warn(ctx, "Did not fast-forward {s}: {s}", .{ branch, merged.err });
}
