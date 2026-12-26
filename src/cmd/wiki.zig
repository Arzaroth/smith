//! `wiki`: the pages of a repository's wiki.
const shared = @import("shared.zig");
const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const Wiki = @import("../wiki.zig");

const message_flag: cli.Flag = .{ .long = "message", .short = 'm', .value = "text", .help = "Commit message" };

pub const command: cli.Command = .{
    .name = "wiki",
    .summary = "Read and write a repository's wiki.",
    .subs = &.{
        .{ .name = "list", .pages = true, .summary = "List the pages.", .flags = &.{ cli.limit_flag, cli.json_flag, cli.repo_flag }, .run = list },
        .{ .name = "view", .pages = true, .summary = "Print a page.", .usage = "<title>", .min_args = 1, .max_args = 1, .flags = &.{ cli.web_flag, cli.json_flag, cli.repo_flag }, .run = view },
        .{ .name = "create", .summary = "Create a page.", .usage = "<title>", .min_args = 1, .max_args = 1, .flags = &.{ common.body_flag, common.body_file_flag, message_flag, cli.repo_flag }, .run = create },
        .{ .name = "edit", .summary = "Change a page, in the editor unless a flag says how.", .usage = "<title>", .min_args = 1, .max_args = 1, .flags = &.{ .{ .long = "title", .short = 't', .value = "string", .help = "Rename it" }, common.body_flag, common.body_file_flag, message_flag, cli.repo_flag }, .run = edit },
        .{ .name = "delete", .summary = "Delete a page.", .usage = "<title>", .min_args = 1, .max_args = 1, .flags = &.{ cli.yes_flag, cli.repo_flag }, .run = delete },
        .{ .name = "history", .pages = true, .summary = "List the changes to a page, newest first.", .usage = "<title>", .min_args = 1, .max_args = 1, .flags = &.{ cli.limit_flag, cli.json_flag, cli.repo_flag }, .run = history },
        shared.forgejo("wiki clone", "", "Clone the wiki repository."),
    },
};

const Commit = struct {
    sha: []const u8 = "",
    message: []const u8 = "",
    author: struct { name: []const u8 = "", date: ?[]const u8 = null } = .{},
};

fn open(ctx: *Ctx, args: *const cli.Args, client: *api.Client) !Wiki {
    const r = try repo.resolve(ctx, args);
    client.* = try r.client(ctx);
    return .{ .client = client, .repo = r };
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const limit = try args.int("limit", 30);
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const pages = try w.list(limit);
    if (args.has("json")) {
        try api.printJson(ctx, pages);
        return 0;
    }
    if (pages.len == 0) {
        try ctx.err.print("No wiki pages in {s}\n", .{try w.repo.fullName(ctx.alloc)});
        return 0;
    }
    const Page = struct { title: []const u8, last_commit: ?Commit = null };
    var table: term.Table = .{};
    for (try api.decodeAll(Page, ctx, pages)) |p| {
        const c: Commit = p.last_commit orelse .{};
        try table.add(ctx.alloc, &.{ .{ .text = p.title, .color = .bold }, .{ .text = c.author.name }, .{ .text = try term.when(ctx, c.author.date), .color = .dim } });
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const page = try w.require(args.arg(0).?, .title_or_url);
    if (args.has("web")) {
        try ctx.openBrowser(Wiki.text(page, "html_url"));
        return 0;
    }
    if (args.has("json")) {
        try api.printJson(ctx, page);
        return 0;
    }
    const body = try term.clean(ctx.alloc, try w.decoded(page, "content_base64"), true);
    try ctx.out.writeAll(body);
    if (!std.mem.endsWith(u8, body, "\n")) try ctx.out.writeByte('\n');
    return 0;
}

fn written(ctx: *Ctx, args: *const cli.Args, initial: []const u8) ![]const u8 {
    const body = try common.bodyFromFlags(ctx, args) orelse edited: {
        if (!ctx.interactive()) return ctx.fail("--body or --body-file is required when not running interactively", .{});
        break :edited try ctx.editText("wiki.md", initial);
    };
    return if (std.mem.trim(u8, body, " \t\r\n").len > 0) body else ctx.fail("the page is empty", .{});
}

fn create(ctx: *Ctx, args: *const cli.Args) !u8 {
    const title = std.mem.trim(u8, args.arg(0).?, " \t\r\n");
    if (title.len == 0) return ctx.fail("the title is empty", .{});
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const page = try w.create(.{ .title = title, .body = try written(ctx, args, ""), .message = args.get("message") orelse "" });
    try ctx.err.print("✓ Created \"{s}\" in the wiki of {s}\n", .{ title, try w.repo.fullName(ctx.alloc) });
    try ctx.out.print("{s}\n", .{Wiki.text(page, "html_url")});
    return 0;
}

fn edit(ctx: *Ctx, args: *const cli.Args) !u8 {
    const renamed = if (args.get("title")) |t| std.mem.trim(u8, t, " \t\r\n") else null;
    if (renamed) |t| if (t.len == 0) return ctx.fail("the title is empty", .{});
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const page = try w.require(args.arg(0).?, .title);
    const current = try w.decoded(page, "content_base64");
    const only_title = renamed != null and !args.has("body") and !args.has("body-file");
    const title = renamed orelse Wiki.text(page, "title");
    const body = if (only_title) current else try written(ctx, args, current);
    if (!only_title and !args.has("body") and !args.has("body-file")) try w.checkRevision(args.arg(0).?, page);
    const now = try w.edit(page, .{ .title = title, .body = body, .message = args.get("message") orelse "" });
    try ctx.err.print("✓ Updated \"{s}\" in the wiki of {s}\n", .{ title, try w.repo.fullName(ctx.alloc) });
    try ctx.out.print("{s}\n", .{Wiki.text(now, "html_url")});
    return 0;
}

fn delete(ctx: *Ctx, args: *const cli.Args) !u8 {
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const page = try w.require(args.arg(0).?, .title);
    const title = Wiki.text(page, "title");
    const name = try w.repo.fullName(ctx.alloc);
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete \"{s}\" from the wiki of {s}?", .{ title, name }), args.has("yes"))) return 1;
    try w.delete(page);
    try ctx.err.print("✓ Deleted \"{s}\" from the wiki of {s}\n", .{ title, name });
    return 0;
}

fn history(ctx: *Ctx, args: *const cli.Args) !u8 {
    const limit = try args.int("limit", 30);
    var client: api.Client = undefined;
    const w = try open(ctx, args, &client);
    const page = try w.require(args.arg(0).?, .title_or_url);
    var all: std.ArrayList(std.json.Value) = .empty;
    var number: u32 = 1;
    while (all.items.len < limit) : (number += 1) {
        const got = try w.revisions(page, number);
        const commits = if (got == .object) got.object.get("commits") orelse .null else .null;
        if (commits != .array or commits.array.items.len == 0) break;
        try all.appendSlice(ctx.alloc, commits.array.items);
        const count = got.object.get("count") orelse .null;
        if (count != .integer or all.items.len >= count.integer) break;
    }
    const commits = all.items[0..@min(all.items.len, limit)];
    if (args.has("json")) {
        try api.printJson(ctx, commits);
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Commit, ctx, commits)) |c| try table.add(ctx.alloc, &.{
        .{ .text = c.sha[0..@min(c.sha.len, 10)], .color = .yellow },
        .{ .text = std.mem.sliceTo(c.message, '\n') },
        .{ .text = c.author.name },
        .{ .text = try term.when(ctx, c.author.date), .color = .dim },
    });
    try table.write(ctx);
    return 0;
}
