//! fj's wiki.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const Wiki = @import("../wiki.zig");
const common = @import("fj_common.zig");
const fj_git = @import("fj_git.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;

const in_repo = [_][]const u8{ "host", "remote", "repo" };

pub const answers = [_]Tool.Answer{
    .{ .path = "wiki browse", .takes = &in_repo, .run = browse },
    .{ .path = "wiki clone", .takes = &(in_repo ++ [_][]const u8{ "path", "ssh", "identity-file" }), .run = clone },
    .{ .path = "wiki contents", .takes = &in_repo, .run = contents },
    .{ .path = "wiki view", .takes = &in_repo, .run = view },
};

pub const refusals = [_]Tool.Refusal{};

fn contents(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const wiki: Wiki = .{ .client = &t.client, .repo = t.repo };
    for (try wiki.list(std.math.maxInt(u32))) |page|
        try ctx.out.print("- {s}\n", .{try render.line(ctx, page, "title")});
    return 0;
}

fn fetch(ctx: *Ctx, inv: *const Invocation) !json.Value {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const wiki: Wiki = .{ .client = &t.client, .repo = t.repo };
    return wiki.require(inv.arg(0).?, .title_or_url);
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try fetch(ctx, inv);
    const encoded = shape.text(page, "content_base64");
    const decoder = std.base64.standard.Decoder;
    const text = try ctx.alloc.alloc(u8, decoder.calcSizeForSlice(encoded) catch return ctx.fail("the page's content is not base64", .{}));
    decoder.decode(text, encoded) catch return ctx.fail("the page's content is not base64", .{});
    if (!std.unicode.utf8ValidateSlice(text)) return ctx.fail("page content is not utf-8", .{});
    try ctx.out.print("{s}\n\n", .{try render.line(ctx, page, "title")});
    try render.quote(ctx, text);
    try ctx.out.writeByte('\n');
    return 0;
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    try ctx.openBrowser(shape.text(try fetch(ctx, inv), "html_url"));
    return 0;
}

fn clone(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const over_ssh = try fj_git.ssh(ctx, inv, t.repo.host);
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const url = try fj_git.address(ctx, item, over_ssh);
    const bare = if (std.mem.endsWith(u8, url, ".git")) url[0 .. url.len - ".git".len] else url;
    const dir = inv.get("path") orelse try fj_git.directory(ctx, shape.text(item, "name"), "-wiki");
    try fj_git.clone(ctx, try std.fmt.allocPrint(ctx.alloc, "{s}.wiki.git", .{bare}), dir, inv.get("identity-file"));
    try ctx.out.print("Cloned {s}'s wiki into {s}\n", .{ try render.line(ctx, item, "full_name"), dir });
    return 0;
}
