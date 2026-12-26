//! What gt's pull request commands share: which pull request is meant, its
//! reviews, printing it and deleting its branch.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const Clone = @import("gt_pull_git.zig");
const common = @import("gt_common.zig");
const repo = @import("../repo.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const eql = std.mem.eql;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

pub const everything = std.math.maxInt(u32);

pub const Selected = struct { place: target.Place, number: u64 };

/// Pull requests from a branch: of any repository, of an owner's, or of one
/// repository.
const FromBranch = struct {
    source: []const u8,
    branch: []const u8,

    pub fn keep(f: FromBranch, v: json.Value) !bool {
        if (!eql(u8, shapes.headName(v), f.branch)) return false;
        const from = shapes.headRepository(v);
        const owner = from[0 .. std.mem.indexOfScalar(u8, from, '/') orelse from.len];
        return f.source.len == 0 or eqlIgnoreCase(f.source, owner) or eqlIgnoreCase(f.source, from);
    }
};

/// The argument as a reference; null when it can only be a branch.
pub fn referenceOf(ctx: *Ctx, arg: []const u8) !?common.Reference {
    if (common.reference(arg)) |ref| return ref;
    if (std.mem.indexOf(u8, arg, "://") == null) {
        const hash = std.mem.indexOfScalar(u8, arg, '#');
        const named = if (hash) |i| i > 0 and std.mem.indexOfScalar(u8, arg[0..i], '/') == null else true;
        if (named) if (std.fmt.parseInt(i64, arg, 10)) |_| {} else |_| return null;
    }
    return common.usage(ctx, "invalid pull request \"{s}\": use a number, #number, OWNER/REPO#number or URL", .{arg});
}

/// The pull request an argument names: a number, a URL, a branch or
/// `OWNER:BRANCH`; without one, that of the checked-out branch. `closed` lets
/// a branch name its last closed pull request when none is open.
pub fn select(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8, closed: bool) !Selected {
    const raw = arg orelse {
        if (inv.given("repo")) return common.usage(ctx, "{s} requires a pull request number, URL or branch with --repo", .{inv.path()});
        return ofCurrentBranch(ctx, inv, closed);
    };
    if (std.mem.trim(u8, raw, " \t").len == 0) return common.usage(ctx, "pull request cannot be empty", .{});
    if (try referenceOf(ctx, raw)) |ref| return .{ .place = try target.repository(ctx, inv, ref.repo), .number = ref.number };
    var t = try target.repository(ctx, inv, null);
    const colon = std.mem.indexOfScalar(u8, raw, ':');
    const from: FromBranch = .{ .source = if (colon) |i| raw[0..i] else "", .branch = if (colon) |i| raw[i + 1 ..] else raw };
    if (try openFrom(ctx, &t, from)) |n| return .{ .place = t, .number = n };
    if (closed) if (try closedFrom(ctx, &t, from, "")) |n| return .{ .place = t, .number = n };
    return noneFor(ctx, &t, raw);
}

fn noneFor(ctx: *Ctx, t: *target.Place, branch: []const u8) Ctx.Error {
    return ctx.fail("no open pull request for branch \"{s}\" in {s}/{s}; pass a number, URL or branch", .{ branch, t.repo.owner, t.repo.name });
}

fn openFrom(ctx: *Ctx, t: *target.Place, from: FromBranch) !?u64 {
    const found = try t.client.listMatching(try t.repo.path(ctx.alloc, "/pulls?state=open", .{}), everything, null, from);
    if (found.len == 0) return null;
    if (found.len == 1) return numberOf(found[0]);
    var numbers: std.ArrayList(u8) = .empty;
    for (found, 0..) |v, i| try numbers.print(ctx.alloc, "{s}#{d}", .{ if (i > 0) ", " else "", numberOf(v) });
    return ctx.fail("branch \"{s}\" has several open pull requests in {s}/{s} ({s}); pass a number", .{ from.branch, t.repo.owner, t.repo.name, numbers.items });
}

fn closedFrom(ctx: *Ctx, t: *target.Place, from: FromBranch, fallback: []const u8) !?u64 {
    const Either = struct {
        first: FromBranch,
        second: ?FromBranch,

        pub fn keep(f: @This(), v: json.Value) !bool {
            return try f.first.keep(v) or (f.second != null and try f.second.?.keep(v));
        }
    };
    const path = try t.repo.path(ctx.alloc, "/pulls?state=closed&sort=recentupdate", .{});
    const either: Either = .{ .first = from, .second = if (fallback.len > 0) .{ .source = try t.repo.fullName(ctx.alloc), .branch = fallback } else null };
    if (either.second == null) {
        const found = try t.client.listMatching(path, 1, null, from);
        return if (found.len > 0) numberOf(found[0]) else null;
    }
    const found = try t.client.listMatching(path, everything, null, either);
    for (found) |v| if (try from.keep(v)) return numberOf(v);
    return if (found.len > 0) numberOf(found[0]) else null;
}

pub fn numberOf(item: json.Value) u64 {
    return @intCast(@max(0, shape.int(item, "number")));
}

fn ofCurrentBranch(ctx: *Ctx, inv: *const Invocation, closed: bool) !Selected {
    const name = try Clone.currentBranch(ctx) orelse return common.usage(ctx, "not on a branch; pass a pull request number, URL or branch", .{});
    var t = try target.repository(ctx, inv, null);
    const clone: Clone = .{ .ctx = ctx, .place = &t };
    const branch = try clone.branchConfig(name);
    var recorded: ?u64 = null;
    if (branch.number) |n| if (branch.base_remote.len == 0 or try clone.owns(branch.base_remote)) {
        const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}), .{});
        if (!r.ok() or eql(u8, shape.text(try t.client.parseValue(r.body), "state"), "open")) return .{ .place = t, .number = n };
        recorded = n;
    };
    const own = try clone.baseName();
    const push = try clone.pushTarget(branch);
    const push_repo = try clone.pushRepository(push.remote);
    if (push_repo) |from| if (push.branch.len > 0) if (try openFrom(ctx, &t, .{ .source = from, .branch = push.branch })) |n| return .{ .place = t, .number = n };
    // A fork may use the same branch name, so a bare one only counts for the
    // repository's own pull requests.
    if (try openFrom(ctx, &t, .{ .source = own, .branch = name })) |n| return .{ .place = t, .number = n };
    if (recorded) |n| return .{ .place = t, .number = n };
    if (branch.number == null and std.mem.startsWith(u8, name, "pr/")) if (std.fmt.parseInt(u64, name[3..], 10)) |n| {
        if (n > 0) return .{ .place = t, .number = n };
    } else |_| {};
    if (closed) {
        const base = shape.text(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "default_branch");
        var fallback = if (eql(u8, name, base)) "" else name;
        var from: FromBranch = .{ .source = push_repo orelse "", .branch = push.branch };
        if (from.source.len == 0 or from.branch.len == 0 or (eql(u8, from.branch, base) and eqlIgnoreCase(from.source, own))) {
            from = .{ .source = own, .branch = fallback };
            fallback = "";
        }
        if (from.branch.len > 0) if (try closedFrom(ctx, &t, from, fallback)) |n| return .{ .place = t, .number = n };
    }
    return noneFor(ctx, &t, name);
}

