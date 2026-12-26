//! fj's releases and tags.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("fj_common.zig");
const input = @import("fj_input.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;

const in_repo = [_][]const u8{ "host", "remote", "repo" };

pub const answers = [_]Tool.Answer{
    .{ .path = "release asset create", .takes = &in_repo, .run = createAsset },
    .{ .path = "release asset delete", .takes = &in_repo, .run = deleteAsset },
    .{ .path = "release asset download", .takes = &(in_repo ++ [_][]const u8{"output"}), .run = downloadAsset },
    .{ .path = "release browse", .takes = &in_repo, .run = browse },
    .{ .path = "release create", .takes = &(in_repo ++ [_][]const u8{ "create-tag", "tag", "attach", "body", "branch", "draft", "prerelease" }), .run = create },
    .{ .path = "release delete", .takes = &(in_repo ++ [_][]const u8{"by-tag"}), .run = delete },
    .{ .path = "release edit", .takes = &(in_repo ++ [_][]const u8{ "rename", "tag", "body", "draft", "prerelease" }), .run = edit },
    .{ .path = "release list", .takes = &(in_repo ++ [_][]const u8{ "include-prerelease", "include-draft" }), .run = list },
    .{ .path = "release view", .takes = &(in_repo ++ [_][]const u8{"by-tag"}), .run = view },
    .{ .path = "tag create", .takes = &(in_repo ++ [_][]const u8{ "body", "branch" }), .run = createTag },
    .{ .path = "tag delete", .takes = &in_repo, .run = deleteTag },
    .{ .path = "tag list", .takes = &(in_repo ++ [_][]const u8{"page"}), .run = listTags },
    .{ .path = "tag view", .takes = &in_repo, .run = viewTag },
};

pub const refusals = [_]Tool.Refusal{};

fn chosen(ctx: *Ctx, inv: *const Invocation) !common.Target {
    return common.repository(ctx, inv, inv.get("repo"));
}

/// fj names a release by its title, whichever tag it is on.
fn find(ctx: *Ctx, t: *common.Target, name: []const u8) !json.Value {
    const Named = struct {
        name: []const u8,

        pub fn keep(n: @This(), release: json.Value) !bool {
            return std.mem.eql(u8, shape.text(release, "name"), n.name);
        }
    };
    const matches = try t.client.listMatching(try t.repo.path(ctx.alloc, "/releases", .{}), 2, null, Named{ .name = name });
    if (matches.len > 1) return ctx.fail("several releases share that name; select by tag where available", .{});
    return if (matches.len > 0) matches[0] else ctx.fail("could not find release {s}", .{name});
}

fn tagged(ctx: *Ctx, t: *common.Target, tag: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/releases/tags/{s}", .{try api.escape(ctx.alloc, tag)});
}

const Attachment = struct { file: std.Io.File, name: []const u8, size: u64 };

fn attachment(ctx: *Ctx, file: []const u8, name: ?[]const u8) !Attachment {
    const chosen_name = name orelse std.fs.path.basename(file);
    if (chosen_name.len == 0) return ctx.fail("{s} does not have a file name", .{file});
    const path = try input.path(ctx, file);
    const info = std.Io.Dir.cwd().statFile(ctx.io, path, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ file, e });
    if (info.kind != .file) return ctx.fail("{s} is not a regular file", .{file});
    const handle = std.Io.Dir.cwd().openFile(ctx.io, path, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ file, e });
    errdefer handle.close(ctx.io);
    const actual = handle.stat(ctx.io) catch |e| return ctx.fail("cannot read {s}: {t}", .{ file, e });
    if (actual.kind != .file) return ctx.fail("{s} is not a regular file", .{file});
    return .{ .file = handle, .name = chosen_name, .size = actual.size };
}

fn upload(ctx: *Ctx, t: *common.Target, release: json.Value, a: Attachment) !void {
    const path = try t.repo.path(ctx.alloc, "/releases/{d}/assets?name={s}", .{ shape.int(release, "id"), try api.escape(ctx.alloc, a.name) });
    _ = try t.client.uploadFile(path, a.name, a.file, a.size);
}

