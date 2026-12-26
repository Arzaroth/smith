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
const pulls = @import("gt_pull_common.zig");
const metadata = @import("gt_pull_metadata.zig");
const diff = @import("gt_pull_diff.zig");
const body_flags = common.write_flags ++ [_][]const u8{ "body", "body-file", "editor" };
const vote_flags = body_flags ++ [_][]const u8{ "approve", "comment", "request-changes" };
const create_flags = vote_flags ++ [_][]const u8{ "comments-file", "commit", "pending", "yes" };
const request_flags = common.write_flags ++ [_][]const u8{"reviewer"};

pub const answers = [_]Tool.Answer{
    .{ .path = "pr review", .takes = &create_flags, .run = submit },
    .{ .path = "pr review create", .takes = &create_flags, .run = submit },
    .{ .path = "pr review submit", .takes = &vote_flags, .run = submit },
    .{ .path = "pr review list", .takes = &common.in_repo, .run = list },
    .{ .path = "pr review view", .takes = &common.write_flags, .run = manage },
    .{ .path = "pr review delete", .takes = &.{ "host", "user", "remote", "repo", "yes" }, .run = manage },
    .{ .path = "pr review dismiss", .takes = &(body_flags ++ [_][]const u8{"yes"}), .run = manage },
    .{ .path = "pr review undismiss", .takes = &common.write_flags, .run = manage },
    .{ .path = "pr review request", .takes = &request_flags, .run = request },
    .{ .path = "pr review cancel-request", .takes = &request_flags, .run = request },
    .{ .path = "pr review comments", .takes = &(common.in_repo ++ [_][]const u8{"review"}), .run = comments },
    .{ .path = "pr review resolve", .takes = &.{ "host", "user", "repo", "remote" }, .run = resolve },
    .{ .path = "pr review unresolve", .takes = &.{ "host", "user", "repo", "remote" }, .run = resolve },
    .{ .path = "pr review reply", .takes = &body_flags, .run = reply },
};

const available = @import("../capabilities.zig").available;
const comment_fields = shape.sorted(&.{
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "body" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "line", .from = "position", .as = .int },
    .{ .name = "old_line", .from = "original_position", .as = .int },
    .{ .name = "path" },
    .{ .name = "resolver", .as = .login },
    .{ .name = "review_id", .from = "pull_request_review_id", .as = .int },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
});

comptime {
    code.covers("pr review comments", comment_fields);
    code.covers("pr review list", shapes.review_fields);
}

fn positive(ctx: *Ctx, s: []const u8) !i64 {
    const raw = if (std.mem.startsWith(u8, s, "#")) s[1..] else s;
    if (std.mem.indexOfScalar(u8, raw, '_') != null) return common.usage(ctx, "expected a positive ID", .{});
    const n = std.fmt.parseInt(i64, raw, 10) catch 0;
    if (n <= 0) return common.usage(ctx, "expected a positive ID", .{});
    return n;
}