pub fn view(ctx: *Ctx, t: *target.Place, n: u64) !json.Value {
    return t.client.getValue(try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}));
}

pub const Edit = struct {
    allow_maintainer_edit: ?bool = null,
    base: ?[]const u8 = null,
    body: ?[]const u8 = null,
    /// gt always sends it; 0 leaves the milestone as it is.
    milestone: i64 = 0,
    state: ?[]const u8 = null,
    title: ?[]const u8 = null,
};

pub fn edit(ctx: *Ctx, t: *target.Place, n: u64, change: Edit) !json.Value {
    return t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}), change);
}

/// Prints the pull request a command changed; gt says nothing as text.
pub fn result(p: *const common.Printer, t: *target.Place, given: json.Value) !u8 {
    if (p.out == null) return 0;
    var item = given;
    if (p.wantsReviews()) try withReviews(p.ctx, t, &item, numberOf(item));
    return p.one(item, shapes.pull_fields);
}

pub fn isOpen(item: json.Value) bool {
    return eql(u8, shape.text(item, "state"), "open");
}

pub fn headGone(item: json.Value) bool {
    return shapes.deletedHead(item) and shape.text(item, "head.label").len > 0;
}

pub fn headSha(item: json.Value) []const u8 {
    return shape.text(item, "head.sha");
}

