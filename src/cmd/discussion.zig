//! What issues and pull requests share beyond the everyday commands:
//! comments by ID, attachments, dependencies, locking, pinning and the
//! timeline. Forgejo serves both through its issue endpoints.
const shared = @import("shared.zig");
const std = @import("std");
const Io = std.Io;
const json = std.json;
const Allocator = std.mem.Allocator;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const types = @import("../types.zig");
const common = @import("common.zig");
const pr = @import("pr.zig");
const reference = @import("../shim/gt_common.zig").reference;

/// Forgejo's API locks nothing without a reason, though its pages do.
pub const no_reason = "No reason given";

const Kind = enum {
    issue,
    pull,

    fn noun(k: Kind) []const u8 {
        return if (k == .pull) "pull request" else "issue";
    }

    fn a(k: Kind) []const u8 {
        return if (k == .pull) "a pull request" else "an issue";
    }
};

const many = std.math.maxInt(usize);
const of_comment: cli.Flag = .{ .long = "comment", .help = "The number is the ID of a comment" };

/// The commands, for `issue` or for `pr`.
pub fn For(comptime kind: Kind) type {
    const prefix = if (kind == .pull) "pr " else "issue ";
    const usage = if (kind == .pull) "[<number> | <url> | <branch>]" else "<number>";
    const min = if (kind == .pull) 0 else 1;
    const what = comptime kind.a();
    return struct {
        pub const list_comments: cli.Command = .{ .name = "list-comments", .pages = true, .summary = "List the comments on " ++ what ++ " with their IDs.", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{ cli.json_flag, cli.repo_flag }, .run = with(listComments) };
        pub const edit_comment: cli.Command = .{ .name = "edit-comment", .summary = "Change a comment on " ++ what ++ ".", .usage = "<comment-id>", .min_args = 1, .max_args = 1, .flags = &.{ common.body_flag, common.body_file_flag, cli.repo_flag }, .run = with(editComment) };
        pub const delete_comment: cli.Command = .{ .name = "delete-comment", .summary = "Delete a comment on " ++ what ++ ".", .usage = "<comment-id>", .min_args = 1, .max_args = 1, .flags = &.{ cli.yes_flag, cli.repo_flag }, .run = with(deleteComment) };
        pub const lock: cli.Command = .{ .name = "lock", .summary = "Let only collaborators comment on " ++ what ++ ".", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{ .{ .long = "reason", .short = 'r', .value = "string", .help = "Why; everyone sees it" }, cli.repo_flag }, .run = with(setLock) };
        pub const unlock: cli.Command = .{ .name = "unlock", .summary = "Let everyone comment on " ++ what ++ " again.", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{cli.repo_flag}, .run = with(clearLock) };
        pub const pin: cli.Command = .{ .name = "pin", .summary = "Pin " ++ what ++ " to the top of the list.", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{cli.repo_flag}, .run = with(setPin) };
        pub const unpin: cli.Command = .{ .name = "unpin", .summary = "Unpin " ++ what ++ ".", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{cli.repo_flag}, .run = with(clearPin) };
        pub const timeline: cli.Command = .{ .name = "timeline", .pages = true, .summary = "Show what happened on " ++ what ++ ", oldest first.", .usage = usage, .min_args = min, .max_args = 1, .flags = &.{ cli.limit_flag, cli.json_flag, cli.repo_flag }, .run = with(showTimeline) };
        pub const attachment: cli.Command = .{
            .name = "attachment",
            .summary = "Manage the files attached to " ++ what ++ " or its comments.",
            .subs = &.{
                .{ .name = "list", .summary = "List the attached files.", .usage = "<number>", .min_args = 1, .max_args = 1, .flags = &.{ of_comment, cli.json_flag, cli.repo_flag }, .run = with(listAttachments) },
                .{ .name = "upload", .summary = "Attach files.", .usage = "<number> <file>...", .min_args = 2, .max_args = many, .flags = &.{ of_comment, cli.repo_flag }, .run = with(uploadAttachments) },
                .{
                    .name = "download",
                    .summary = "Download the attached files.",
                    .usage = "<number>",
                    .min_args = 1,
                    .max_args = 1,
                    .flags = &.{
                        .{ .long = "pattern", .short = 'p', .value = "glob", .help = "Only files matching the pattern (repeatable)" },
                        .{ .long = "dir", .short = 'D', .value = "path", .help = "Where to put them (default the current directory)" },
                        .{ .long = "clobber", .help = "Replace files of the same name" },
                        of_comment,
                        cli.repo_flag,
                    },
                    .run = with(downloadAttachments),
                },
                .{ .name = "delete", .summary = "Delete an attached file.", .usage = "<number> <name | id>", .min_args = 2, .max_args = 2, .flags = &.{ of_comment, cli.yes_flag, cli.repo_flag }, .run = with(deleteAttachment) },
                shared.command(prefix ++ "attachment view", "<number> <id>", "Inspect an attachment."),
                shared.command(prefix ++ "attachment edit", "<number> <id>", "Change an attachment's name."),
                shared.renamed("view-comment", shared.command(prefix ++ "comment attachment view", "<comment> <id>", "Inspect a comment attachment.")),
                shared.renamed("edit-comment", shared.command(prefix ++ "comment attachment edit", "<comment> <id>", "Rename a comment attachment.")),
            },
        };
        pub const dependency: cli.Command = .{
            .name = "dependency",
            .summary = "Manage what blocks " ++ what ++ " and what it blocks.",
            .subs = &.{
                .{ .name = "list", .summary = "List what blocks " ++ what ++ " and what it blocks.", .usage = "<number>", .min_args = 1, .max_args = 1, .flags = &.{ cli.json_flag, cli.repo_flag }, .run = with(listDependencies) },
                .{ .name = "add", .summary = "Say what blocks " ++ what ++ " or what it blocks.", .usage = "<number>", .min_args = 1, .max_args = 1, .flags = &.{ blocked_by, blocks, cli.repo_flag }, .run = with(addDependencies) },
                .{ .name = "remove", .summary = "Remove what blocks " ++ what ++ " or what it blocks.", .usage = "<number>", .min_args = 1, .max_args = 1, .flags = &.{ blocked_by, blocks, cli.repo_flag }, .run = with(removeDependencies) },
            },
        };

        fn with(comptime f: fn (*Ctx, *const cli.Args, Kind) anyerror!u8) cli.RunFn {
            return struct {
                fn run(ctx: *Ctx, args: *const cli.Args) anyerror!u8 {
                    return f(ctx, args, kind);
                }
            }.run;
        }
    };
}