const Reviews = struct {
    ctx: *Ctx,
    t: target.Place,
    n: u64,
    base: []const u8,

    fn open(ctx: *Ctx, inv: *const Invocation) !Reviews {
        const s = try pulls.select(ctx, inv, inv.arg(0), true);
        return .{ .ctx = ctx, .t = s.place, .n = s.number, .base = try s.place.repo.path(ctx.alloc, "/pulls/{d}/reviews", .{s.number}) };
    }

    fn path(r: *const Reviews, id: i64, suffix: []const u8) ![]const u8 {
        if (id <= 0) return r.ctx.fail("missing review ID", .{});
        return std.fmt.allocPrint(r.ctx.alloc, "{s}/{d}{s}", .{ r.base, id, suffix });
    }

    fn view(r: *Reviews, id: i64) !json.Value {
        const item = try r.t.client.getValue(try r.path(id, ""));
        if (shape.int(item, "id") != id) return r.ctx.fail("unexpected review ID", .{});
        return item;
    }

    fn all(r: *Reviews) ![]const json.Value {
        return r.t.client.listValues(r.base, pulls.everything, null);
    }

    fn pending(r: *Reviews, login: []const u8, id: ?i64) !?json.Value {
        if (id) |n| {
            const item = try r.view(n);
            if (!ownPending(item, login)) return r.ctx.fail("only your pending reviews can be submitted", .{});
            return item;
        }
        var found: ?json.Value = null;
        for (try r.all()) |item| {
            if (!ownPending(item, login)) continue;
            if (found != null) return common.usage(r.ctx, "multiple pending reviews, specify a review ID", .{});
            found = item;
        }
        return found;
    }

    fn ownPending(v: json.Value, login: []const u8) bool {
        return eql(u8, shape.text(v, "state"), "PENDING") and std.ascii.eqlIgnoreCase(shape.text(v, "user.login"), login);
    }

    fn entries(r: *Reviews, id: i64) ![]const json.Value {
        const value = try r.t.client.getValue(try r.path(id, "/comments"));
        if (value == .null) return &.{};
        if (value != .array) return r.ctx.fail("expected an array of review comments", .{});
        return value.array.items;
    }

    fn inlineComments(r: *Reviews, only: ?i64) ![]json.Value {
        var items: std.ArrayList(json.Value) = .empty;
        if (only) |id| {
            try items.appendSlice(r.ctx.alloc, try r.entries(id));
        } else for (try r.all()) |item| {
            if (shape.int(item, "comments_count") == 0 or eql(u8, shape.text(item, "state"), "PENDING")) continue;
            try items.appendSlice(r.ctx.alloc, try r.entries(shape.int(item, "id")));
        }
        std.mem.sort(json.Value, items.items, {}, before);
        return items.items;
    }

    fn before(_: void, a: json.Value, b: json.Value) bool {
        return shape.int(a, "id") < shape.int(b, "id");
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var r = try Reviews.open(ctx, inv);
    return p.list(try p.fetch(&r.t.client, r.base, null), shapes.review_fields, &.{ "id", "author", "team", "state", "submitted_at" });
}

fn comments(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = if (inv.get("review")) |s| try positive(ctx, s) else null;
    var r = try Reviews.open(ctx, inv);
    const entries = try r.inlineComments(id);
    try p.hint(entries.len);
    return p.list(p.window(entries), comment_fields, &.{ "id", "author", "path", "line", "body" });
}

fn body(ctx: *Ctx, inv: *const Invocation, initial: []const u8) !?[]const u8 {
    const text = try common.written(ctx, inv, "body", "body-file");
    if (!inv.on("editor")) return text;
    if (text != null) return common.usage(ctx, "--editor conflicts with a supplied body", .{});
    return try ctx.editText("REVIEW.md", initial);
}

fn requiredBody(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    const text = try body(ctx, inv, "") orelse if (ctx.interactive()) try ctx.editText("REVIEW.md", "") else "";
    if (code.blank(text)) return common.usage(ctx, "supply a nonempty body", .{});
    return text;
}

fn manage(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try positive(ctx, inv.arg(1).?);
    const dismiss = eql(u8, inv.path(), "pr review dismiss");
    const reason = if (dismiss) try requiredBody(ctx, inv) else "";
    var r = try Reviews.open(ctx, inv);
    const item = try r.view(id);
    if (eql(u8, inv.path(), "pr review view")) return p.one(item, shapes.review_fields);
    if (eql(u8, inv.path(), "pr review delete")) {
        try common.confirm(ctx, inv, "Delete review {d} on {s}#{d}?", .{ id, try r.t.repo.fullName(ctx.alloc), r.n });
        _ = try r.t.client.call(.DELETE, try r.path(id, ""), .{});
        return 0;
    }
    const state = shape.text(item, "state");
    if (dismiss and !eql(u8, state, "APPROVED") and !eql(u8, state, "REQUEST_CHANGES")) return common.usage(ctx, "only an approval or a change request can be dismissed", .{});
    if (shape.on(item, "dismissed") == dismiss) return p.one(item, shapes.review_fields);
    if (dismiss) try common.confirm(ctx, inv, "Dismiss review {d} on {s}#{d}?", .{ id, try r.t.repo.fullName(ctx.alloc), r.n });
    const path = try r.path(id, if (dismiss) "/dismissals" else "/undismissals");
    const result = if (dismiss) try r.t.client.sendValue(.POST, path, .{ .message = reason }) else try r.t.client.sendValue(.POST, path, .{});
    return p.one(result, shapes.review_fields);
}

fn request(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var who = try metadata.Reviewers.read(ctx, inv, "reviewer");
    if (who.none()) return common.usage(ctx, "supply at least one --reviewer", .{});
    var r = try Reviews.open(ctx, inv);
    try who.localTeams(ctx, &r.t, "reviewer");
    if (who.reviewers) |names| who.reviewers = try metadata.expandMe(ctx, &r.t.client, names);
    try who.checkTeams(ctx, &r.t);
    try who.send(ctx, &r.t, if (eql(u8, inv.path(), "pr review request")) .POST else .DELETE, r.n);
    if (ctx.dry_run != null or p.out == null) return 0;
    return pulls.result(&p, &r.t, try pulls.view(ctx, &r.t, r.n));
}

fn resolve(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try positive(ctx, inv.arg(inv.positionals.len - 1).?);
    const closing = eql(u8, inv.path(), "pr review resolve");
    var t = if (inv.arg(1) != null) blk: {
        var r = try Reviews.open(ctx, inv);
        for (try r.inlineComments(null)) |item| {
            if (shape.int(item, "id") == id) break :blk r.t;
        }
        return ctx.fail("comment {d} was not found on pull request #{d}", .{ id, r.n });
    } else try target.repository(ctx, inv, null);
    const endpoint = "/repos/{owner}/{repo}/pulls/comments/{id}/";
    if (!try available(&t.client, if (closing) endpoint ++ "resolve" else endpoint ++ "unresolve", "post"))
        return ctx.fail("review conversation resolution requires Forgejo 18 or later", .{});
    const path = try t.repo.path(ctx.alloc, "/pulls/comments/{d}/{s}", .{ id, if (closing) "resolve" else "unresolve" });
    _ = try t.client.call(.POST, path, .{});
    try common.done(ctx, inv, "{s} conversation for comment {d}", .{ if (closing) "Resolved" else "Reopened", id });
    return 0;
}

fn reply(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try positive(ctx, inv.arg(1).?);
    const text = try requiredBody(ctx, inv);
    var r = try Reviews.open(ctx, inv);
    for (try r.inlineComments(null)) |item| {
        if (shape.int(item, "id") != id) continue;
        if (try available(&r.t.client, "/repos/{owner}/{repo}/pulls/{index}/comments/{id}/replies", "post")) {
            const replies = try r.t.repo.path(ctx.alloc, "/pulls/{d}/comments/{d}/replies", .{ r.n, id });
            return p.one(try r.t.client.sendValue(.POST, replies, .{ .body = text }), comment_fields);
        }
        const path = try r.path(shape.int(item, "pull_request_review_id"), "/comments");
        const line = shape.int(item, "position");
        const old = shape.int(item, "original_position");
        const file = shape.text(item, "path");
        if (file.len == 0 or (line <= 0 and old <= 0)) return ctx.fail("comment has no usable file position", .{});
        const posted = try r.t.client.sendValue(.POST, path, Inline{ .path = file, .body = text, .new_position = @max(0, line), .old_position = if (line > 0) 0 else old });
        return p.one(posted, comment_fields);
    }
    return ctx.fail("comment {d} was not found on pull request #{d}", .{ id, r.n });
}

const Inline = struct {
    path: []const u8,
    body: []const u8,
    new_position: i64 = 0,
    old_position: i64 = 0,

    fn contains(c: Inline, file: diff.File) bool {
        if (!eql(u8, file.path, c.path)) return false;
        var lines = std.mem.splitScalar(u8, file.text, '\n');
        var old: i64 = 0;
        var new: i64 = 0;
        var active = false;
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "@@ -")) {
                var nums = std.mem.tokenizeScalar(u8, line[4..], ' ');
                const left = nums.next() orelse return false;
                const right = nums.next() orelse return false;
                if (!std.mem.startsWith(u8, right, "+")) return false;
                old = start(left) orelse return false;
                new = start(right[1..]) orelse return false;
                active = true;
                continue;
            }
            if (!active or line.len == 0) continue;
            if (line[0] == '-' or line[0] == ' ') {
                if (c.old_position > 0 and old == c.old_position) return true;
                old +|= 1;
            }
            if (line[0] == '+' or line[0] == ' ') {
                if (c.new_position > 0 and new == c.new_position) return true;
                new +|= 1;
            }
        }
        return false;
    }

    fn start(range: []const u8) ?i64 {
        return std.fmt.parseInt(i64, range[0 .. std.mem.indexOfScalar(u8, range, ',') orelse range.len], 10) catch null;
    }
};

