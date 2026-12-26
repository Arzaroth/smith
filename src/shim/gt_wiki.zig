//! gt's wiki pages.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const Wiki = @import("../wiki.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const covers = @import("gt_scope.zig").covers;
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const content_flags = common.write_flags ++ [_][]const u8{ "body", "body-file", "editor", "message", "title" };

pub const answers = [_]Tool.Answer{
    .{ .path = "wiki list", .takes = &common.in_repo, .run = list },
    .{ .path = "wiki view", .takes = &common.view_flags, .run = view },
    .{ .path = "wiki create", .takes = &content_flags, .run = create },
    .{ .path = "wiki edit", .takes = &content_flags, .run = edit },
    .{ .path = "wiki delete", .takes = &(common.repo_flags ++ [_][]const u8{ "host", "user", "yes" }), .run = delete },
    .{ .path = "wiki revisions", .takes = &(output.flags ++ common.repo_flags ++ [_][]const u8{ "host", "user", "page" }), .run = revisions },
};

pub const refusals = [_]Tool.Refusal{};

/// The `gt_` ones are put on the API's object by `shown`.
const fields = shape.sorted(&.{
    .{ .name = "author", .from = "last_commit.author.name" },
    .{ .name = "body", .from = "gt_body" },
    .{ .name = "commit_count", .as = .int },
    .{ .name = "footer", .from = "gt_footer" },
    .{ .name = "sha", .from = "last_commit.sha" },
    .{ .name = "sidebar", .from = "gt_sidebar" },
    .{ .name = "title" },
    .{ .name = "updated_at", .from = "last_commit.author.date", .as = .time },
    .{ .name = "url", .from = "html_url" },
});

const revision_fields = shape.sorted(&.{
    .{ .name = "author", .from = "author.name" },
    .{ .name = "created_at", .from = "author.date", .as = .time },
    .{ .name = "message" },
    .{ .name = "sha" },
});

comptime {
    for ([_][]const u8{ "list", "view", "create", "edit" }) |c| covers("wiki " ++ c, fields);
    covers("wiki revisions", revision_fields);
}

fn shown(ctx: *Ctx, w: Wiki, page: json.Value) !json.Value {
    if (page != .object) return page;
    var o = try page.object.clone(ctx.alloc);
    for ([_][2][]const u8{ .{ "gt_body", "content_base64" }, .{ "gt_sidebar", "sidebar" }, .{ "gt_footer", "footer" } }) |pair|
        try o.put(ctx.alloc, pair[0], .{ .string = try w.decoded(page, pair[1]) });
    return .{ .object = o };
}

fn blank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\r\n").len == 0;
}

fn named(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    const name = inv.arg(0).?;
    return if (blank(name)) common.usage(ctx, "page name cannot be empty", .{}) else std.mem.trim(u8, name, " \t\r\n");
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const found = try w.list(@as(usize, p.limit) * p.page + 1);
    try p.hint(found.len);
    return p.list(p.window(found), fields, &.{ "title", "author", "updated_at" });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try named(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const page = try w.require(name, .title_or_url);
    if (try common.web(ctx, inv, shape.text(page, "html_url"))) return 0;
    return p.one(try shown(ctx, w, page), fields);
}

fn revisions(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try named(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const got = try w.revisions(try w.require(name, .title_or_url), p.page);
    const commits = shape.elements(got, "commits");
    if ((@as(i64, p.page) - 1) * 50 + @as(i64, @intCast(commits.len)) < shape.int(got, "count") and commits.len > 0) try ctx.err.print("more results available; use --page {d}\n", .{p.page + 1});
    return p.list(commits, revision_fields, &.{ "sha", "author", "created_at", "message" });
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.arg(0)) |a| {
        if (blank(a)) return common.usage(ctx, "page title cannot be empty", .{});
        if (inv.given("title")) return common.usage(ctx, "a title argument cannot be combined with --title", .{});
    }
    var title = inv.arg(0) orelse inv.get("title") orelse "";
    if (title.len == 0 and std.mem.eql(u8, inv.get("body-file") orelse "", "-")) return common.usage(ctx, "--body-file - requires a title", .{});
    if (inv.on("editor") and (inv.given("body") or inv.given("body-file"))) return common.usage(ctx, "--editor conflicts with --body and --body-file", .{});
    const given = try common.written(ctx, inv, "body", "body-file");
    if (title.len == 0) {
        if (!ctx.interactive()) return common.usage(ctx, "gt wiki create requires a title argument or --title", .{});
        title = try ctx.prompt("Page title:");
    }
    if (blank(title)) return common.usage(ctx, "wiki title cannot be empty", .{});
    var t = try target.repository(ctx, inv, null);
    const body = given orelse typed: {
        if (!inv.on("editor") and !ctx.interactive()) return common.usage(ctx, "gt wiki create requires --body, --body-file or --editor", .{});
        break :typed try ctx.editText("wiki.md", "");
    };
    if (blank(body)) return common.usage(ctx, "wiki content cannot be empty", .{});
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const page = try w.create(.{ .title = title, .body = body, .message = inv.get("message") orelse "" });
    try common.done(ctx, inv, "Created wiki page \"{s}\" in {s}/{s}", .{ shape.text(page, "title"), t.repo.owner, t.repo.name });
    if (p.out != null) return p.one(try shown(ctx, w, page), fields);
    try ctx.out.print("{s}\n", .{shape.text(page, "html_url")});
    return 0;
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try named(ctx, inv);
    if (inv.on("editor") and (inv.given("body") or inv.given("body-file"))) return common.usage(ctx, "--editor conflicts with --body and --body-file", .{});
    const given = try common.written(ctx, inv, "body", "body-file");
    if (!inv.given("title") and given == null and !inv.on("editor")) return common.usage(ctx, "nothing to edit; pass a flag such as --title or --body", .{});
    if (inv.get("title")) |title| if (blank(title)) return common.usage(ctx, "wiki title cannot be empty", .{});
    if (given) |body| if (blank(body)) return common.usage(ctx, "wiki content cannot be empty", .{});
    var t = try target.repository(ctx, inv, null);
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const page = try w.require(name, .title);
    const current = shape.text(page, "title");
    const title = std.mem.trim(u8, inv.get("title") orelse current, " \t\r\n");
    var body = given orelse try w.decoded(page, "content_base64");
    if (inv.on("editor")) {
        body = try ctx.editText("wiki.md", try w.decoded(page, "content_base64"));
        if (blank(body)) return common.usage(ctx, "wiki content cannot be empty", .{});
        try w.checkRevision(name, page);
    }
    const now = try w.edit(page, .{ .title = title, .body = body, .message = inv.get("message") orelse "" });
    if (std.mem.eql(u8, title, current)) {
        try common.done(ctx, inv, "Edited wiki page \"{s}\" in {s}/{s}", .{ title, t.repo.owner, t.repo.name });
    } else try common.done(ctx, inv, "Renamed wiki page \"{s}\" to \"{s}\" in {s}/{s}", .{ current, title, t.repo.owner, t.repo.name });
    return if (p.out != null) p.one(try shown(ctx, w, now), fields) else 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = try named(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const w: Wiki = .{ .client = &t.client, .repo = t.repo };
    const page = try w.require(name, .title);
    const label = try std.fmt.allocPrint(ctx.alloc, "wiki page \"{s}\" from {s}/{s}", .{ shape.text(page, "title"), t.repo.owner, t.repo.name });
    try common.confirm(ctx, inv, "Delete {s}?", .{label});
    try w.delete(page);
    try common.done(ctx, inv, "Deleted {s}", .{label});
    return 0;
}
