const shared = @import("shared.zig");
const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const types = @import("../types.zig");

pub const command: cli.Command = .{
    .name = "commit",
    .summary = "Read a repository's commits on the server.",
    .subs = &.{
        .{
            .name = "list",
            .pages = true,
            .summary = "List the commits of a branch, tag or commit.",
            .usage = "[<ref>]",
            .max_args = 1,
            .flags = &.{ .{ .long = "path", .value = "path", .help = "Only commits that changed this file or directory" }, cli.limit_flag, cli.json_flag, cli.repo_flag },
            .run = list,
        },
        .{ .name = "view", .summary = "View a commit.", .usage = "<ref>", .min_args = 1, .max_args = 1, .flags = &.{ cli.web_flag, cli.json_flag, cli.repo_flag }, .run = view },
        .{ .name = "status", .summary = "Show what CI reported for a commit; exits 1 if it failed, 8 if it is pending.", .usage = "<ref>", .min_args = 1, .max_args = 1, .flags = &.{ cli.json_flag, cli.repo_flag }, .run = status },
        shared.command("commit compare", "<base> <head>", "Compare revisions."),
        shared.command("commit diff", "<ref>", "Show changes in a commit."),
        shared.command("commit pr", "<ref>", "Find a commit's pull request."),
    },
};

const Commit = struct {
    sha: []const u8,
    html_url: []const u8 = "",
    author: ?types.User = null,
    commit: ?struct {
        message: []const u8 = "",
        author: ?struct { name: []const u8 = "", email: []const u8 = "", date: ?[]const u8 = null } = null,
    } = null,
    stats: ?struct { additions: i64 = 0, deletions: i64 = 0 } = null,
    files: ?[]const struct { filename: []const u8, status: []const u8 = "" } = null,

    fn message(c: Commit) []const u8 {
        return if (c.commit) |inner| inner.message else "";
    }

    fn subject(c: Commit) []const u8 {
        const m = c.message();
        return m[0 .. std.mem.indexOfScalar(u8, m, '\n') orelse m.len];
    }

    fn who(c: Commit) []const u8 {
        if (c.author) |a| if (a.login.len > 0) return a.login;
        const inner = c.commit orelse return "";
        return if (inner.author) |a| a.name else "";
    }

    fn date(c: Commit) ?[]const u8 {
        const inner = c.commit orelse return null;
        return if (inner.author) |a| a.date else null;
    }
};

fn commitAt(ctx: *Ctx, client: *api.Client, r: repo.Repo, ref: []const u8) !std.json.Value {
    return client.getValue(try r.path(ctx.alloc, "/git/commits/{s}", .{try api.escape(ctx.alloc, ref)}));
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const details = if (args.has("json")) "true" else "false";
    var path: std.ArrayList(u8) = .empty;
    try path.appendSlice(ctx.alloc, try r.path(ctx.alloc, "/commits?stat={s}&files={s}&verification={s}", .{ details, details, details }));
    if (args.arg(0)) |ref| try path.print(ctx.alloc, "&sha={s}", .{try api.escape(ctx.alloc, ref)});
    if (args.get("path")) |p| try path.print(ctx.alloc, "&path={s}", .{try api.escape(ctx.alloc, p)});
    const values = try client.listValues(path.items, try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Commit, ctx, values)) |c| try table.add(ctx.alloc, &.{
        .{ .text = c.sha[0..@min(c.sha.len, 10)], .color = .yellow },
        .{ .text = try term.fit(ctx, c.subject(), 72) },
        .{ .text = c.who(), .color = .cyan },
        .{ .text = try term.when(ctx, c.date()), .color = .dim },
    });
    if (table.rows.items.len == 0) {
        try ctx.err.print("No commits in {s}\n", .{try r.fullName(ctx.alloc)});
        return 0;
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const value = try commitAt(ctx, &client, r, args.arg(0).?);
    const c = try api.decode(Commit, ctx, value);
    if (args.has("web")) {
        try ctx.openBrowser(c.html_url);
        return 0;
    }
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const w = ctx.out;
    try term.paint(ctx, w, .bold, try term.clean(ctx.alloc, c.subject(), false));
    try w.print("\n{s} · {s} committed {s}\n", .{ c.sha, try term.clean(ctx.alloc, c.who(), false), try term.ago(ctx.alloc, ctx.now, c.date()) });
    const body = std.mem.trim(u8, c.message()[c.subject().len..], "\r\n");
    if (body.len > 0) try w.print("\n{s}\n", .{try term.clean(ctx.alloc, body, true)});
    if (c.stats) |s| try w.print("\n{d} additions, {d} deletions\n", .{ s.additions, s.deletions });
    var table: term.Table = .{};
    for (c.files orelse &.{}) |f| try table.add(ctx.alloc, &.{ .{ .text = f.status, .color = .dim }, .{ .text = f.filename } });
    try table.write(ctx);
    try w.writeByte('\n');
    try term.paint(ctx, w, .dim, try std.fmt.allocPrint(ctx.alloc, "View on Forgejo: {s}", .{c.html_url}));
    try w.writeByte('\n');
    return 0;
}