fn readInline(ctx: *Ctx, inv: *const Invocation) ![]const Inline {
    const path = inv.get("comments-file") orelse return &.{};
    if (eql(u8, path, "-") or path.len == 0) return common.usage(ctx, "--comments-file needs a file name", .{});
    const bytes = try common.readInput(ctx, path);
    const notes = json.parseFromSliceLeaky([]Inline, ctx.alloc, bytes, .{}) catch return common.usage(ctx, "invalid review comments array", .{});
    for (notes) |note| {
        if (code.blank(note.path) or code.blank(note.body) or note.new_position < 0 or note.old_position < 0 or (note.new_position == 0) == (note.old_position == 0)) return common.usage(ctx, "supply a path, body and exactly one positive line per comment", .{});
    }
    return notes;
}

fn validateDiff(ctx: *Ctx, r: *Reviews, notes: []const Inline, pr: json.Value) !void {
    const path = try r.t.repo.path(ctx.alloc, "/pulls/{d}.diff", .{r.n});
    const result = try r.t.client.call(.GET, path, .{ .accept = "text/plain" });
    const files = try diff.parse(ctx.alloc, result.body);
    for (notes) |note| {
        for (files) |file| {
            if (note.contains(file)) break;
        } else return common.usage(ctx, "the selected line of {s} is outside the diff", .{note.path});
    }
    const current = try pulls.view(ctx, &r.t, r.n);
    if (pulls.headSha(pr).len == 0 or !eql(u8, pulls.headSha(pr), pulls.headSha(current)) or !eql(u8, shape.text(pr, "base.sha"), shape.text(current, "base.sha"))) return ctx.fail("the pull request changed while checking comments", .{});
}

