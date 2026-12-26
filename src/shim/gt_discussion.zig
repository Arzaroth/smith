//! What gt does alike for issues and pull requests: comments, attachments,
//! locking, pinning and the timeline. Forgejo serves both through its issue
//! endpoints, so the `pr` commands check that they have a pull request.
const std = @import("std");
const Io = std.Io;
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const public = @import("../cmd/discussion.zig");
const common = @import("gt_common.zig");
const read = @import("gt_read.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const text_flags = common.write_flags ++ [_][]const u8{ "body", "body-file", "editor" };
const removal_flags = common.repo_flags ++ [_][]const u8{ "host", "user", "yes" };

pub const answers = both("comment", &(text_flags ++ [_][]const u8{ "attachment", "create-if-none", "delete-last", "edit-last", "yes" }), commentLast) ++
    both("comment create", &(text_flags ++ [_][]const u8{"attachment"}), commentCreate) ++
    both("comment list", &common.in_repo, commentList) ++
    both("comment view", &common.write_flags, commentView) ++
    both("comment edit", &text_flags, commentEdit) ++
    both("comment delete", &removal_flags, commentDelete) ++
    attachments("attachment") ++ attachments("comment attachment") ++
    both("lock", &(common.write_flags ++ [_][]const u8{"reason"}), change) ++
    both("unlock", &common.write_flags, change) ++
    both("pin", &common.write_flags, change) ++
    both("unpin", &common.write_flags, change) ++
    both("timeline", &common.in_repo, timeline);

pub const refusals = [_]Tool.Refusal{};

const Run = @FieldType(Tool.Answer, "run");

fn both(comptime path: []const u8, comptime takes: []const []const u8, comptime run: Run) [2]Tool.Answer {
    return .{ .{ .path = "issue " ++ path, .takes = takes, .run = run }, .{ .path = "pr " ++ path, .takes = takes, .run = run } };
}

fn attachments(comptime group: []const u8) [12]Tool.Answer {
    return both(group ++ " list", &common.in_repo, attachmentList) ++
        both(group ++ " view", &common.write_flags, attachmentView) ++
        both(group ++ " upload", &(common.write_flags ++ [_][]const u8{"name"}), attachmentUpload) ++
        both(group ++ " edit", &(common.write_flags ++ [_][]const u8{"name"}), attachmentEdit) ++
        both(group ++ " delete", &removal_flags, attachmentDelete) ++
        both(group ++ " download", &(common.repo_flags ++ [_][]const u8{ "host", "user", "clobber", "dir", "output", "skip-existing" }), attachmentDownload);
}

pub const comment_fields = shape.sorted(&.{
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "body" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "issue_number", .as = .{ .with = commentedOn } },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
});

fn commentedOn(_: Allocator, v: json.Value) !json.Value {
    return .{ .integer = subjectOf(v) };
}

fn subjectOf(c: json.Value) i64 {
    for ([_][]const u8{ "issue_url", "pull_request_url" }) |key| {
        const url = shape.text(c, key);
        if (url.len > 0) return std.fmt.parseInt(i64, std.fs.path.basenamePosix(url), 10) catch 0;
    }
    return 0;
}

const event_fields = shape.sorted(&.{
    .{ .name = "assignee", .as = .login_or_null },
    .{ .name = "assignee_team", .from = "assignee_team.name", .as = .text_or_null },
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "body", .as = .{ .with = bodyFor(&.{ "comment", "code", "review", "dismiss_review" }, .whole) } },
    .{ .name = "created_at", .as = .time },
    .{ .name = "deadline", .as = .{ .with = bodyFor(&.{ "added_deadline", "modified_deadline" }, .first) } },
    .{ .name = "dependent_issue", .as = .{ .with = dependentIssue } },
    .{ .name = "duration", .as = .{ .with = bodyFor(&.{ "add_time_manual", "stop_tracking", "delete_time_manual" }, .whole) } },
    .{ .name = "id", .as = .int },
    .{ .name = "label", .as = .{ .with = labelName } },
    .{ .name = "label_added", .as = .{ .with = labelAdded } },
    .{ .name = "milestone", .as = .{ .with = titleOf("milestone") } },
    .{ .name = "new_title", .as = .{ .with = renamed("new_title") } },
    .{ .name = "old_deadline", .as = .{ .with = oldDeadline } },
    .{ .name = "old_milestone", .as = .{ .with = titleOf("old_milestone") } },
    .{ .name = "old_title", .as = .{ .with = renamed("old_title") } },
    .{ .name = "removed_assignee", .as = .{ .with = removedAssignee } },
    .{ .name = "type" },
    .{ .name = "url", .from = "html_url" },
});

const Convert = @FieldType(shape.As, "with");

fn isEvent(v: json.Value, name: []const u8) bool {
    return std.mem.eql(u8, shape.text(v, "type"), name);
}

/// Forgejo keeps what an event is about in its body, a changed deadline as
/// `new|old`.
fn bodyFor(comptime events: []const []const u8, comptime part: enum { whole, first }) Convert {
    return struct {
        fn get(_: Allocator, v: json.Value) !json.Value {
            if (!surface.contains(events, shape.text(v, "type"))) return .null;
            const body = shape.text(v, "body");
            return shapes.string(if (part == .whole) body else body[0 .. std.mem.indexOfScalar(u8, body, '|') orelse body.len]);
        }
    }.get;
}