fn checkContexts(ctx: *Ctx, seen: *std.StringHashMapUnmanaged(void), statuses: []const types.CommitStatus, total: i64) !void {
    for (statuses) |s| {
        if (seen.count() >= total or (try seen.getOrPut(ctx.alloc, s.context)).found_existing)
            return ctx.fail("commit status contexts changed while reading pages", .{});
    }
}

fn combinedStatus(ctx: *Ctx, client: *api.Client, path: []const u8) !std.json.Value {
    var value = try client.getValue(path);
    const first = try api.decode(types.CombinedStatus, ctx, value);
    const initial: []const types.CommitStatus = first.statuses orelse &.{};
    if (!value.object.contains("total_count") or (first.total_count == 0 and initial.len == 0)) return value;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    try checkContexts(ctx, &seen, initial, first.total_count);
    if (initial.len == first.total_count) return value;
    var all = value.object.get("statuses") orelse return ctx.fail("missing commit statuses", .{});
    if (all != .array or all.array.items.len == 0) return ctx.fail("missing commit statuses", .{});
    var page: usize = 2;
    while (all.array.items.len < first.total_count) : (page += 1) {
        if (page > api.Client.max_filtered_pages) return ctx.fail("too many pages of commit statuses", .{});
        const next = try client.getValue(try std.fmt.allocPrint(ctx.alloc, "{s}?page={d}", .{ path, page }));
        const part = try api.decode(types.CombinedStatus, ctx, next);
        if (part.total_count != first.total_count or !std.mem.eql(u8, part.sha, first.sha) or part.statuses == null or part.statuses.?.len == 0)
            return ctx.fail("commit statuses changed while reading page {d}", .{page});
        try checkContexts(ctx, &seen, part.statuses.?, first.total_count);
        try all.array.appendSlice(next.object.get("statuses").?.array.items);
    }
    try value.object.put(ctx.alloc, "statuses", all);
    return value;
}

fn status(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const sha = (try api.decode(Commit, ctx, try commitAt(ctx, &client, r, args.arg(0).?))).sha;
    const value = try combinedStatus(ctx, &client, try r.path(ctx.alloc, "/commits/{s}/status", .{sha}));
    const combined = try api.decode(types.CombinedStatus, ctx, value);
    const statuses = combined.statuses orelse &.{};
    if (args.has("json")) {
        try api.printJson(ctx, value);
    } else if (statuses.len == 0) {
        try ctx.err.print("No statuses reported for {s}\n", .{args.arg(0).?});
        return 0;
    } else {
        var table: term.Table = .{};
        for (statuses) |s| try table.add(ctx.alloc, &.{
            .{ .text = s.context, .color = .bold },
            .{ .text = s.status, .color = if (std.mem.eql(u8, s.status, "success")) .green else if (std.mem.eql(u8, s.status, "pending")) .yellow else .red },
            .{ .text = s.description orelse "" },
            .{ .text = s.target_url orelse "", .color = .dim },
        });
        try table.write(ctx);
    }
    var pending = false;
    for (statuses) |s| {
        if (std.mem.eql(u8, s.status, "pending")) {
            pending = true;
        } else if (!std.mem.eql(u8, s.status, "success") and !std.mem.eql(u8, s.status, "skipped")) return 1;
    }
    return if (pending) 8 else 0;
}