const blocked_by: cli.Flag = .{ .long = "blocked-by", .value = "number", .help = "What blocks it: 12 or OWNER/REPO#12 (repeatable)" };
const blocks: cli.Flag = .{ .long = "blocks", .value = "number", .help = "What it blocks: 12 or OWNER/REPO#12 (repeatable)" };

const Item = struct {
    r: repo.Repo,
    client: api.Client,
    n: i64,
    title: []const u8,
    value: json.Value,

    fn on(i: *const Item, key: []const u8) bool {
        return switch (i.value.object.get(key) orelse .null) {
            .bool => |b| b,
            .integer => |n| n > 0,
            else => false,
        };
    }
};

fn find(ctx: *Ctx, args: *const cli.Args, kind: Kind) !Item {
    const r = try repo.resolve(ctx, args);
    if (args.arg(0)) |raw| if (std.mem.indexOf(u8, raw, "://") != null) {
        const ref = reference(raw) orelse return ctx.fail("invalid {s} URL", .{kind.noun()});
        const expected = try r.webUrl(ctx.alloc, "/{s}/{d}", .{ if (kind == .pull) "pulls" else "issues", ref.number });
        if (!std.ascii.eqlIgnoreCase(std.mem.trimEnd(u8, raw, "/"), expected) or common.parseNumber(raw) == null)
            return ctx.fail("expected a {s} URL in {s}/{s}", .{ kind.noun(), r.owner, r.name });
    };
    var client = try r.client(ctx);
    if (kind == .pull) {
        const found = try pr.find(ctx, &client, r, args.arg(0));
        return .{ .r = r, .client = client, .n = found.pr.number, .title = try term.clean(ctx.alloc, found.pr.title, false), .value = found.value };
    }
    const n = try common.number(ctx, args.arg(0).?);
    const v = try client.getValue(try r.path(ctx.alloc, "/issues/{d}", .{n}));
    return .{ .r = r, .client = client, .n = n, .title = try term.clean(ctx.alloc, (try api.decode(types.Issue, ctx, v)).title, false), .value = v };
}