fn oldDeadline(_: Allocator, v: json.Value) !json.Value {
    const body = shape.text(v, "body");
    if (isEvent(v, "removed_deadline")) return shapes.string(body);
    if (!isEvent(v, "modified_deadline")) return .null;
    return shapes.string(if (std.mem.indexOfScalar(u8, body, '|')) |i| body[i + 1 ..] else "");
}

fn titleOf(comptime key: []const u8) Convert {
    return struct {
        fn get(_: Allocator, v: json.Value) !json.Value {
            return if (shape.at(v, key) == .object) shapes.string(shape.text(v, key ++ ".title")) else .null;
        }
    }.get;
}

fn renamed(comptime key: []const u8) Convert {
    return struct {
        fn get(_: Allocator, v: json.Value) !json.Value {
            return if (isEvent(v, "change_title")) shapes.string(shape.text(v, key)) else .null;
        }
    }.get;
}

fn labelName(_: Allocator, v: json.Value) !json.Value {
    return if (shape.at(v, "label") == .object) shapes.string(shape.text(v, "label.name")) else .null;
}

fn labelAdded(_: Allocator, v: json.Value) !json.Value {
    return if (shape.at(v, "label") == .object) .{ .bool = std.mem.eql(u8, shape.text(v, "body"), "1") } else .null;
}

fn removedAssignee(_: Allocator, v: json.Value) !json.Value {
    return if (shape.at(v, "assignee") == .object or shape.at(v, "assignee_team") == .object) .{ .bool = shape.on(v, "removed_assignee") } else .null;
}

fn dependentIssue(alloc: Allocator, v: json.Value) !json.Value {
    if (shape.at(v, "dependent_issue.repository") != .object) return .null;
    return shapes.string(try std.fmt.allocPrint(alloc, "{s}#{d}", .{ shape.text(v, "dependent_issue.repository.full_name"), shape.int(v, "dependent_issue.number") }));
}

const Kind = enum {
    issue,
    pull,

    fn of(inv: *const Invocation) Kind {
        return if (std.mem.startsWith(u8, inv.path(), "pr ")) .pull else .issue;
    }
};

pub const Subject = struct {
    place: target.Place,
    n: u64,

    fn name(s: *const Subject, ctx: *Ctx) ![]const u8 {
        return std.fmt.allocPrint(ctx.alloc, "{s}/{s}#{d}", .{ s.place.repo.owner, s.place.repo.name, s.n });
    }
};

/// The issue or pull request the first argument names.
fn subject(ctx: *Ctx, inv: *const Invocation) !Subject {
    return if (Kind.of(inv) == .pull) pull(ctx, inv, inv.arg(0)) else numbered(ctx, inv, inv.arg(0).?);
}

/// Its issue, having checked that a `pr` command was given a pull request.
fn discussion(ctx: *Ctx, inv: *const Invocation, s: *Subject) !json.Value {
    const item = try s.place.client.getValue(try s.place.repo.path(ctx.alloc, "/issues/{d}", .{s.n}));
    if (Kind.of(inv) == .pull and shape.at(item, "pull_request") != .object) return ctx.fail("{s} is an issue, not a pull request", .{try s.name(ctx)});
    return item;
}

pub fn numbered(ctx: *Ctx, inv: *const Invocation, arg: []const u8) !Subject {
    const raw = std.mem.trim(u8, arg, " \t");
    const ref = common.reference(raw) orelse return common.usage(ctx, "invalid number \"{s}\": use N, #N, OWNER/REPO#N or a URL", .{arg});
    return .{ .place = try target.repository(ctx, inv, ref.repo), .n = ref.number };
}

/// Whether gt reads `arg` as a number or URL, valid or not, and not as a
/// branch: `fix#12` is a branch.
fn isReference(arg: []const u8) bool {
    if (std.mem.indexOf(u8, arg, "://") != null) return true;
    const hash = std.mem.indexOfScalar(u8, arg, '#') orelse return if (std.fmt.parseInt(i64, arg, 10)) |_| true else |_| false;
    return hash == 0 or std.mem.indexOfScalar(u8, arg[0..hash], '/') != null;
}