const Tag = struct { message: ?[]const u8, tag_name: []const u8, target: ?[]const u8 };

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    if (inv.given("tag") and inv.given("create-tag")) return ctx.fail("`--tag` and `--create-tag` are mutually exclusive; please pick just one", .{});
    const tag = inv.get("tag") orelse (if (inv.bare("create-tag")) name else inv.get("create-tag")) orelse
        return ctx.fail("must select tag with `--tag` or `--create-tag`", .{});
    var attachments: std.ArrayList(Attachment) = .empty;
    defer for (attachments.items) |a| a.file.close(ctx.io);
    for (try input.every(ctx, inv, "attach")) |given| {
        const colon = std.mem.indexOfScalar(u8, given, ':');
        const a = try attachment(ctx, given[0 .. colon orelse given.len], if (colon) |c| given[c + 1 ..] else null);
        errdefer a.file.close(ctx.io);
        for (attachments.items) |other| if (std.mem.eql(u8, a.name, other.name)) return ctx.fail("duplicate attachment name", .{});
        try attachments.append(ctx.alloc, a);
    }
    var t = try chosen(ctx, inv);
    const body = try render.typed(ctx, inv, "body", "");
    if (inv.given("create-tag")) {
        _ = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/tags", .{}), Tag{ .message = null, .tag_name = tag, .target = inv.get("branch") });
    } else if (inv.given("branch")) try ctx.err.writeAll("! --branch only says where --create-tag puts the tag; it does nothing with --tag\n");
    const Release = struct { body: ?[]const u8, draft: bool, name: []const u8, prerelease: bool, tag_name: []const u8 };
    const release = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/releases", .{}), Release{
        .body = body,
        .draft = inv.on("draft"),
        .name = name,
        .prerelease = inv.on("prerelease"),
        .tag_name = tag,
    });
    for (attachments.items) |a| try upload(ctx, &t, release, a);
    try ctx.out.print("Created release {s}\n", .{name});
    return 0;
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const draft = try input.boolean(ctx, inv, "draft");
    const prerelease = try input.boolean(ctx, inv, "prerelease");
    var t = try chosen(ctx, inv);
    const release = try find(ctx, &t, inv.arg(0).?);
    const Release = struct { body: ?[]const u8, draft: ?bool, name: ?[]const u8, prerelease: ?bool, tag_name: ?[]const u8 };
    _ = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/releases/{d}", .{shape.int(release, "id")}), Release{
        .body = try render.typed(ctx, inv, "body", shape.text(release, "body")),
        .draft = draft,
        .name = inv.get("rename"),
        .prerelease = prerelease,
        .tag_name = inv.get("tag"),
    });
    return 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    var t = try chosen(ctx, inv);
    const path = if (inv.on("by-tag")) try tagged(ctx, &t, name) else try t.repo.path(ctx.alloc, "/releases/{d}", .{shape.int(try find(ctx, &t, name), "id")});
    _ = try t.client.call(.DELETE, path, .{});
    return 0;
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    const releases = try t.client.getValue(try t.repo.path(ctx.alloc, "/releases?draft={}&pre-release={}", .{ inv.on("include-draft"), inv.on("include-prerelease") }));
    for (if (releases == .array) releases.array.items else &.{}) |r| {
        const draft = shape.on(r, "draft");
        const prerelease = shape.on(r, "prerelease");
        const state = if (draft and prerelease) "(draft, prerelease)" else if (draft) "(draft)" else if (prerelease) "(prerelease)" else "";
        try ctx.out.print("{s} {s}\n", .{ try render.line(ctx, r, "name"), state });
    }
    return 0;
}

/// `December 6, 2026`, the day on the server's clock.
fn longDate(ctx: *Ctx, timestamp: []const u8) ![]const u8 {
    const months = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
    if (timestamp.len >= 10) if (std.fmt.parseInt(u8, timestamp[5..7], 10) catch null) |month| if (std.fmt.parseInt(u8, timestamp[8..10], 10) catch null) |day| {
        if (month >= 1 and month <= 12) return std.fmt.allocPrint(ctx.alloc, "{s} {d}, {s}", .{ months[month - 1], day, timestamp[0..4] });
    };
    return ctx.fail("release does not have created_at", .{});
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    var t = try chosen(ctx, inv);
    const release = if (inv.on("by-tag")) try t.client.getValue(try tagged(ctx, &t, name)) else try find(ctx, &t, name);
    const w = ctx.out;
    try w.print("{s}\nBy {s} on {s}\n", .{ try render.line(ctx, release, "name"), try render.line(ctx, release, "author.login"), try longDate(ctx, shape.text(release, "created_at")) });
    const body = shape.text(release, "body");
    if (body.len > 0) {
        try w.writeByte('\n');
        try render.quote(ctx, body);
        try w.writeAll("\n\n");
    }
    const assets = shape.elements(release, "assets");
    if (assets.len > 0) {
        try w.print("{d} assets\n", .{assets.len + 2});
        for (assets) |a| try w.print("- {s}\n", .{try render.line(ctx, a, "name")});
        try w.writeAll("- source.zip\n- source.tar.gz\n");
    }
    return 0;
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    if (inv.arg(0)) |name| {
        try ctx.openBrowser(shape.text(try find(ctx, &t, name), "html_url"));
    } else {
        const repository = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
        try ctx.openBrowser(try std.fmt.allocPrint(ctx.alloc, "{s}/releases", .{shape.text(repository, "html_url")}));
    }
    return 0;
}