pub fn short(sha: []const u8) []const u8 {
    return sha[0..@min(sha.len, 10)];
}

/// The title as a draft, or without the marks that make it one.
pub fn draftTitle(alloc: Allocator, title: []const u8, draft: bool) ![]const u8 {
    for ([_][]const u8{ "wip:", "[wip]" }) |mark| if (std.ascii.startsWithIgnoreCase(title, mark))
        return if (draft) title else std.mem.trimStart(u8, title[mark.len..], " \t");
    return if (draft) std.fmt.allocPrint(alloc, "WIP: {s}", .{title}) else title;
}

/// Like `common.confirm`, for the step that was asked for: just Enter agrees.
pub fn agree(ctx: *Ctx, inv: *const Invocation, comptime fmt: []const u8, args: anytype) !void {
    if (inv.on("yes") or !ctx.interactive()) return common.confirm(ctx, inv, fmt, args);
    const answer = try ctx.promptOrEnd(try std.fmt.allocPrint(ctx.alloc, fmt ++ " [Y/n]", args)) orelse return error.Canceled;
    if (answer.len > 0 and answer[0] != 'y' and answer[0] != 'Y') return error.Canceled;
}

/// Makes the item say what the server would once the head branch is gone.
pub fn markHeadGone(ctx: *Ctx, item: *json.Value) !void {
    const head = item.object.getPtr("head") orelse return;
    if (head.* != .object) return;
    const name = shapes.headName(item.*);
    if (shape.text(head.*, "label").len == 0) try head.object.put(ctx.alloc, "label", shapes.string(name));
    try head.object.put(ctx.alloc, "ref", shapes.string(try std.fmt.allocPrint(ctx.alloc, "refs/pull/{d}/head", .{numberOf(item.*)})));
}

/// Whether the head branch has commits the pull request lacks: the server
/// gives the branch's tip as the head, but moves the pull request's own ref
/// only while it is open.
pub fn headMoved(ctx: *Ctx, t: *target.Place, item: json.Value) !bool {
    if (shapes.headName(item).len == 0 or headGone(item)) return false;
    const ref = try t.client.getValue(try t.repo.path(ctx.alloc, "/git/refs/pull/{d}/head", .{numberOf(item)}));
    const at = shape.text(if (ref == .array and ref.array.items.len > 0) ref.array.items[0] else ref, "object.sha");
    if (at.len == 0 or headSha(item).len == 0) return ctx.fail("could not verify the head of pull request #{d}", .{numberOf(item)});
    return !eql(u8, at, headSha(item));
}

pub fn otherFromHead(ctx: *Ctx, t: *target.Place, item: json.Value) !?json.Value {
    const from: FromBranch = .{ .source = shapes.headRepository(item), .branch = shapes.headName(item) };
    for (try t.client.listMatching(try t.repo.path(ctx.alloc, "/pulls?state=open", .{}), 2, null, from)) |v| {
        if (numberOf(v) != numberOf(item)) return v;
    }
    return null;
}

pub const Deletion = struct {
    /// The server was asked to delete the branch with the merge.
    merging: bool = false,
    local: bool,
};

/// Deletes the head branch of a merged or closed pull request, on the server
/// and locally. What cannot be deleted is kept, with a warning.
pub fn deleteHead(ctx: *Ctx, inv: *const Invocation, t: *target.Place, item: *json.Value, how: Deletion) !void {
    const head = shapes.headName(item.*);
    if ((!how.merging or how.local) and (ctx.dry_run == null or !isOpen(item.*))) {
        const moved = headMoved(ctx, t, item.*) catch |e| switch (e) {
            error.Reported => return common.warn(ctx, "Kept remote and local branch {s}", .{head}),
            else => return e,
        };
        if (moved) return common.warn(ctx, "Kept remote and local branch {s}: it has commits that are not in pull request #{d}", .{ head, numberOf(item.*) });
    }
    if (head.len > 0) {
        if (headGone(item.*)) {
            if (how.merging) try common.done(ctx, inv, "Deleted remote branch {s}", .{head}) else try common.warn(ctx, "Remote branch {s} was already deleted", .{head});
        } else if (!shape.on(item.*, "head.repo.permissions.push")) {
            try common.warn(ctx, "Kept remote branch {s}: you cannot push to {s}", .{ head, shapes.headRepository(item.*) });
        } else if (how.merging) {
            try common.warn(ctx, "Kept remote branch {s}: the server did not delete it (it is protected, the default branch, or used by another open pull request)", .{head});
        } else {
            if (try otherFromHead(ctx, t, item.*)) |other| return common.warn(ctx, "Kept remote and local branch {s}: it is the head of open pull request {s}", .{ head, try common.titled(ctx, t.repo, numberOf(other), other) });
            const path = try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/branches/{s}", .{ shapes.headRepository(item.*), try api.escape(ctx.alloc, head) });
            const r = try t.client.raw(.DELETE, path, .{});
            if (r.ok()) {
                try common.done(ctx, inv, "Deleted remote branch {s}", .{head});
                try markHeadGone(ctx, item);
            } else try common.warn(ctx, "Kept remote branch {s}: {s}", .{ head, api.errorMessage(ctx.alloc, r.body) orelse try std.fmt.allocPrint(ctx.alloc, "HTTP {d}", .{r.status}) });
        }
    }
    if (how.local) try deleteLocalHead(ctx, inv, t, item.*);
}

