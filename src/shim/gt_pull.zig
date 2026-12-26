//! gt's pull request commands, other than reading them and their reviews.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const checks = @import("gt_pull_checks.zig");
const Clone = @import("gt_pull_git.zig");
const common = @import("gt_common.zig");
const create = @import("gt_pull_create.zig");
const diffs = @import("gt_pull_diff.zig");
const edit = @import("gt_pull_edit.zig");
const pulls = @import("gt_pull_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;
const eql = std.mem.eql;

const write_flags = common.write_flags;

pub const answers = [_]Tool.Answer{
    .{ .path = "pr checks", .takes = &(write_flags ++ checks.flags), .run = checks.run },
    .{ .path = "pr close", .takes = &(write_flags ++ [_][]const u8{ "comment", "delete-branch" }), .run = close },
    .{ .path = "pr create", .takes = &(write_flags ++ create.flags), .run = create.run },
    .{ .path = "pr delete", .takes = &[_][]const u8{ "host", "user", "repo", "remote", "yes" }, .run = delete },
    .{ .path = "pr diff", .takes = &(diffs.flags ++ [_][]const u8{ "host", "user", "repo", "remote", "patch", "web" }), .run = diff },
    .{ .path = "pr edit", .takes = &(write_flags ++ edit.flags), .run = edit.run },
    .{ .path = "pr merge", .takes = &(write_flags ++ [_][]const u8{ "admin", "auto", "body", "body-file", "commit", "delete-branch", "disable-auto", "editor", "match-head-commit", "merge", "method", "rebase", "squash", "subject", "yes" }), .run = merge },
    .{ .path = "pr ready", .takes = &(write_flags ++ [_][]const u8{"undo"}), .run = ready },
    .{ .path = "pr reopen", .takes = &(write_flags ++ [_][]const u8{"comment"}), .run = reopen },
    .{ .path = "pr update-branch", .takes = &(write_flags ++ [_][]const u8{"rebase"}), .run = updateBranch },
};

pub const refusals = [_]Tool.Refusal{};

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "closed", "Closed");
}

fn reopen(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "open", "Reopened");
}

fn setState(ctx: *Ctx, inv: *const Invocation, state: []const u8, past: []const u8) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var chosen = try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &chosen.place;
    var item = try pulls.view(ctx, t, chosen.number);
    const title = try common.titled(ctx, t.repo, chosen.number, item);
    if (shape.on(item, "merged")) return ctx.fail("pull request {s} is already merged; it cannot be {s}", .{ title, if (eql(u8, state, "closed")) "closed" else "reopened" });
    if (eql(u8, shape.text(item, "state"), state)) {
        try common.warn(ctx, "Pull request {s} is already {s}", .{ title, state });
    } else {
        const posted = try common.leaveComment(ctx, inv, t, chosen.number);
        item = pulls.edit(ctx, t, chosen.number, .{ .state = state }) catch |e| {
            try posted.withdraw(ctx, t);
            return e;
        };
        try common.done(ctx, inv, "{s} pull request {s}", .{ past, title });
    }
    if (inv.on("delete-branch")) try pulls.deleteHead(ctx, inv, t, &item, .{ .local = true });
    return pulls.result(&p, t, item);
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var chosen = try pulls.select(ctx, inv, inv.arg(0), false);
    const t = &chosen.place;
    const item = try pulls.view(ctx, t, chosen.number);
    const title = try common.titled(ctx, t.repo, chosen.number, item);
    try common.confirm(ctx, inv, "Delete pull request {s}?", .{title});
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/issues/{d}", .{chosen.number}), .{});
    try common.done(ctx, inv, "Deleted pull request {s}", .{title});
    return 0;
}