/// The pull request `arg` names by number, URL or branch, or the one of the
/// current branch: an open one, else the closed one changed last.
pub fn pull(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !Subject {
    const raw = std.mem.trim(u8, arg orelse {
        if (inv.given("repo")) return common.usage(ctx, "{s} requires a pull request number, URL or branch with --repo", .{inv.path()});
        return currentPull(ctx, inv);
    }, " \t");
    if (raw.len == 0) return common.usage(ctx, "the pull request cannot be empty", .{});
    if (isReference(raw)) return numbered(ctx, inv, raw);
    var t = try target.repository(ctx, inv, null);
    const colon = std.mem.indexOfScalar(u8, raw, ':');
    const head: Head = .{ .source = raw[0 .. colon orelse 0], .branch = if (colon) |c| raw[c + 1 ..] else raw };
    const n = try openPull(ctx, &t, try openPulls(ctx, &t), head) orelse try closedPull(ctx, &t, head) orelse
        return ctx.fail("no pull request for branch \"{s}\" in {s}; pass a number, URL or branch", .{ raw, try t.repo.fullName(ctx.alloc) });
    return .{ .place = t, .n = n };
}

/// Where a pull request comes from. `source` is an owner, a repository, or
/// "" for any.
const Head = struct {
    source: []const u8,
    branch: []const u8,

    pub fn keep(h: Head, v: json.Value) !bool {
        if (!std.mem.eql(u8, shapes.headName(v), h.branch)) return false;
        const from = shapes.headRepository(v);
        const owner = from[0 .. std.mem.indexOfScalar(u8, from, '/') orelse from.len];
        return h.source.len == 0 or std.ascii.eqlIgnoreCase(h.source, owner) or std.ascii.eqlIgnoreCase(h.source, from);
    }
};

fn openPulls(ctx: *Ctx, t: *target.Place) ![]const json.Value {
    return t.client.listValues(try t.repo.path(ctx.alloc, "/pulls?state=open", .{}), std.math.maxInt(u32), null);
}

fn openPull(ctx: *Ctx, t: *target.Place, open: []const json.Value, head: Head) !?u64 {
    var found: ?u64 = null;
    for (open) |v| if (try head.keep(v)) {
        if (found != null) return ctx.fail("branch \"{s}\" has several open pull requests in {s}; pass a number", .{ head.branch, try t.repo.fullName(ctx.alloc) });
        found = @intCast(shape.int(v, "number"));
    };
    return found;
}

fn closedPull(ctx: *Ctx, t: *target.Place, head: Head) !?u64 {
    const found = try t.client.listMatching(try t.repo.path(ctx.alloc, "/pulls?state=closed&sort=recentupdate", .{}), 1, null, head);
    return if (found.len > 0) @intCast(shape.int(found[0], "number")) else null;
}

fn currentPull(ctx: *Ctx, inv: *const Invocation) !Subject {
    const branch = try git.currentBranch(ctx) orelse return common.usage(ctx, "not on a branch; pass a pull request number, URL or branch", .{});
    var t = try target.repository(ctx, inv, null);
    const here = try t.repo.fullName(ctx.alloc);
    const recorded = try recordedPull(ctx, &t, branch);
    if (recorded) |r| if (r.open) return .{ .place = t, .n = r.n };

    const open = try openPulls(ctx, &t);
    const pushed = try pushedAs(ctx, branch);
    const own: Head = .{ .source = here, .branch = branch };
    if (pushed) |p| if (try openPull(ctx, &t, open, p)) |n| return .{ .place = t, .n = n };
    if (try openPull(ctx, &t, open, own)) |n| return .{ .place = t, .n = n };
    if (recorded) |r| return .{ .place = t, .n = r.n };
    if (std.mem.startsWith(u8, branch, "pr/")) if (std.fmt.parseInt(u64, branch[3..], 10)) |n| {
        if (n > 0) return .{ .place = t, .n = n };
    } else |_| {};

    // The default branch is the head of no pull request but by accident.
    const default = shape.text(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "default_branch");
    for ([_]?Head{ pushed, own }) |candidate| {
        const head = candidate orelse continue;
        if (std.mem.eql(u8, head.branch, default) and std.ascii.eqlIgnoreCase(head.source, here)) continue;
        if (try closedPull(ctx, &t, head)) |n| return .{ .place = t, .n = n };
    }
    return ctx.fail("no pull request for branch \"{s}\" in {s}; pass a number, URL or branch", .{ branch, here });
}

/// The pull request `gt pr checkout` recorded for the branch.
fn recordedPull(ctx: *Ctx, t: *target.Place, branch: []const u8) !?struct { n: u64, open: bool } {
    const n = std.fmt.parseInt(u64, try branchConfig(ctx, branch, "gitea-cli-pr") orelse return null, 10) catch return null;
    if (n == 0) return null;
    if (try branchConfig(ctx, branch, "gitea-cli-base-remote")) |name| {
        const owns = for (try git.remotes(ctx)) |r| {
            if (!std.mem.eql(u8, r.name, name)) continue;
            const u = r.parse() orelse continue;
            break std.ascii.eqlIgnoreCase(u.owner, t.repo.owner) and std.ascii.eqlIgnoreCase(u.repo, t.repo.name);
        } else false;
        if (!owns) return null;
    }
    const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}), .{});
    return .{ .n = n, .open = !r.ok() or std.mem.eql(u8, shape.text(try t.client.parseValue(r.body), "state"), "open") };
}

fn branchConfig(ctx: *Ctx, branch: []const u8, key: []const u8) !?[]const u8 {
    const value = try git.capture(ctx, &.{ "config", "--get", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.{s}", .{ branch, key }) }) orelse return null;
    const text = std.mem.trim(u8, value, " \r\n");
    return if (text.len > 0) text else null;
}

/// The repository and branch the current branch is pushed to.
fn pushedAs(ctx: *Ctx, branch: []const u8) !?Head {
    const ref = std.mem.trim(u8, try git.capture(ctx, &.{ "rev-parse", "--symbolic-full-name", "--verify", "--end-of-options", try std.fmt.allocPrint(ctx.alloc, "{s}@{{push}}", .{branch}) }) orelse return null, " \r\n");
    for (try git.remotes(ctx)) |r| {
        const prefix = try std.fmt.allocPrint(ctx.alloc, "refs/remotes/{s}/", .{r.name});
        if (!std.mem.startsWith(u8, ref, prefix)) continue;
        const u = r.parse() orelse return null;
        return .{ .source = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ u.owner, u.repo }), .branch = ref[prefix.len..] };
    }
    return null;
}