/// Deletes the checked-out branch if it is the pull request's and has nothing
/// of its own, going back to the base branch.
fn deleteLocalHead(ctx: *Ctx, inv: *const Invocation, t: *target.Place, item: json.Value) !void {
    const sha = headSha(item);
    if (ctx.dry_run != null or sha.len == 0) return;
    const clone: Clone = .{ .ctx = ctx, .place = t };
    const name = try Clone.currentBranch(ctx) orelse return;
    const base = shape.text(item, "base.ref");
    if (eql(u8, name, base)) return;
    const tip = try clone.commitOf("refs/heads/{s}", .{name}) orelse return;
    const base_remote = try clone.baseRemote(inv) orelse return;
    const branch = try clone.branchConfig(name);
    const recorded = branch.number == numberOf(item) and (branch.base_remote.len == 0 or eql(u8, branch.base_remote, base_remote) or try clone.owns(branch.base_remote));
    if (!recorded) {
        const head = shapes.headName(item);
        const from = shapes.headRepository(item);
        if (head.len == 0 or from.len == 0 or (!eql(u8, name, head) and !eql(u8, branch.merge, head))) return;
        const push = try clone.pushTarget(branch);
        const pushes_there = eqlIgnoreCase(try clone.pushRepository(push.remote) orelse "", from);
        if (!pushes_there and !eqlIgnoreCase(try clone.remoteRepository(branch.remote) orelse "", from)) return;
    }
    if (!eql(u8, tip, sha)) {
        if (try clone.commitOf("{s}", .{sha}) == null)
            _ = try clone.tryReach(base_remote, &.{ "fetch", "--quiet", "--no-tags", "--", base_remote, try std.fmt.allocPrint(ctx.alloc, "refs/pull/{d}/head", .{numberOf(item)}) });
        if (!try clone.isAncestor(tip, sha)) return common.warn(ctx, "Kept local branch {s}: it has commits that are not in the pull request", .{name});
    }
    const removed = clone.deleteBranch(name, base, base_remote) catch |e| switch (e) {
        error.Reported => return common.warn(ctx, "Kept local branch {s}", .{name}),
        else => return e,
    };
    try common.done(ctx, inv, "Switched to {s} and deleted local branch {s}", .{ base, name });
    if (try clone.dropCheckoutRemote(removed.tracked)) try common.done(ctx, inv, "Removed Git remote {s}", .{removed.tracked});
    if (removed.switched) try clone.fastForward(base, base_remote);
}

/// Servers and repositories without dependencies answer 404.
pub fn dependencies(p: *const common.Printer, t: *target.Place, item: *json.Value, n: u64) !void {
    const ctx = p.ctx;
    for ([_][2][]const u8{ .{ "blocked_by", "dependencies" }, .{ "blocks", "blocks" } }) |pair| {
        if (!p.wants(pair[0])) continue;
        const path = try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, pair[1] });
        const probe = try t.client.raw(.GET, path, .{});
        if (probe.status == 404) continue;
        var list: json.Array = .init(ctx.alloc);
        try list.appendSlice(try t.client.listValues(path, everything, null));
        try item.object.put(ctx.alloc, pair[0], .{ .array = list });
    }
}