fn values(client: *api.Client, path: []const u8) ![]const json.Value {
    const v = try client.getValue(path);
    return if (v == .array) v.array.items else &.{};
}

fn listComments(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    const all = try i.client.listValues(try i.r.path(ctx.alloc, "/issues/{d}/comments", .{i.n}), std.math.maxInt(u32), null);
    if (args.has("json")) {
        try api.printJson(ctx, all);
        return 0;
    }
    if (all.len == 0) {
        try ctx.err.print("No comments on {s} #{d}\n", .{ kind.noun(), i.n });
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(types.Comment, ctx, all)) |c| try table.add(ctx.alloc, &.{
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}", .{c.id}), .color = .bold },
        .{ .text = if (c.user) |u| u.login else "ghost" },
        .{ .text = try term.fit(ctx, std.mem.trim(u8, c.body, " \r\n\t"), 70) },
        .{ .text = try term.when(ctx, c.created_at), .color = .dim },
    });
    try table.write(ctx);
    return 0;
}

const Comment = struct { r: repo.Repo, client: api.Client, path: []const u8, id: i64, body: []const u8 };

fn findComment(ctx: *Ctx, args: *const cli.Args, kind: Kind) !Comment {
    const r = try repo.resolve(ctx, args);
    if (std.mem.indexOf(u8, args.arg(0).?, "://") != null) return ctx.fail("expected a comment ID", .{});
    const id = try common.number(ctx, args.arg(0).?);
    var client = try r.client(ctx);
    const path = try r.path(ctx.alloc, "/issues/comments/{d}", .{id});
    const found = try client.call(.GET, path, .{});
    if (found.status == 204) return ctx.fail("comment {d} belongs to a review; smith cannot change it", .{id});
    const c = try api.decode(struct { body: []const u8, pull_request_url: []const u8 = "" }, ctx, try client.parseValue(found.body));
    if ((kind == .pull) != (c.pull_request_url.len > 0)) return ctx.fail("comment {d} is not on {s}", .{ id, kind.a() });
    return .{ .r = r, .client = client, .path = path, .id = id, .body = c.body };
}

fn editComment(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var c = try findComment(ctx, args, kind);
    if (!ctx.interactive() and !args.has("body") and !args.has("body-file")) return ctx.fail("--body or --body-file is required when not running interactively", .{});
    const body = try common.bodyOrEditor(ctx, args, "COMMENT.md", c.body);
    if (std.mem.trim(u8, body, " \r\n\t").len == 0) return ctx.fail("the comment is empty", .{});
    try c.client.sendNoContent(.PATCH, c.path, .{ .body = body });
    try ctx.err.print("✓ Edited comment {d}\n", .{c.id});
    return 0;
}

fn deleteComment(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var c = try findComment(ctx, args, kind);
    const start = try term.truncate(ctx.alloc, try term.clean(ctx.alloc, std.mem.trim(u8, c.body, " \r\n\t"), false), 60);
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete comment {d} (\"{s}\")?", .{ c.id, start }), args.has("yes"))) return 1;
    _ = try c.client.call(.DELETE, c.path, .{});
    try ctx.err.print("✓ Deleted comment {d}\n", .{c.id});
    return 0;
}

fn setLock(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    if (i.on("is_locked")) return already(ctx, kind, &i, "already locked");
    try i.client.sendNoContent(.PUT, try i.r.path(ctx.alloc, "/issues/{d}/lock", .{i.n}), .{ .reason = args.get("reason") orelse no_reason });
    return changed(ctx, kind, &i, "Locked");
}

fn clearLock(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    if (!i.on("is_locked")) return already(ctx, kind, &i, "not locked");
    _ = try i.client.call(.DELETE, try i.r.path(ctx.alloc, "/issues/{d}/lock", .{i.n}), .{});
    return changed(ctx, kind, &i, "Unlocked");
}

fn setPin(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    if (i.on("pin_order")) return already(ctx, kind, &i, "already pinned");
    _ = try i.client.call(.POST, try i.r.path(ctx.alloc, "/issues/{d}/pin", .{i.n}), .{});
    return changed(ctx, kind, &i, "Pinned");
}

fn clearPin(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    if (!i.on("pin_order")) return already(ctx, kind, &i, "not pinned");
    _ = try i.client.call(.DELETE, try i.r.path(ctx.alloc, "/issues/{d}/pin", .{i.n}), .{});
    return changed(ctx, kind, &i, "Unpinned");
}