fn diff(ctx: *Ctx, inv: *const Invocation) !u8 {
    const o = try diffs.Options.read(ctx, inv);
    const patch = inv.on("patch");
    if (patch and (o.narrowed() or o.summary())) return common.usage(ctx, "--patch cannot be combined with --path, --exclude, --name-only, --name-status or --stat", .{});
    var chosen = try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &chosen.place;
    if (try common.web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/pulls/{d}/files", .{chosen.number}))) return 0;
    if (o.name_only and !o.narrowed()) {
        var files: std.ArrayList(diffs.File) = .empty;
        for (try t.client.listValues(try t.repo.path(ctx.alloc, "/pulls/{d}/files", .{chosen.number}), pulls.everything, null)) |f| try files.append(ctx.alloc, .{ .path = shape.text(f, "filename") });
        return o.summarize(ctx, files.items);
    }
    const r = try t.client.call(.GET, try t.repo.path(ctx.alloc, "/pulls/{d}.{s}", .{ chosen.number, if (patch) "patch" else "diff" }), .{ .accept = "text/plain" });
    return o.write(ctx, r.body);
}

fn ready(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const undo = inv.on("undo");
    var chosen = try pulls.select(ctx, inv, inv.arg(0), false);
    const t = &chosen.place;
    var item = try pulls.view(ctx, t, chosen.number);
    const label = try common.titled(ctx, t.repo, chosen.number, item);
    if (!pulls.isOpen(item)) return ctx.fail("pull request {s} is {s}", .{ label, shape.text(item, "state") });
    if (shape.on(item, "draft") == undo) {
        try common.warn(ctx, "Pull request {s} is already {s}", .{ label, if (undo) "a draft" else "ready for review" });
        return pulls.result(&p, t, item);
    }
    const title = try pulls.draftTitle(ctx.alloc, shape.text(item, "title"), undo);
    if (std.mem.trim(u8, title, " \t").len == 0) return ctx.fail("removing the draft marker leaves an empty title; set one with: gt pr edit {d} --title", .{chosen.number});
    item = try pulls.edit(ctx, t, chosen.number, .{ .title = title });
    if (shape.on(item, "draft") != undo and ctx.dry_run == null) return ctx.fail("the title was changed, but the server still {s} the pull request as a draft; it may use another draft prefix, so edit the title with: gt pr edit {d} --title", .{ if (undo) "does not treat" else "treats", chosen.number });
    const now = try common.titled(ctx, t.repo, chosen.number, item);
    if (undo) try common.done(ctx, inv, "Converted pull request {s} to a draft", .{now}) else try common.done(ctx, inv, "Marked pull request {s} as ready for review", .{now});
    return pulls.result(&p, t, item);
}

fn updateBranch(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const rebase = inv.on("rebase");
    var chosen = try pulls.select(ctx, inv, inv.arg(0), false);
    const t = &chosen.place;
    const item = try pulls.view(ctx, t, chosen.number);
    const label = try common.titled(ctx, t.repo, chosen.number, item);
    const base = shape.text(item, "base.ref");
    const head = shapes.headName(item);
    if (!pulls.isOpen(item)) return ctx.fail("pull request {s} is {s}; only an open pull request can be updated", .{ label, (try shapes.pullState(ctx.alloc, item)).string });
    if (head.len == 0) return ctx.fail("pull request {s} is an AGit pull request, whose head the server cannot update; push to it instead", .{label});
    if (pulls.headGone(item)) return ctx.fail("pull request {s} cannot be updated: its head branch {s} was deleted", .{ label, head });
    const base_sha = shape.text(item, "base.sha");
    if (base_sha.len > 0 and eql(u8, shape.text(item, "merge_base"), base_sha)) {
        try common.warn(ctx, "Pull request {s} is already up to date with {s}", .{ label, base });
        return pulls.result(&p, t, item);
    }
    if (rebase and !shape.on(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "allow_rebase_update"))
        return ctx.fail("rebase updates are disabled in {s}/{s}; update with a merge commit (without --rebase)", .{ t.repo.owner, t.repo.name });
    const path = try t.repo.path(ctx.alloc, "/pulls/{d}/update{s}", .{ chosen.number, if (rebase) "?style=rebase" else "" });
    const r = try t.client.raw(.POST, path, .{});
    if (!r.ok()) {
        if (r.status == 500 and (std.mem.indexOf(u8, r.body, "is up to date") != null or try upToDate(ctx, t, chosen.number))) {
            try common.warn(ctx, "Pull request {s} is already up to date with {s}", .{ label, base });
            return pulls.result(&p, t, item);
        }
        if (r.status == 409) return ctx.fail("cannot update pull request {s}: its head branch {s} conflicts with {s}; merge or rebase it locally and push it", .{ label, head, base });
        return t.client.failStatus(.POST, path, r);
    }
    const updated = try pulls.view(ctx, t, chosen.number);
    if (rebase) try common.done(ctx, inv, "Rebased pull request {s} onto {s}", .{ label, base }) else try common.done(ctx, inv, "Merged {s} into pull request {s}", .{ base, label });
    return pulls.result(&p, t, updated);
}

/// The server stores the merge base only once it looked at the pull request
/// again after a push.
fn upToDate(ctx: *Ctx, t: *target.Place, n: u64) !bool {
    const item = try pulls.view(ctx, t, n);
    if (eql(u8, shape.text(item, "merge_base"), shape.text(item, "base.sha"))) return true;
    const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/compare/{s}...{s}", .{ pulls.headSha(item), shape.text(item, "base.sha") }), .{});
    return r.ok() and shape.int(try t.client.parseValue(r.body), "total_commits") == 0;
}

const manual_merge = "manually-merged";
const methods = [_][]const u8{ "merge", "rebase", "rebase-merge", "squash", "fast-forward-only", manual_merge };

fn isSha(s: []const u8) bool {
    if (s.len < 7 or s.len > 64) return false;
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

/// These make no commit whose message could be given.
fn checkMessage(ctx: *Ctx, inv: *const Invocation, method: []const u8) !void {
    if (!surface.contains(&.{ "rebase", "fast-forward-only", manual_merge }, method)) return;
    for ([_][]const u8{ "subject", "body", "body-file", "editor" }) |name| if (inv.given(name)) return common.usage(ctx, "--method {s} cannot be combined with --{s}", .{ method, name });
}

fn headMismatch(ctx: *Ctx, label: []const u8, head: []const u8, expected: []const u8) !u8 {
    if (head.len > 0 and !eql(u8, head, expected)) {
        try ctx.err.print("the head of pull request {s} is {s}, not {s}; look at what was pushed and merge again\n", .{ label, pulls.short(head), pulls.short(expected) });
    } else try ctx.err.print("the head of pull request {s} is no longer {s}; look at what was pushed and merge again\n", .{ label, pulls.short(expected) });
    return 6;
}

const Merging = struct {
    method: ?[]const u8,
    manual: bool,
    commit: ?[]const u8,
    expected: ?[]const u8,
    auto: bool,
    delete: bool,
    body: []const u8,
};

fn mergeOptions(ctx: *Ctx, inv: *const Invocation) !Merging {
    var method: ?[]const u8 = if (inv.given("method")) try common.choice(ctx, inv, "method", &methods) else null;
    for ([_][]const u8{ "merge", "squash", "rebase" }) |name| if (inv.on(name)) {
        if (method != null) return common.usage(ctx, "pr merge requires one merge method: --merge, --squash, --rebase or --method", .{});
        method = name;
    };
    if (inv.on("disable-auto")) for ([_][]const u8{ "admin", "auto", "body", "body-file", "commit", "delete-branch", "editor", "match-head-commit", "merge", "method", "rebase", "squash", "subject" }) |name| {
        if (inv.given(name)) return common.usage(ctx, "--disable-auto cannot be combined with --{s}: it only cancels the scheduled merge", .{name});
    };
    const auto = inv.on("auto");
    if (auto) for ([_][]const u8{ "admin", "match-head-commit" }) |name| if (inv.given(name)) return common.usage(ctx, "--{s} cannot be combined with --auto", .{name});
    const expected: ?[]const u8 = if (inv.get("match-head-commit")) |s| try std.ascii.allocLowerString(ctx.alloc, s) else null;
    if (expected) |s| if (!isSha(s)) return common.usage(ctx, "--match-head-commit requires a commit SHA of 7 to 64 hexadecimal digits, got \"{s}\"", .{s});
    const manual = eql(u8, method orelse "", manual_merge);
    const commit = inv.get("commit");
    if (manual) {
        const sha = commit orelse "";
        if (sha.len == 0) return common.usage(ctx, "--method manually-merged requires --commit", .{});
        if (!isSha(try std.ascii.allocLowerString(ctx.alloc, sha))) return common.usage(ctx, "--commit requires a commit SHA of 7 to 64 hexadecimal digits, got \"{s}\"", .{sha});
        for ([_][]const u8{ "auto", "admin", "match-head-commit" }) |name| if (inv.given(name)) return common.usage(ctx, "--method manually-merged cannot be combined with --{s}", .{name});
    } else if (commit != null) return common.usage(ctx, "--commit requires --method manually-merged", .{});
    try checkMessage(ctx, inv, method orelse "");
    if (inv.on("editor") and (inv.given("body") or inv.given("body-file"))) return common.usage(ctx, "--editor cannot be combined with --body or --body-file", .{});
    return .{
        .method = method,
        .manual = manual,
        .commit = commit,
        .expected = expected,
        .auto = auto,
        .delete = inv.on("delete-branch"),
        .body = try common.written(ctx, inv, "body", "body-file") orelse "",
    };
}

const MergeSettings = struct { allowed: []const []const u8, default: []const u8, delete: bool };

fn mergeSettings(ctx: *Ctx, t: *target.Place) !MergeSettings {
    const r = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    var allowed: std.ArrayList([]const u8) = .empty;
    for ([_][2][]const u8{
        .{ "allow_merge_commits", "merge" },
        .{ "allow_rebase", "rebase" },
        .{ "allow_rebase_explicit", "rebase-merge" },
        .{ "allow_squash_merge", "squash" },
        .{ "allow_fast_forward_only_merge", "fast-forward-only" },
    }) |pair| if (shape.on(r, pair[0])) try allowed.append(ctx.alloc, pair[1]);
    const default = shape.text(r, "default_merge_style");
    return .{
        .allowed = allowed.items,
        .default = if (allowed.items.len > 0 and !surface.contains(allowed.items, default)) allowed.items[0] else default,
        .delete = shape.on(r, "default_delete_branch_after_merge"),
    };
}

fn merge(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var o = try mergeOptions(ctx, inv);
    var chosen = try pulls.select(ctx, inv, inv.arg(0), false);
    const t = &chosen.place;
    const n = chosen.number;
    var item = try pulls.view(ctx, t, n);
    const label = try common.titled(ctx, t.repo, n, item);
    const path = try t.repo.path(ctx.alloc, "/pulls/{d}/merge", .{n});
    if (inv.on("disable-auto")) {
        const r = try t.client.raw(.DELETE, path, .{});
        if (r.status == 404) {
            try common.warn(ctx, "No merge is scheduled for pull request {s}", .{label});
        } else if (!r.ok()) {
            return t.client.failStatus(.DELETE, path, r);
        } else try common.done(ctx, inv, "Canceled the merge of pull request {s} that was scheduled for when its checks succeed", .{label});
        return pulls.result(&p, t, item);
    }
    const head = shapes.headName(item);
    if (shape.on(item, "merged")) {
        try common.warn(ctx, "Pull request {s} is already merged", .{label});
        if (o.delete) try pulls.deleteHead(ctx, inv, t, &item, .{ .local = true });
        return pulls.result(&p, t, item);
    }
    if (!pulls.isOpen(item)) return ctx.fail("pull request {s} is closed; reopen it with: gt pr reopen {d}", .{ label, n });
    if (shape.on(item, "draft")) return ctx.fail("pull request {s} is a draft; mark it ready with: gt pr ready {d}", .{ label, n });
    if (pulls.headGone(item) and !o.manual) return ctx.fail("pull request {s} cannot be merged: its head branch {s} was deleted; push it again to merge", .{ label, head });
    if (o.expected) |sha| if (!std.mem.startsWith(u8, pulls.headSha(item), sha)) return headMismatch(ctx, label, pulls.headSha(item), sha);
    const settings = try mergeSettings(ctx, t);
    const method = o.method orelse settings.default;
    if (o.method != null and !o.manual and !surface.contains(settings.allowed, method)) return common.usage(ctx, "{s} merges are disabled in {s}/{s}; use one of: {s}", .{ method, t.repo.owner, t.repo.name, try std.mem.join(ctx.alloc, ", ", settings.allowed) });
    // The repository's setting is about the server: only the flag also
    // deletes the local branch.
    const delete_branch = if (inv.given("delete-branch")) o.delete else settings.delete;
    const base = shape.text(item, "base.ref");
    if (inv.arg(0) == null) {
        const clone: Clone = .{ .ctx = ctx, .place = t };
        if (try clone.commitOf("HEAD", .{})) |here| if (pulls.headSha(item).len > 0 and !eql(u8, here, pulls.headSha(item)))
            try common.warn(ctx, "Local HEAD {s} differs from the head of pull request {s} ({s}). Unpushed commits will not be merged.", .{ pulls.short(here), label, pulls.short(pulls.headSha(item)) });
    }
    try checkMessage(ctx, inv, method);
    if (o.manual) {
        try pulls.agree(ctx, inv, "Mark pull request {s} as merged into {s} by {s}?", .{ label, base, o.commit.? });
    } else try pulls.agree(ctx, inv, "Merge pull request {s} into {s}?", .{ label, base });
    if (inv.on("editor")) o.body = try ctx.editText("MERGE.md", "");
    const payload: json.Value = try mergeRequest(ctx, inv, &o, method, delete_branch, pulls.headSha(item));
    const r = try sendMerge(ctx, t, path, payload);
    if (!r.ok()) {
        const why = api.errorMessage(ctx.alloc, r.body) orelse "";
        if (o.auto and r.status == 409 and has(why, "already scheduled to auto merge")) {
            try common.warn(ctx, "Pull request {s} is already scheduled to merge when its checks succeed", .{label});
            return pulls.result(&p, t, item);
        }
        if (r.status == 409 and has(why, "head out of date")) {
            const now = pulls.view(ctx, t, n) catch json.Value.null;
            return headMismatch(ctx, label, pulls.headSha(now), pulls.headSha(item));
        }
        return refusedMerge(ctx, t, item, label, &o, path, r, why);
    }
    var merged = try pulls.view(ctx, t, n);
    if (ctx.dry_run != null and !o.auto) {
        try merged.object.put(ctx.alloc, "merged", .{ .bool = true });
        if (delete_branch and !o.manual) try pulls.markHeadGone(ctx, &merged);
    }
    if (o.auto and !shape.on(merged, "merged")) {
        try common.done(ctx, inv, "Pull request {s} will be merged when its checks succeed", .{label});
        return pulls.result(&p, t, merged);
    }
    if (o.manual) try common.done(ctx, inv, "Marked pull request {s} as merged by {s}", .{ label, pulls.short(o.commit.?) }) else try common.done(ctx, inv, "{s} pull request {s}", .{ if (eql(u8, method, "squash")) "Squashed and merged" else if (std.mem.startsWith(u8, method, "rebase")) "Rebased and merged" else "Merged", label });
    if (delete_branch) try pulls.deleteHead(ctx, inv, t, &merged, .{ .merging = !o.manual and !pulls.headGone(item), .local = o.delete });
    return pulls.result(&p, t, merged);
}

fn has(text: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, text, part) != null;
}

fn mergeRequest(ctx: *Ctx, inv: *const Invocation, o: *const Merging, method: []const u8, delete_branch: bool, head: []const u8) !json.Value {
    var b: json.ObjectMap = .empty;
    try b.put(ctx.alloc, "Do", shapes.string(method));
    if (o.commit) |c| try b.put(ctx.alloc, "MergeCommitID", shapes.string(c));
    if (inv.get("subject")) |s| if (s.len > 0) try b.put(ctx.alloc, "MergeTitleField", shapes.string(s));
    if (o.body.len > 0) try b.put(ctx.alloc, "MergeMessageField", shapes.string(o.body));
    try b.put(ctx.alloc, "delete_branch_after_merge", .{ .bool = delete_branch and !o.manual });
    try b.put(ctx.alloc, "force_merge", .{ .bool = inv.on("admin") });
    if (head.len > 0) try b.put(ctx.alloc, "head_commit_id", shapes.string(head));
    try b.put(ctx.alloc, "merge_when_checks_succeed", .{ .bool = o.auto });
    return .{ .object = b };
}

/// The server says to try again later while it checks a pull request whose
/// base just moved, and also for conflicts, so asking twice is enough.
fn sendMerge(ctx: *Ctx, t: *target.Place, path: []const u8, payload: json.Value) !api.Client.Response {
    const body = try json.Stringify.valueAlloc(ctx.alloc, payload, .{});
    const first = try t.client.raw(.POST, path, .{ .body = body });
    if (first.status != 405 or std.ascii.findIgnoreCase(first.body, "try again later") == null) return first;
    ctx.io.sleep(.fromSeconds(2), .awake) catch return error.Canceled;
    return t.client.raw(.POST, path, .{ .body = body });
}

fn refusedMerge(ctx: *Ctx, t: *target.Place, item: json.Value, label: []const u8, o: *const Merging, path: []const u8, r: api.Client.Response, why: []const u8) anyerror {
    const n = pulls.numberOf(item);
    const base = shape.text(item, "base.ref");
    if (!o.auto and r.status == 405 and has(why, "Not all required status checks successful")) return ctx.fail("required status checks have not passed for pull request {s}. To merge when they pass, run gt pr merge {d} --auto", .{ label, n });
    if (r.status == 405 and has(why, "head branch is behind the base branch")) return ctx.fail("the head branch of pull request {s} is behind {s}. Run gt pr update-branch {d}", .{ label, base, n });
    if (o.manual and has(why, "merge strategy is not allowed")) return ctx.fail("manual merges are disabled in {s}/{s}; allow them with: gt repo edit --allow-manual-merge", .{ t.repo.owner, t.repo.name });
    if (o.manual and has(why, "commit not found in base")) return ctx.fail("commit {s} is not on the base branch {s}", .{ o.commit.?, base });
    if (has(why, "blocked by an open dependency")) return ctx.fail("pull request {s} is blocked by an open issue; see which with: gt pr view {d} --json blocked_by", .{ label, n });
    if (has(why, "DivergingFastForwardOnly")) return ctx.fail("cannot fast-forward pull request {s}: the base branch has commits the head lacks; rebase the head branch with: gt pr update-branch {d} --rebase, or choose another merge method", .{ label, n });
    if (r.status == 405 and (why.len == 0 or std.ascii.findIgnoreCase(why, "try again later") != null))
        return ctx.fail("pull request {s} has conflicting files, or the server is still checking whether it can be merged; retry in a moment", .{label});
    if (r.status == 405) return ctx.fail("pull request {s} cannot be merged: {s}", .{ label, why });
    return t.client.failStatus(.POST, path, r);
}