fn createAsset(ctx: *Ctx, inv: *const Invocation) !u8 {
    const a = try attachment(ctx, inv.arg(1).?, inv.arg(2));
    defer a.file.close(ctx.io);
    var t = try chosen(ctx, inv);
    try upload(ctx, &t, try find(ctx, &t, inv.arg(0).?), a);
    try ctx.out.print("Added attachment `{s}` to {s}\n", .{ a.name, inv.arg(0).? });
    return 0;
}

fn assetNamed(ctx: *Ctx, release: json.Value, name: []const u8) !json.Value {
    var item: ?json.Value = null;
    for (shape.elements(release, "assets")) |a| if (std.mem.eql(u8, shape.text(a, "name"), name)) {
        if (item != null) return ctx.fail("several assets share that name", .{});
        item = a;
    };
    return item orelse ctx.fail("asset not found", .{});
}

fn deleteAsset(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    const release = try find(ctx, &t, inv.arg(0).?);
    const asset = try assetNamed(ctx, release, inv.arg(1).?);
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/releases/{d}/assets/{d}", .{ shape.int(release, "id"), shape.int(asset, "id") }), .{});
    for (0..2) |_| try ctx.out.print("Removed attachment `{s}` from {s}\n", .{ inv.arg(1).?, inv.arg(0).? });
    return 0;
}

fn downloadAsset(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(1).?;
    const output = inv.get("output");
    const file = try input.path(ctx, output orelse name);
    var t = try chosen(ctx, inv);
    const release = try find(ctx, &t, inv.arg(0).?);
    const archive: ?[]const u8 = if (std.mem.eql(u8, name, "source.zip")) "zip" else if (std.mem.eql(u8, name, "source.tar.gz")) "tar.gz" else null;
    const url = if (archive) |kind|
        try t.repo.path(ctx.alloc, "/archive/{s}.{s}", .{ try api.escape(ctx.alloc, shape.text(release, "tag_name")), kind })
    else
        shape.text(try assetNamed(ctx, release, name), "browser_download_url");
    if (std.Io.Dir.cwd().access(ctx.io, file, .{})) |_| return ctx.fail("{s} already exists", .{output orelse name}) else |_| {}
    _ = try t.client.download(url, file, false);
    if (output) |o| {
        try ctx.out.print("Downloaded {s} into {s}\n", .{ name, o });
    } else try ctx.out.print("Downloaded {s}\n", .{name});
    return 0;
}

fn createTag(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    var t = try chosen(ctx, inv);
    _ = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/tags", .{}), Tag{ .message = try render.typed(ctx, inv, "body", ""), .tag_name = name, .target = inv.get("branch") });
    try ctx.out.print("created tag {s}\n", .{name});
    return 0;
}

fn tagPath(ctx: *Ctx, t: *common.Target, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/tags/{s}", .{try api.escape(ctx.alloc, name)});
}

fn deleteTag(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    var t = try chosen(ctx, inv);
    _ = try t.client.call(.DELETE, try tagPath(ctx, &t, name), .{});
    try ctx.out.print("deleted tag {s}\n", .{name});
    return 0;
}

fn listTags(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try input.number(ctx, inv, "page", 1);
    var t = try chosen(ctx, inv);
    const tags = try t.client.getValue(try t.repo.path(ctx.alloc, "/tags?page={d}&limit=20", .{page}));
    for (if (tags == .array) tags.array.items else &.{}) |tag| try ctx.out.print("{s}\n", .{try render.line(ctx, tag, "name")});
    return 0;
}

fn viewTag(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    const tag = try t.client.getValue(try tagPath(ctx, &t, inv.arg(0).?));
    try ctx.out.print("{s}\n{s}\n", .{ try render.line(ctx, tag, "name"), try render.line(ctx, tag, "id") });
    if (shape.at(tag, "message") == .string) {
        try ctx.out.writeByte('\n');
        try render.quote(ctx, shape.text(tag, "message"));
        try ctx.out.writeByte('\n');
    }
    return 0;
}