/// Fills in what gt works out from the reviews: who is still asked, which
/// reviews were submitted, and the decision they add up to.
pub fn withReviews(ctx: *Ctx, t: *target.Place, item: *json.Value, n: u64) !void {
    const alloc = ctx.alloc;
    const all = try alloc.dupe(json.Value, try t.client.listValues(try t.repo.path(alloc, "/pulls/{d}/reviews", .{n}), everything, null));
    var submitted: json.Array = .init(alloc);
    var teams: json.Array = .init(alloc);
    for (all) |r| {
        const state = shape.text(r, "state");
        const author = shape.text(r, "user.login");
        const asked = std.mem.eql(u8, state, "REQUEST_REVIEW");
        if (author.len > 0 and !asked and !std.mem.eql(u8, state, "PENDING")) try submitted.append(r);
        const team = shape.at(r, "team");
        if (author.len == 0 and asked and team == .object) {
            for (teams.items) |seen| {
                if (std.mem.eql(u8, shape.text(seen, "name"), shape.text(team, "name"))) break;
            } else try teams.append(team);
        }
    }
    std.mem.sort(json.Value, all, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return shape.int(a, "id") < shape.int(b, "id");
        }
    }.before);
    const latest = try latestReviews(alloc, all, false);
    const decisive = try latestReviews(alloc, all, true);
    var asked: json.Array = .init(alloc);
    var requested = teams.items.len > 0;
    var approved = false;
    var changes = false;
    var official: i64 = 0;
    var fresh: i64 = 0;
    for (latest) |last| {
        if (std.mem.eql(u8, shape.text(last, "state"), "REQUEST_REVIEW")) try asked.append(shape.at(last, "user"));
        const r = for (decisive) |d| {
            if (std.mem.eql(u8, shape.text(d, "user.login"), shape.text(last, "user.login"))) break d;
        } else last;
        if (shape.on(r, "dismissed")) continue;
        const state = shape.text(r, "state");
        if (std.mem.eql(u8, state, "REQUEST_CHANGES")) changes = true;
        if (std.mem.eql(u8, state, "REQUEST_REVIEW")) requested = true;
        if (std.mem.eql(u8, state, "APPROVED")) {
            approved = true;
            if (shape.on(r, "official")) {
                official += 1;
                if (!shape.on(r, "stale")) fresh += 1;
            }
        }
    }
    var decision: []const u8 = if (changes) "changes_requested" else if (approved) "approved" else if (requested) "review_required" else "";
    if (!changes and !std.mem.eql(u8, decision, "review_required")) if (try shortOfApprovals(ctx, t, shape.text(item.*, "base.ref"), official, fresh)) {
        decision = "review_required";
    };
    try item.object.put(alloc, "gt_reviews", .{ .array = submitted });
    try item.object.put(alloc, "gt_decision", shapes.string(decision));
    try item.object.put(alloc, "requested_reviewers", .{ .array = asked });
    try item.object.put(alloc, "requested_reviewers_teams", .{ .array = teams });
}

/// Each reviewer's last review, in the order they first appeared.
fn latestReviews(alloc: Allocator, reviews: []const json.Value, skip_comments: bool) ![]const json.Value {
    var latest: std.ArrayList(json.Value) = .empty;
    next: for (reviews) |r| {
        const author = shape.text(r, "user.login");
        const state = shape.text(r, "state");
        if (author.len == 0 or std.mem.eql(u8, state, "PENDING")) continue;
        if (skip_comments and std.mem.eql(u8, state, "COMMENT")) continue;
        for (latest.items) |*l| if (std.mem.eql(u8, shape.text(l.*, "user.login"), author)) {
            l.* = r;
            continue :next;
        };
        try latest.append(alloc, r);
    }
    return latest.items;
}

fn shortOfApprovals(ctx: *Ctx, t: *target.Place, base: []const u8, official: i64, fresh: i64) !bool {
    if (base.len == 0) return false;
    const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, base)}), .{});
    if (!r.ok()) return false;
    const branch = try t.client.parseValue(r.body);
    const required = shape.int(branch, "required_approvals");
    if (official < required) return true;
    const rule = shape.text(branch, "effective_branch_protection_name");
    if (fresh >= required or rule.len == 0) return false;
    const protection = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branch_protections/{s}", .{try api.escape(ctx.alloc, rule)}), .{});
    return protection.ok() and shape.on(try t.client.parseValue(protection.body), "ignore_stale_approvals");
}