/// Prints what a command made: its JSON when asked for, else its URL.
pub fn created(ctx: *Ctx, p: *const common.Printer, item: json.Value, fields: []const shape.Field, url: []const u8) !void {
    if (p.out != null) _ = try p.one(item, fields) else try ctx.out.print("{s}\n", .{try term.clean(ctx.alloc, url, false)});
}

/// Every value of a flag that repeats, commas and all.
pub fn repeated(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, name)) try all.append(ctx.alloc, v);
    return all.items;
}

pub const Upload = struct { name: []const u8, file: Io.File, size: u64 };

/// Opens the files to attach, so that a missing one is found before any request.
pub fn openFiles(ctx: *Ctx, paths: []const []const u8) ![]const Upload {
    var files: std.ArrayList(Upload) = .empty;
    errdefer closeFiles(ctx, files.items);
    for (paths) |path| {
        const at = try common.inCwd(ctx, path);
        const info = Io.Dir.cwd().statFile(ctx.io, at, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        if (info.kind != .file) return common.usage(ctx, "{s} is not a regular file", .{path});
        const file = Io.Dir.cwd().openFile(ctx.io, at, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        try files.append(ctx.alloc, .{ .name = std.fs.path.basename(path), .file = file, .size = info.size });
    }
    return files.items;
}

pub fn closeFiles(ctx: *Ctx, files: []const Upload) void {
    for (files) |f| f.file.close(ctx.io);
}

pub fn upload(ctx: *Ctx, client: *api.Client, assets: []const u8, u: Upload) !json.Value {
    const r = try client.uploadFile(try std.fmt.allocPrint(ctx.alloc, "{s}?name={s}", .{ assets, try api.escape(ctx.alloc, u.name) }), u.name, u.file, u.size);
    return client.parseValue(r.body);
}

/// Attaches the files to something just created, going on past those that
/// fail. Whether all of them were attached.
pub fn attach(ctx: *Ctx, client: *api.Client, assets: []const u8, files: []const Upload, what: []const u8) !bool {
    var all = true;
    for (files) |f| _ = upload(ctx, client, assets, f) catch |e| switch (e) {
        error.Reported, error.AuthRequired => {
            try ctx.err.print("{s} was created, but {s} was not attached\n", .{ what, f.name });
            all = false;
        },
        else => return e,
    };
    return all;
}

const Text = struct {
    given: ?[]const u8,

    /// Checks `--body`, `--body-file` and `--editor` before any request.
    fn init(ctx: *Ctx, inv: *const Invocation, needed: bool) !Text {
        if (inv.on("editor")) for ([_][]const u8{ "body", "body-file" }) |flag| if (inv.given(flag)) return common.usage(ctx, "--editor cannot be combined with --{s}", .{flag});
        const given = try common.written(ctx, inv, "body", "body-file");
        if (given) |g| {
            if (blank(g)) return empty(ctx);
        } else if (needed and !inv.on("editor") and !ctx.interactive()) return common.usage(ctx, "a comment requires --body, --body-file or --editor when not running interactively", .{});
        return .{ .given = given };
    }

    fn get(t: Text, ctx: *Ctx, initial: []const u8) ![]const u8 {
        const body = t.given orelse try ctx.editText("COMMENT.md", initial);
        return if (blank(body)) empty(ctx) else body;
    }

    fn empty(ctx: *Ctx) error{Usage} {
        return common.usage(ctx, "the comment cannot be empty", .{});
    }
};

pub fn blank(s: []const u8) bool {
    return std.mem.trim(u8, s, &std.ascii.whitespace).len == 0;
}

fn commentCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    return comment(ctx, inv, &p, .add);
}

const Last = enum { add, edit, delete };

fn commentLast(ctx: *Ctx, inv: *const Invocation) !u8 {
    const own = [_][]const u8{ "body", "body-file", "editor", "attachment", "edit-last", "create-if-none", "delete-last" };
    if (inv.arg(0) == null) {
        for (own) |flag| {
            if (inv.given(flag)) break;
        } else {
            try ctx.out.writeAll("Comment on a pull request: gt pr comment [<number> | <url> | <branch>] --body <text>\n");
            return 0;
        }
    }
    const p = try common.Printer.init(ctx, inv);
    const editing = inv.on("edit-last");
    const deleting = inv.on("delete-last");
    if (inv.on("create-if-none") and !editing) return common.usage(ctx, "--create-if-none requires --edit-last", .{});
    if (editing and deleting) return common.usage(ctx, "--edit-last cannot be combined with --delete-last", .{});
    if (deleting) for ([_][]const u8{ "body", "body-file", "editor" }) |flag| if (inv.given(flag)) return common.usage(ctx, "--delete-last cannot be combined with --{s}", .{flag});
    if ((editing or deleting) and inv.given("attachment")) return common.usage(ctx, "--attachment cannot be combined with --{s}", .{if (editing) "edit-last" else "delete-last"});
    if (deleting and p.out != null) return common.usage(ctx, "--delete-last prints nothing for --json, --jq, --template or --csv", .{});
    if (deleting and !inv.on("yes") and !ctx.interactive()) return common.usage(ctx, "--delete-last requires --yes when not running interactively", .{});
    return comment(ctx, inv, &p, if (editing) .edit else if (deleting) .delete else .add);
}

fn comment(ctx: *Ctx, inv: *const Invocation, p: *const common.Printer, last: Last) !u8 {
    const text = try Text.init(ctx, inv, last != .delete);
    const files = try openFiles(ctx, try repeated(ctx, inv, "attachment"));
    defer closeFiles(ctx, files);
    var s = try subject(ctx, inv);
    const item = try discussion(ctx, inv, &s);
    const client = &s.place.client;
    const path = try s.place.repo.path(ctx.alloc, "/issues/{d}/comments", .{s.n});
    if (last != .add) {
        const me = try target.me(ctx, client);
        const all = try comments(client, path);
        var i = all.len;
        while (i > 0) {
            i -= 1;
            if (!std.ascii.eqlIgnoreCase(shape.text(all[i], "user.login"), me)) continue;
            return if (last == .edit) editComment(ctx, inv, p, &s.place, all[i], text) else deleteComment(ctx, inv, &s.place, all[i]);
        }
        if (!inv.on("create-if-none")) return ctx.fail("{s} has no comments on {s}", .{ me, try s.name(ctx) });
    }
    const posted = try client.sendValue(.POST, path, .{ .body = try text.get(ctx, "") });
    try common.done(ctx, inv, "Commented on {s}", .{try common.titled(ctx, s.place.repo, s.n, item)});
    const attached = try attach(ctx, client, try s.place.repo.path(ctx.alloc, "/issues/comments/{d}/assets", .{shape.int(posted, "id")}), files, "the comment");
    try created(ctx, p, posted, comment_fields, shape.text(posted, "html_url"));
    return if (attached) 0 else 1;
}

/// The endpoint has no pages.
fn comments(client: *api.Client, path: []const u8) ![]const json.Value {
    const all = try client.getValue(path);
    return if (all == .array) all.array.items else &.{};
}

fn commentList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try subject(ctx, inv);
    if (Kind.of(inv) == .pull) _ = try discussion(ctx, inv, &s);
    const all = try comments(&s.place.client, try s.place.repo.path(ctx.alloc, "/issues/{d}/comments", .{s.n}));
    try p.hint(all.len);
    const page = p.window(all);
    if (p.out != null) return p.list(page, comment_fields, &.{});
    for (page, 0..) |c, i| {
        if (i > 0) try ctx.out.writeByte('\n');
        try ctx.out.print("#{d}\t{s}\t{s}\n{s}\n", .{ shape.int(c, "id"), shape.text(c, "user.login"), shape.text(c, "created_at"), try term.clean(ctx.alloc, shape.text(c, "body"), true) });
    }
    return 0;
}