fn vote(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    var event: ?[]const u8 = null;
    for ([_][2][]const u8{ .{ "approve", "APPROVED" }, .{ "request-changes", "REQUEST_CHANGES" }, .{ "comment", "COMMENT" }, .{ "pending", "PENDING" } }) |v| {
        if (!inv.on(v[0])) continue;
        if (event != null) return common.usage(ctx, "choose only one review type", .{});
        event = v[1];
    }
    if (event == null and ctx.interactive()) {
        const answer = try ctx.prompt("Review type (approve, comment or request-changes)");
        if (eql(u8, answer, "approve")) return "APPROVED";
        if (eql(u8, answer, "comment")) return "COMMENT";
        if (eql(u8, answer, "request-changes")) return "REQUEST_CHANGES";
    }
    return event orelse common.usage(ctx, "select a review type with --approve, --request-changes or --comment", .{});
}

fn submit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const event = try vote(ctx, inv);
    const publish = eql(u8, inv.path(), "pr review submit");
    const approve = eql(u8, event, "APPROVED");
    const reject = eql(u8, event, "REQUEST_CHANGES");
    const comment = eql(u8, event, "COMMENT");
    const id = if (inv.arg(1)) |arg| try positive(ctx, arg) else null;
    const commit = try code.notBlank(ctx, inv, "commit");
    const notes = try readInline(ctx, inv);
    if (inv.on("editor") and (inv.given("body") or inv.given("body-file"))) return common.usage(ctx, "--editor conflicts with a supplied body", .{});
    if (inv.given("body") and inv.given("body-file")) return common.usage(ctx, "choose one source for the review body", .{});
    var r = try Reviews.open(ctx, inv);
    const pr = try pulls.view(ctx, &r.t, r.n);
    const me = try target.me(ctx, &r.t.client);
    if (approve or reject) {
        if (!pulls.isOpen(pr) or shape.on(pr, "merged")) return ctx.fail("only a comment can be submitted on a closed pull request", .{});
        if (std.ascii.eqlIgnoreCase(me, shape.text(pr, "user.login"))) return common.usage(ctx, "use --comment on your own pull request", .{});
    }
    if (notes.len > 0) {
        if (commit) |sha| if (!std.ascii.eqlIgnoreCase(sha, shape.text(pr, "head.sha"))) return common.usage(ctx, "inline comments require the current pull request head", .{});
        try validateDiff(ctx, &r, notes, pr);
    }
    const pending = try r.pending(me, id);
    if (publish and pending == null) return ctx.fail("no pending review to submit", .{});
    const initial = if (pending) |v| shape.text(v, "body") else "";
    const supplied = try body(ctx, inv, if (publish) initial else "");
    const has_notes = pending != null and shape.int(pending.?, "comments_count") > 0;
    var text = supplied orelse if (publish or comment or approve) initial else "";
    const needs = reject or (!approve and notes.len == 0 and !(comment and has_notes));
    if (needs and code.blank(text) and supplied == null and ctx.interactive()) text = try ctx.editText("REVIEW.md", initial);
    if (needs and code.blank(text)) return common.usage(ctx, "this review needs a nonempty body", .{});
    const only_notes = comment and notes.len == 0 and code.blank(text) and has_notes;
    if (only_notes and commit != null) return common.usage(ctx, "--commit needs new comments or a body", .{});
    if (!publish and pending != null and !inv.on("pending")) try common.confirm(ctx, inv, "Publish your pending review {d} and its comments on #{d}?", .{ shape.int(pending.?, "id"), r.n });
    const result = if (publish or only_notes)
        try r.t.client.sendValue(.POST, try r.path(shape.int(pending.?, "id"), ""), .{ .event = event, .body = text })
    else
        try r.t.client.sendValue(.POST, r.base, .{ .event = event, .body = text, .commit_id = commit orelse pulls.headSha(pr), .comments = notes });
    return p.one(result, shapes.review_fields);
}