fn already(ctx: *Ctx, kind: Kind, i: *const Item, state: []const u8) !u8 {
    try ctx.err.print("! The {s} #{d} ({s}) is {s}\n", .{ kind.noun(), i.n, i.title, state });
    return 0;
}

fn changed(ctx: *Ctx, kind: Kind, i: *const Item, verb: []const u8) !u8 {
    try ctx.err.print("✓ {s} {s} #{d} ({s})\n", .{ verb, kind.noun(), i.n, i.title });
    return 0;
}

/// Something that happened to an issue or pull request.
pub const Event = struct {
    type: []const u8 = "",
    user: ?types.User = null,
    created_at: ?[]const u8 = null,
    body: []const u8 = "",
    label: ?struct { name: []const u8 } = null,
    milestone: ?struct { title: []const u8 } = null,
    old_milestone: ?struct { title: []const u8 } = null,
    old_title: []const u8 = "",
    new_title: []const u8 = "",
    assignee: ?types.User = null,
    assignee_team: ?struct { name: []const u8 } = null,
    removed_assignee: bool = false,
    dependent_issue: ?struct { number: i64, repository: ?struct { full_name: []const u8 } = null } = null,

    const Type = enum { comment, label, change_title, milestone, assignees, review_request, add_dependency, remove_dependency, added_deadline, modified_deadline, removed_deadline, add_time_manual, stop_tracking, delete_time_manual };

    /// What happened, for people.
    pub fn describe(e: Event, alloc: Allocator) ![]const u8 {
        const print = std.fmt.allocPrint;
        const words = try alloc.dupe(u8, e.type);
        std.mem.replaceScalar(u8, words, '_', ' ');
        return switch (std.meta.stringToEnum(Type, e.type) orelse return words) {
            .comment => print(alloc, "commented: {s}", .{std.mem.trim(u8, e.body, " \r\n\t")}),
            .label => print(alloc, "{s} label \"{s}\"", .{ if (std.mem.eql(u8, e.body, "1")) "added" else "removed", if (e.label) |l| l.name else "" }),
            .change_title => print(alloc, "renamed \"{s}\" to \"{s}\"", .{ e.old_title, e.new_title }),
            .milestone => if (e.milestone) |m| print(alloc, "set milestone \"{s}\"", .{m.title}) else print(alloc, "removed milestone \"{s}\"", .{if (e.old_milestone) |m| m.title else ""}),
            .assignees => print(alloc, "{s} {s}", .{ if (e.removed_assignee) "unassigned" else "assigned", e.who() }),
            .review_request => print(alloc, "{s} {s}", .{ if (e.removed_assignee) "removed the review request for" else "requested a review from", e.who() }),
            .add_dependency, .remove_dependency => |t| dependency: {
                const verb = if (t == .add_dependency) "added" else "removed";
                const d = e.dependent_issue orelse break :dependency print(alloc, "{s} a dependency", .{verb});
                const r = d.repository orelse break :dependency print(alloc, "{s} a dependency", .{verb});
                break :dependency print(alloc, "{s} dependency {s}#{d}", .{ verb, r.full_name, d.number });
            },
            else => print(alloc, "{s} {s}", .{ words, e.body }),
        };
    }

    fn who(e: Event) []const u8 {
        return if (e.assignee) |u| u.login else if (e.assignee_team) |t| t.name else "";
    }
};

fn showTimeline(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    const events = try i.client.listValues(try i.r.path(ctx.alloc, "/issues/{d}/timeline", .{i.n}), try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, events);
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Event, ctx, events)) |e| try table.add(ctx.alloc, &.{
        .{ .text = try term.when(ctx, e.created_at), .color = .dim },
        .{ .text = if (e.user) |u| u.login else "ghost", .color = .bold },
        .{ .text = try term.fit(ctx, try e.describe(ctx.alloc), 100) },
    });
    try table.write(ctx);
    return 0;
}

const Shelf = struct { client: api.Client, path: []const u8, name: []const u8 };