pub fn id(ctx: *Ctx, arg: []const u8) !u64 {
    const bare = if (std.mem.startsWith(u8, arg, "#")) arg[1..] else arg;
    const n = std.fmt.parseInt(u64, bare, 10) catch 0;
    return if (n > 0) n else common.usage(ctx, "invalid ID \"{s}\": use a positive number", .{arg});
}

/// The comment an argument names. To change it, its ID is enough: the server
/// answers 204, without the comment, for one left on a line of a review.
fn commentById(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64, changing: bool) !json.Value {
    const path = try t.repo.path(ctx.alloc, "/issues/comments/{d}", .{n});
    const r = try t.client.raw(.GET, path, .{});
    if (r.status == 204) {
        if (!changing) return ctx.fail("comment {d} belongs to a review; read it with `gt pr review`", .{n});
        var bare: json.ObjectMap = .empty;
        try bare.put(ctx.alloc, "id", .{ .integer = @intCast(n) });
        return .{ .object = bare };
    }
    if (!r.ok()) return t.client.failStatus(.GET, path, r);
    const c = try t.client.parseValue(r.body);
    if (Kind.of(inv) == .pull and shape.text(c, "pull_request_url").len == 0) return ctx.fail("comment {d} is on an issue, not a pull request; use `gt {s}`", .{ n, try std.mem.concat(ctx.alloc, u8, &.{ "issue", inv.path()[2..] }) });
    return c;
}

fn commentName(ctx: *Ctx, t: *const target.Place, c: json.Value) ![]const u8 {
    const n = subjectOf(c);
    const on = if (n > 0) try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n}) else "";
    return std.fmt.allocPrint(ctx.alloc, "comment {d} on {s}/{s}{s}", .{ shape.int(c, "id"), t.repo.owner, t.repo.name, on });
}

fn commentView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const n = try id(ctx, inv.arg(0).?);
    var t = try target.repository(ctx, inv, null);
    return p.one(try commentById(ctx, inv, &t, n, false), comment_fields);
}

fn commentEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const text = try Text.init(ctx, inv, true);
    const n = try id(ctx, inv.arg(0).?);
    var t = try target.repository(ctx, inv, null);
    return editComment(ctx, inv, &p, &t, try commentById(ctx, inv, &t, n, true), text);
}