fn shelf(ctx: *Ctx, args: *const cli.Args, kind: Kind) !Shelf {
    if (args.has("comment")) {
        const c = try findComment(ctx, args, kind);
        return .{ .client = c.client, .path = try std.fmt.allocPrint(ctx.alloc, "{s}/assets", .{c.path}), .name = try std.fmt.allocPrint(ctx.alloc, "comment {d}", .{c.id}) };
    }
    const i = try find(ctx, args, kind);
    return .{ .client = i.client, .path = try i.r.path(ctx.alloc, "/issues/{d}/assets", .{i.n}), .name = try std.fmt.allocPrint(ctx.alloc, "{s} #{d}", .{ kind.noun(), i.n }) };
}

fn listAttachments(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var s = try shelf(ctx, args, kind);
    const all = try values(&s.client, s.path);
    if (args.has("json")) {
        try api.printJson(ctx, all);
        return 0;
    }
    if (all.len == 0) {
        try ctx.err.print("Nothing is attached to {s}\n", .{s.name});
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(types.Attachment, ctx, all)) |a| try table.add(ctx.alloc, &.{
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}", .{a.id}) },
        .{ .text = a.name, .color = .bold },
        .{ .text = try term.size(ctx.alloc, a.size), .color = .dim },
        .{ .text = a.browser_download_url, .pipe = true },
    });
    try table.write(ctx);
    return 0;
}

fn uploadAttachments(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    for (args.positionals[1..]) |path| Io.Dir.cwd().access(ctx.io, path, .{}) catch return ctx.fail("cannot read {s}", .{path});
    var s = try shelf(ctx, args, kind);
    for (args.positionals[1..]) |path| {
        var file = Io.Dir.cwd().openFile(ctx.io, path, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        defer file.close(ctx.io);
        const size = (file.stat(ctx.io) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e })).size;
        const name = std.fs.path.basename(path);
        const r = try s.client.uploadFile(try std.fmt.allocPrint(ctx.alloc, "{s}?name={s}", .{ s.path, try api.escape(ctx.alloc, name) }), name, file, size);
        const a = try api.decode(types.Attachment, ctx, try s.client.parseValue(r.body));
        try ctx.out.print("{s}\n", .{a.browser_download_url});
    }
    return 0;
}

fn downloadAttachments(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var s = try shelf(ctx, args, kind);
    const patterns = try args.all(ctx.alloc, "pattern");
    const dir = args.get("dir") orelse ".";
    var count: usize = 0;
    for (try api.decodeAll(types.Attachment, ctx, try values(&s.client, s.path))) |a| {
        if (patterns.len > 0) {
            for (patterns) |p| {
                if (term.glob(p, a.name)) break;
            } else continue;
        }
        Io.Dir.cwd().createDirPath(ctx.io, dir) catch |e| return ctx.fail("cannot create {s}: {t}", .{ dir, e });
        const to = try std.fs.path.join(ctx.alloc, &.{ dir, try common.fileName(ctx, a.name) });
        const size = try s.client.download(a.browser_download_url, to, args.has("clobber"));
        try ctx.err.print("✓ Downloaded {s} ({s})\n", .{ to, try term.size(ctx.alloc, @intCast(size)) });
        count += 1;
    }
    if (count == 0) return ctx.fail("no files to download from {s}", .{s.name});
    return 0;
}

fn deleteAttachment(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var s = try shelf(ctx, args, kind);
    const wanted = args.arg(1).?;
    const id = std.fmt.parseInt(i64, wanted, 10) catch 0;
    var found: ?types.Attachment = null;
    for (try api.decodeAll(types.Attachment, ctx, try values(&s.client, s.path))) |a| {
        if (a.id == id) {
            found = a;
            break;
        }
        if (!std.mem.eql(u8, a.name, wanted)) continue;
        if (found != null) return ctx.fail("several files named {s} are attached to {s}; name one by ID", .{ wanted, s.name });
        found = a;
    }
    const a = found orelse return ctx.fail("no file {s} is attached to {s}", .{ wanted, s.name });
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete {s} from {s}?", .{ try term.clean(ctx.alloc, a.name, false), s.name }), args.has("yes"))) return 1;
    _ = try s.client.call(.DELETE, try std.fmt.allocPrint(ctx.alloc, "{s}/{d}", .{ s.path, a.id }), .{});
    try ctx.err.print("✓ Deleted {s} from {s}\n", .{ a.name, s.name });
    return 0;
}