fn editComment(ctx: *Ctx, inv: *const Invocation, p: *const common.Printer, t: *target.Place, c: json.Value, text: Text) !u8 {
    if (text.given == null and shape.text(c, "user.login").len == 0) return common.usage(ctx, "a comment on a line of a review is edited with --body or --body-file: smith cannot read what it says", .{});
    const body = try text.get(ctx, shape.text(c, "body"));
    const path = try t.repo.path(ctx.alloc, "/issues/comments/{d}", .{shape.int(c, "id")});
    const r = try t.client.raw(.PATCH, path, .{ .body = try json.Stringify.valueAlloc(ctx.alloc, .{ .body = body }, .{}) });
    if (!r.ok()) return t.client.failStatus(.PATCH, path, r);
    if (r.status == 204) return timelineEvent(ctx, t, c, "edited");
    var edited = try t.client.parseValue(r.body);
    try edited.object.put(ctx.alloc, "body", shapes.string(body));
    try common.done(ctx, inv, "Edited {s}", .{try commentName(ctx, t, c)});
    return if (p.out != null) p.one(edited, comment_fields) else 0;
}

fn timelineEvent(ctx: *Ctx, t: *const target.Place, c: json.Value, verb: []const u8) Ctx.Error {
    return ctx.fail("comment {d} in {s}/{s} is an event of the timeline, such as a label or title change, which cannot be {s}", .{ shape.int(c, "id"), t.repo.owner, t.repo.name, verb });
}

fn commentDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const n = try id(ctx, inv.arg(0).?);
    var t = try target.repository(ctx, inv, null);
    return deleteComment(ctx, inv, &t, try commentById(ctx, inv, &t, n, true));
}

fn deleteComment(ctx: *Ctx, inv: *const Invocation, t: *target.Place, c: json.Value) !u8 {
    const name = try commentName(ctx, t, c);
    const line = try term.truncate(ctx.alloc, std.mem.trim(u8, try term.clean(ctx.alloc, shape.text(c, "body"), false), " "), 60);
    if (line.len > 0) try common.confirm(ctx, inv, "Delete {s} (\"{s}\")?", .{ name, line }) else try common.confirm(ctx, inv, "Delete {s}?", .{name});
    const path = try t.repo.path(ctx.alloc, "/issues/comments/{d}", .{shape.int(c, "id")});
    const r = try t.client.raw(.DELETE, path, .{});
    if (r.status == 400) return timelineEvent(ctx, t, c, "deleted");
    if (!r.ok()) return t.client.failStatus(.DELETE, path, r);
    try common.done(ctx, inv, "Deleted {s}", .{name});
    return 0;
}

/// Where a command's attachments are: on an issue, a pull request or a comment.
const Shelf = struct { place: target.Place, path: []const u8, where: []const u8 };

fn shelf(ctx: *Ctx, inv: *const Invocation) !Shelf {
    if (std.mem.indexOf(u8, inv.path(), " comment ") != null) {
        const n = try id(ctx, inv.arg(0).?);
        var t = try target.repository(ctx, inv, null);
        const c = try commentById(ctx, inv, &t, n, true);
        return .{ .place = t, .path = try t.repo.path(ctx.alloc, "/issues/comments/{d}/assets", .{n}), .where = try commentName(ctx, &t, c) };
    }
    var s = try numbered(ctx, inv, inv.arg(0).?);
    if (Kind.of(inv) == .pull) _ = try discussion(ctx, inv, &s);
    return .{ .place = s.place, .path = try s.place.repo.path(ctx.alloc, "/issues/{d}/assets", .{s.n}), .where = try s.name(ctx) };
}

fn attachmentPath(ctx: *Ctx, s: *const Shelf, n: u64) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{s}/{d}", .{ s.path, n });
}

fn attachmentList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try shelf(ctx, inv);
    const all = try comments(&s.place.client, s.path);
    try p.hint(all.len);
    return p.list(p.window(all), shapes.asset_fields, &.{ "id", "name", "size", "download_count", "created_at", "url" });
}

fn attachmentView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const n = try id(ctx, inv.arg(1).?);
    var s = try shelf(ctx, inv);
    return p.one(try s.place.client.getValue(try attachmentPath(ctx, &s, n)), shapes.asset_fields);
}

fn attachmentUpload(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    for (inv.positionals) |arg| if (blank(arg)) return common.usage(ctx, "the arguments cannot be empty", .{});
    if (inv.get("name")) |n| if (blank(n)) return common.usage(ctx, "--name cannot be empty", .{});
    const files = try openFiles(ctx, inv.positionals[1..]);
    defer closeFiles(ctx, files);
    var file = files[0];
    if (inv.get("name")) |n| file.name = n;
    var s = try shelf(ctx, inv);
    const item = try upload(ctx, &s.place.client, s.path, file);
    try common.done(ctx, inv, "Uploaded {s} to {s}", .{ shape.text(item, "name"), s.where });
    try created(ctx, &p, item, shapes.asset_fields, shape.text(item, "browser_download_url"));
    return 0;
}

fn attachmentEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = inv.get("name") orelse "";
    if (blank(name)) return common.usage(ctx, "supply a nonempty --name", .{});
    const n = try id(ctx, inv.arg(1).?);
    var s = try shelf(ctx, inv);
    const item = try s.place.client.sendValue(.PATCH, try attachmentPath(ctx, &s, n), .{ .name = name });
    try common.done(ctx, inv, "Renamed attachment {d} on {s} to {s}", .{ n, s.where, name });
    return if (p.out != null) p.one(item, shapes.asset_fields) else 0;
}

fn attachmentDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const n = try id(ctx, inv.arg(1).?);
    var s = try shelf(ctx, inv);
    const path = try attachmentPath(ctx, &s, n);
    const item = try s.place.client.getValue(path);
    const name = try term.clean(ctx.alloc, shape.text(item, "name"), false);
    try common.confirm(ctx, inv, "Delete attachment {d} ({s}) on {s}?", .{ n, name, s.where });
    _ = try s.place.client.call(.DELETE, path, .{});
    try common.done(ctx, inv, "Deleted attachment {d} ({s}) on {s}", .{ n, name, s.where });
    return 0;
}

fn attachmentDownload(ctx: *Ctx, inv: *const Invocation) !u8 {
    const out = inv.get("output") orelse "";
    const dir = inv.get("dir") orelse "";
    const piped = std.mem.eql(u8, out, "-");
    const clobber = inv.on("clobber");
    const keeping = inv.on("skip-existing");
    if (out.len > 0 and dir.len > 0) return common.usage(ctx, "--output cannot be combined with --dir", .{});
    if (clobber and keeping) return common.usage(ctx, "--clobber cannot be combined with --skip-existing", .{});
    if (piped and (clobber or keeping)) return common.usage(ctx, "--{s} cannot be combined with --output -", .{if (clobber) "clobber" else "skip-existing"});
    const n = try id(ctx, inv.arg(1).?);
    var s = try shelf(ctx, inv);
    const client = &s.place.client;
    const item = try client.getValue(try attachmentPath(ctx, &s, n));
    const uuid = shape.text(item, "uuid");
    if (uuid.len == 0 or std.mem.indexOfAny(u8, uuid, "/\\.") != null) return ctx.fail("the server did not say where attachment {d} is", .{n});
    const url = try std.fmt.allocPrint(ctx.alloc, "{s}/attachments/{s}", .{ try client.host.webBase(ctx.alloc), uuid });
    if (piped) return pipeOut(ctx, client, url);

    const cwd = Io.Dir.cwd();
    var path = if (out.len > 0) try common.inCwd(ctx, out) else out;
    const into = path.len == 0 or path[path.len - 1] == '/' or if (cwd.statFile(ctx.io, path, .{})) |info| info.kind == .directory else |_| false;
    if (into) {
        const name = shape.text(item, "name");
        const cleaned = try term.clean(ctx.alloc, name, false);
        if (!isFileName(name) or !std.mem.eql(u8, name, cleaned)) return common.usage(ctx, "cannot use \"{s}\" as a file name; pass --output", .{cleaned});
        path = try std.fs.path.join(ctx.alloc, &.{ if (path.len > 0) path else try common.inCwd(ctx, if (dir.len > 0) dir else "."), name });
    }
    if (cwd.statFile(ctx.io, path, .{ .follow_symlinks = false })) |_| {
        if (keeping) {
            try common.warn(ctx, "Skipped attachment {d} on {s}: {s} exists", .{ n, s.where, path });
            return 0;
        }
        if (!clobber) return common.usage(ctx, "{s} already exists; pass --clobber to replace it or --skip-existing to keep it", .{path});
    } else |e| if (e != error.FileNotFound) return ctx.fail("cannot write {s}: {t}", .{ path, e });
    if (std.fs.path.dirname(path)) |parent| cwd.createDirPath(ctx.io, parent) catch |e| return ctx.fail("cannot create {s}: {t}", .{ parent, e });
    const size = try client.download(url, path, clobber);
    try common.done(ctx, inv, "Downloaded {s} ({s}) to {s}", .{ shape.text(item, "name"), try term.size(ctx.alloc, @intCast(size)), path });
    return 0;
}

/// A terminal gets text only, without its control sequences.
fn pipeOut(ctx: *Ctx, client: *api.Client, url: []const u8) !u8 {
    if (!ctx.stdout_tty) {
        const r = try client.raw(.GET, url, .{ .accept = "*/*", .sink = ctx.out });
        return if (r.ok()) 0 else client.failStatus(.GET, url, r);
    }
    const r = try client.call(.GET, url, .{ .accept = "*/*" });
    if (std.mem.indexOfScalar(u8, r.body, 0) != null or !std.unicode.utf8ValidateSlice(r.body)) return common.usage(ctx, "refusing to write binary data to the terminal; pass --output FILE or redirect standard output", .{});
    try ctx.out.writeAll(try term.clean(ctx.alloc, r.body, true));
    return 0;
}

/// Whether a name from the server is safe to save a file under.
fn isFileName(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    for (name) |c| if (c < 0x20 or c == 0x7f or c == '/' or c == '\\') return false;
    return true;
}

test isFileName {
    for ([_][]const u8{ "a.txt", "..a", "é b" }) |s| try std.testing.expect(isFileName(s));
    for ([_][]const u8{ "", ".", "..", "a/b", "..\\a", "a\nb", "\x1b[2J" }) |s| try std.testing.expect(!isFileName(s));
}