const directions = [_]struct { flag: []const u8, endpoint: []const u8, title: []const u8 }{
    .{ .flag = "blocked-by", .endpoint = "dependencies", .title = "Blocked by" },
    .{ .flag = "blocks", .endpoint = "blocks", .title = "Blocks" },
};

fn listDependencies(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    var i = try find(ctx, args, kind);
    var both: json.ObjectMap = .empty;
    for (directions) |d| {
        const all = try i.client.listValues(try i.r.path(ctx.alloc, "/issues/{d}/{s}", .{ i.n, d.endpoint }), 1000, null);
        if (args.has("json")) {
            try both.put(ctx.alloc, if (std.mem.eql(u8, d.flag, "blocks")) "blocks" else "blocked_by", .{ .array = .fromOwnedSlice(ctx.alloc, all) });
            continue;
        }
        const Other = struct { number: i64, title: []const u8, state: []const u8, repository: ?struct { full_name: []const u8 } = null };
        for (try api.decodeAll(Other, ctx, all)) |o| {
            const elsewhere = if (o.repository) |r| !std.ascii.eqlIgnoreCase(r.full_name, try i.r.fullName(ctx.alloc)) else false;
            try ctx.out.print("{s}\t{s}#{d}\t{s}\t{s}\n", .{ d.title, if (elsewhere) o.repository.?.full_name else "", o.number, o.state, try term.clean(ctx.alloc, o.title, false) });
        }
    }
    if (args.has("json")) try api.printJson(ctx, json.Value{ .object = both });
    return 0;
}

fn addDependencies(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    return changeDependencies(ctx, args, kind, .POST);
}

fn removeDependencies(ctx: *Ctx, args: *const cli.Args, kind: Kind) !u8 {
    return changeDependencies(ctx, args, kind, .DELETE);
}

fn changeDependencies(ctx: *Ctx, args: *const cli.Args, kind: Kind, method: api.Client.Method) !u8 {
    if (!args.has("blocked-by") and !args.has("blocks")) return ctx.fail("name the other issue or pull request with --blocked-by or --blocks", .{});
    for (directions) |d| for (try args.all(ctx.alloc, d.flag)) |other| if (reference(other) == null) return ctx.fail("--{s} takes 12, OWNER/REPO#12 or a URL, not \"{s}\"", .{ d.flag, other });
    var i = try find(ctx, args, kind);
    const Change = struct { direction: @TypeOf(directions[0]), spec: repo.Spec, number: u64 };
    var changes: std.ArrayList(Change) = .empty;
    for (directions) |d| for (try args.all(ctx.alloc, d.flag)) |other| {
        const ref = reference(other).?;
        const spec: repo.Spec = if (ref.repo) |s| repo.parseSpec(s) orelse return ctx.fail("--{s} takes 12, OWNER/REPO#12 or a URL, not \"{s}\"", .{ d.flag, other }) else .{ .host = null, .owner = i.r.owner, .name = i.r.name };
        if (spec.host) |h| if (!std.ascii.eqlIgnoreCase(h, i.r.host.name)) return ctx.fail("{s} is on another server", .{other});
        const segment = @import("../shim/gt_target.zig").segment;
        if (!segment(spec.owner) or !segment(spec.name)) return ctx.fail("invalid repository in --{s}", .{d.flag});
        if (ref.repo) |s| if (std.mem.indexOf(u8, s, "://") != null) {
            const expected = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}/{s}", .{ try i.r.host.webBase(ctx.alloc), spec.owner, spec.name });
            if (!std.ascii.eqlIgnoreCase(s, expected)) return ctx.fail("invalid repository URL in --{s}", .{d.flag});
        };
        try changes.append(ctx.alloc, .{ .direction = d, .spec = spec, .number = ref.number });
    };
    for (changes.items) |change| {
        const d = change.direction;
        const spec = change.spec;
        const body = try json.Stringify.valueAlloc(ctx.alloc, .{ .index = change.number, .owner = spec.owner, .repo = spec.name }, .{});
        _ = try i.client.call(method, try i.r.path(ctx.alloc, "/issues/{d}/{s}", .{ i.n, d.endpoint }), .{ .body = body });
        try ctx.err.print("✓ {s} #{d} {s} {s}/{s}#{d}\n", .{ if (method == .POST) "Now" else "No longer", i.n, if (std.mem.eql(u8, d.flag, "blocks")) "blocks" else "is blocked by", spec.owner, spec.name, change.number });
    }
    return 0;
}