const Change = enum {
    lock,
    unlock,
    pin,
    unpin,

    fn locks(c: Change) bool {
        return c == .lock or c == .unlock;
    }

    fn sets(c: Change) bool {
        return c == .lock or c == .pin;
    }

    fn past(c: Change) []const u8 {
        return switch (c) {
            .lock => "Locked",
            .unlock => "Unlocked",
            .pin => "Pinned",
            .unpin => "Unpinned",
        };
    }
};

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
    const to = std.meta.stringToEnum(Change, inv.path()[std.mem.indexOfScalar(u8, inv.path(), ' ').? + 1 ..]).?;
    if (Kind.of(inv) == .pull) {
        const p = try common.Printer.init(ctx, inv);
        var s = try pull(ctx, inv, inv.arg(0));
        var item = try changeOne(ctx, inv, &s.place, s.n, to);
        if (p.out == null) return 0;
        if (p.wantsReviews()) try read.withReviews(ctx, &s.place, &item, s.n);
        return p.one(item, shapes.pull_fields);
    }
    var chosen = try common.references(ctx, inv, inv.positionals);
    var batch = try common.Batch.init(ctx, inv, chosen.numbers.len);
    for (chosen.numbers) |n| try batch.add(try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n}), changeOne(ctx, inv, &chosen.place, n, to));
    return batch.finish(shapes.issue_fields);
}

fn changeOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64, to: Change) !json.Value {
    const pulls = Kind.of(inv) == .pull;
    var item = try t.client.getValue(try t.repo.path(ctx.alloc, "/{s}/{d}", .{ if (pulls) "pulls" else "issues", n }));
    const noun = if (pulls) "pull request" else common.noun(item);
    const title = try common.titled(ctx, t.repo, n, item);
    const now = if (to.locks()) shape.on(item, "is_locked") else shape.int(item, "pin_order") > 0;
    if (now == to.sets()) {
        try common.warn(ctx, "{c}{s} {s} is {s} {s}", .{ std.ascii.toUpper(noun[0]), noun[1..], title, if (now) "already" else "not", if (to.locks()) "locked" else "pinned" });
        return item;
    }
    const path = try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, if (to.locks()) "lock" else "pin" });
    switch (to) {
        .lock => {
            const reason = inv.get("reason") orelse "";
            try t.client.sendNoContent(.PUT, path, .{ .reason = if (blank(reason)) public.no_reason else reason });
        },
        .pin => _ = try t.client.call(.POST, path, .{}),
        .unlock, .unpin => _ = try t.client.call(.DELETE, path, .{}),
    }
    if (to.locks()) try item.object.put(ctx.alloc, "is_locked", .{ .bool = to.sets() }) else try item.object.put(ctx.alloc, "pin_order", .{ .integer = @intFromBool(to.sets()) });
    try common.done(ctx, inv, "{s} {s} {s}", .{ to.past(), noun, title });
    return item;
}

fn timeline(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try subject(ctx, inv);
    if (Kind.of(inv) == .pull) _ = try discussion(ctx, inv, &s);
    const events = try p.fetch(&s.place.client, try s.place.repo.path(ctx.alloc, "/issues/{d}/timeline", .{s.n}), null);
    if (p.out == null or p.wants("dependent_issue")) for (events) |event| try hideInvisible(ctx, &s.place, event);
    if (p.out != null) return p.list(events, event_fields, &.{});
    var table: term.Table = .{};
    for (events) |event| try table.add(ctx.alloc, &.{
        .{ .text = try term.when(ctx, shape.text(event, "created_at")), .color = .dim },
        .{ .text = shape.text(event, "user.login"), .color = .bold },
        .{ .text = try term.clean(ctx.alloc, try (try api.decode(public.Event, ctx, event)).describe(ctx.alloc), false) },
    });
    try table.write(ctx);
    return 0;
}

/// The timeline of a public repository also names issues of private ones, so
/// an issue elsewhere is left out unless this account can read it.
fn hideInvisible(ctx: *Ctx, t: *target.Place, event: json.Value) !void {
    const dependent = shape.at(event, "dependent_issue");
    const name = shape.text(dependent, "repository.full_name");
    if (name.len == 0 or std.ascii.eqlIgnoreCase(name, try t.repo.fullName(ctx.alloc))) return;
    const path = try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/issues/{d}", .{ name, shape.int(dependent, "number") });
    const r = try t.client.raw(.GET, path, .{});
    if (r.ok()) return;
    if (r.status != 404) return t.client.failStatus(.GET, path, r);
    try event.object.getPtr("dependent_issue").?.object.put(ctx.alloc, "repository", .null);
}

comptime {
    @setEvalBranchQuota(400_000);
    const recorded: surface.Surface = @import("gt.zon");
    for ([_]struct { []const u8, []const shape.Field }{
        .{ "issue comment", comment_fields },
        .{ "issue timeline", event_fields },
        .{ "pr attachment list", shapes.asset_fields },
        .{ "pr lock", shapes.pull_fields },
    }) |pair| for (recorded.find(pair[0]).?.json) |name| if (!shape.has(pair[1], name)) @compileError(pair[0] ++ " lacks " ++ name);
}
