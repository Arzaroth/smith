//! gt's releases and their assets, other than reading them.
const std = @import("std");
const json = std.json;
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const code = @import("gt_code.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const place_flags = common.repo_flags ++ [_][]const u8{ "host", "user" };
const field_flags = common.write_flags ++ [_][]const u8{ "title", "notes", "notes-file", "editor", "target", "draft", "prerelease", "latest" };
const upload_flags = common.write_flags ++ [_][]const u8{ "name", "clobber" };
const download_flags = place_flags ++ [_][]const u8{ "archive", "clobber", "dir", "output", "pattern", "skip-existing" };

pub const answers = [_]Tool.Answer{
    .{ .path = "release create", .takes = &(field_flags ++ [_][]const u8{ "asset", "verify-tag", "notes-from-tag" }), .run = create },
    .{ .path = "release edit", .takes = &(field_flags ++ [_][]const u8{"tag"}), .run = edit },
    .{ .path = "release publish", .takes = &common.write_flags, .run = publish },
    .{ .path = "release delete", .takes = &(place_flags ++ [_][]const u8{ "yes", "delete-tag" }), .run = delete },
    .{ .path = "release upload", .takes = &upload_flags, .run = upload },
    .{ .path = "release download", .takes = &download_flags, .run = download },
    .{ .path = "release delete-asset", .takes = &(place_flags ++ [_][]const u8{"yes"}), .run = deleteNamedAsset },
    .{ .path = "release asset list", .takes = &common.in_repo, .run = assetList },
    .{ .path = "release asset upload", .takes = &upload_flags, .run = upload },
    .{ .path = "release asset download", .takes = &download_flags, .run = download },
    .{ .path = "release asset edit", .takes = &(common.write_flags ++ [_][]const u8{"name"}), .run = assetEdit },
    .{ .path = "release asset delete", .takes = &(place_flags ++ [_][]const u8{ "yes", "by-name" }), .run = assetDelete },
};

pub const refusals = [_]Tool.Refusal{};

comptime {
    code.covers("release create", shapes.release_fields);
    code.covers("release asset list", shapes.asset_fields);
}

const Fields = struct {
    tag_name: ?[]const u8 = null,
    target_commitish: ?[]const u8 = null,
    name: ?[]const u8 = null,
    body: ?[]const u8 = null,
    draft: ?bool = null,
    prerelease: ?bool = null,

    fn read(ctx: *Ctx, inv: *const Invocation) !Fields {
        if (inv.on("editor") and (inv.given("notes") or inv.given("notes-file"))) return common.usage(ctx, "--editor cannot be combined with --notes or --notes-file", .{});
        const f: Fields = .{
            .target_commitish = try code.notBlank(ctx, inv, "target"),
            .name = try code.notBlank(ctx, inv, "title"),
            .body = try common.written(ctx, inv, "notes", "notes-file"),
            .draft = code.switched(inv, "draft"),
            .prerelease = code.switched(inv, "prerelease"),
        };
        if (inv.get("latest")) |v| {
            if (!surface.contains(&.{ "", "true", "false", "auto" }, v)) return common.usage(ctx, "--latest takes true, false or auto, not \"{s}\"", .{v});
            return common.usage(ctx, "Forgejo always makes the newest stable release the latest, so --latest is not available; leave it out", .{});
        }
        return f;
    }
};

fn tagged(ctx: *Ctx, t: *target.Place, tag: []const u8) !json.Value {
    return t.client.getValue(try t.repo.path(ctx.alloc, "/releases/tags/{s}", .{try api.refPath(ctx, tag)}));
}

fn releasePath(ctx: *Ctx, t: *const target.Place, release: json.Value) ![]const u8 {
    return t.repo.path(ctx.alloc, "/releases/{d}", .{shape.int(release, "id")});
}

fn tagAt(ctx: *Ctx, t: *target.Place, tag: []const u8) !?json.Value {
    return code.find(t, try t.repo.path(ctx.alloc, "/tags/{s}", .{try api.refPath(ctx, tag)}));
}

/// A file to upload, opened before anything is sent.
const Upload = struct { name: []const u8, file: Io.File, size: u64 };

fn open(ctx: *Ctx, paths: []const []const u8) ![]const Upload {
    var files: std.ArrayList(Upload) = .empty;
    errdefer for (files.items) |f| f.file.close(ctx.io);
    for (paths) |path| {
        const name = std.fs.path.basename(path);
        for (files.items) |f| if (std.mem.eql(u8, f.name, name)) return common.usage(ctx, "two files would both be uploaded as {s}; rename one of them", .{name});
        const where = try common.inCwd(ctx, path);
        const at = Io.Dir.cwd().statFile(ctx.io, where, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        if (at.kind != .file) return common.usage(ctx, "{s} is not a regular file", .{path});
        const file = Io.Dir.cwd().openFile(ctx.io, where, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        errdefer file.close(ctx.io);
        try files.append(ctx.alloc, .{ .name = name, .file = file, .size = at.size });
    }
    return files.items;
}

fn send(ctx: *Ctx, inv: *const Invocation, t: *target.Place, release: json.Value, up: Upload, name: []const u8) !json.Value {
    const path = try std.fmt.allocPrint(ctx.alloc, "{s}/assets?name={s}", .{ try releasePath(ctx, t, release), try api.escape(ctx.alloc, name) });
    const r = try t.client.uploadFile(path, name, up.file, up.size);
    try common.done(ctx, inv, "Uploaded {s} to release {s}", .{ name, shape.text(release, "tag_name") });
    return t.client.parseValue(r.body);
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "a tag or file", inv.positionals);
    var tag = inv.arg(0) orelse "";
    if (tag.len > 0) try code.requireRefs(ctx, "tag", &.{tag});
    if (tag.len == 0 and std.mem.eql(u8, code.given(inv, "notes-file"), "-")) return common.usage(ctx, "--notes-file - requires a tag", .{});
    const files = try open(ctx, try std.mem.concat(ctx.alloc, []const u8, &.{ inv.positionals[@min(1, inv.positionals.len)..], try code.separated(ctx, inv, "asset") }));
    defer for (files) |f| f.file.close(ctx.io);
    var fields = try Fields.read(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const full = try t.repo.fullName(ctx.alloc);
    if (tag.len == 0) {
        if (!ctx.interactive()) return common.usage(ctx, "name the tag to release", .{});
        tag = try ctx.prompt("Tag:");
        try code.requireRefs(ctx, "tag", &.{tag});
    }
    if (fields.target_commitish) |ref| fields.target_commitish = try code.serverRef(ctx, &t, ref);
    const remote = try code.remoteOf(ctx, t.repo);
    const from_tag = inv.on("notes-from-tag");
    var message: []const u8 = "";
    if (inv.on("verify-tag") or from_tag or (remote != null and fields.target_commitish == null)) {
        if (try tagAt(ctx, &t, tag)) |found| {
            message = unsigned(shape.text(found, "message"));
        } else fields.target_commitish = try explainMissing(ctx, inv, &t, tag, remote);
    }
    if (inv.on("editor")) fields.body = try ctx.editText("notes.md", "");
    if (from_tag) fields.body = if (fields.body) |b| if (b.len > 0) try std.fmt.allocPrint(ctx.alloc, "{s}\n{s}", .{ b, message }) else message else message;
    if (fields.draft orelse false) if (fields.target_commitish) |ref| try code.requireCommit(ctx, &t, ref);
    if (inv.positionals.len == 0 and !(try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Create release {s} in {s}?", .{ tag, full }), false))) return error.Canceled;
    fields.tag_name = tag;
    if (fields.name == null) fields.name = tag;
    if (fields.draft == null) fields.draft = false;
    if (fields.prerelease == null) fields.prerelease = false;

    var release = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/releases", .{}), fields);
    try common.done(ctx, inv, "Created {s} {s} in {s}", .{ if (fields.draft.?) "draft release" else "release", tag, full });
    var failed = false;
    var assets: json.Array = .init(ctx.alloc);
    try assets.appendSlice(shape.elements(release, "assets"));
    for (files) |f| {
        const asset = send(ctx, inv, &t, release, f, f.name) catch |e| switch (e) {
            error.Reported, error.AuthRequired => {
                try ctx.err.print("release {s} was created, but {s} was not uploaded\n", .{ tag, f.name });
                failed = true;
                continue;
            },
            else => return e,
        };
        try assets.append(asset);
    }
    try release.object.put(ctx.alloc, "assets", .{ .array = assets });
    if (p.out != null) _ = try p.one(release, shapes.release_fields) else try ctx.out.print("{s}\n", .{shape.text(release, "html_url")});
    return @intFromBool(failed);
}

/// A tag's message without the signature that ends it.
fn unsigned(message: []const u8) []const u8 {
    const body = std.mem.trimEnd(u8, message, "\r\n");
    inline for (.{ "PGP SIGNATURE", "SSH SIGNATURE", "SIGNED MESSAGE" }) |kind| {
        if (std.mem.endsWith(u8, body, "\n-----END " ++ kind ++ "-----")) if (std.mem.lastIndexOf(u8, body, "-----BEGIN " ++ kind ++ "-----")) |start| {
            if (start == 0 or body[start - 1] == '\n') return std.mem.trimEnd(u8, body[0..start], "\r\n");
        };
    }
    return message;
}

/// Refuses to let the server make a missing tag where the user would not
/// expect it; returns when it would be the commit checked out here.
fn explainMissing(ctx: *Ctx, inv: *const Invocation, t: *target.Place, tag: []const u8, remote: ?[]const u8) !?[]const u8 {
    const info = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const full = try t.repo.fullName(ctx.alloc);
    if (remote) |name| if (try code.localRef(ctx, try std.fmt.allocPrint(ctx.alloc, "refs/tags/{s}", .{tag})))
        return ctx.fail("tag {s} is not in {s} yet; push it first: git push {s} {s}{s}", .{ tag, full, name, tag, if (inv.on("verify-tag") or inv.on("notes-from-tag")) "" else ", or pass --target to create it on the server" });
    if (inv.on("notes-from-tag")) return ctx.fail("--notes-from-tag requires an existing tag, and {s} has no tag {s}", .{ full, tag });
    if (inv.on("verify-tag")) return ctx.fail("{s} has no tag {s}; create it first or drop --verify-tag", .{ full, tag });
    const head = try code.localCommit(ctx, "HEAD") orelse return ctx.fail("cannot verify HEAD; pass --target", .{});
    const branch = shape.text(info, "default_branch");
    if (branch.len == 0) return ctx.fail("cannot verify the default branch; pass --target", .{});
    const there = try t.client.getValue(try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.refPath(ctx, branch)}));
    const sha = shape.text(there, "commit.id");
    if (std.mem.eql(u8, sha, head)) return head;
    return ctx.fail("{s} has no tag {s}, and Forgejo would create it at {s} ({s}), not at HEAD ({s}); push HEAD and pass --target HEAD, or --target {s}", .{ full, tag, branch, code.shortSha(sha), code.shortSha(head), branch });
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const tags = inv.positionals;
    try code.requireText(ctx, "tag", tags);
    inline for (.{ "draft", "prerelease", "latest" }) |flag| if (inv.given(flag)) for (tags) |tag| {
        const word = std.ascii.eqlIgnoreCase(tag, "true") or std.ascii.eqlIgnoreCase(tag, "false") or (comptime std.mem.eql(u8, flag, "latest")) and std.ascii.eqlIgnoreCase(tag, "auto");
        if (word) return common.usage(ctx, "--" ++ flag ++ " takes no separate value; use --" ++ flag ++ "={s}", .{tag});
    };
    if (inv.on("editor") and tags.len != 1) return common.usage(ctx, "--editor requires one release", .{});
    var fields = try Fields.read(ctx, inv);
    if (fields.body) |b| if (b.len == 0) return cleared(ctx);
    if (inv.get("tag")) |tag| {
        if (tags.len != 1 or code.blank(tag)) return common.usage(ctx, "--tag requires one release and a new tag", .{});
        try code.requireRefs(ctx, "tag", &.{tag});
        fields.tag_name = tag;
    }
    const f = fields;
    if (!inv.on("editor") and f.tag_name == null and f.target_commitish == null and f.name == null and f.body == null and f.draft == null and f.prerelease == null)
        return common.usage(ctx, "nothing to edit; pass a flag such as --title or --notes", .{});
    var batch = try common.Batch.init(ctx, inv, tags.len);
    var t = try target.repository(ctx, inv, null);
    if (fields.target_commitish) |ref| fields.target_commitish = try code.serverRef(ctx, &t, ref);
    if (inv.on("editor")) {
        const body = try ctx.editText("notes.md", shape.text(try tagged(ctx, &t, tags[0]), "body"));
        if (code.blank(body)) return cleared(ctx);
        fields.body = body;
    }
    for (tags) |tag| try batch.add(tag, editOne(ctx, inv, &t, tag, fields));
    return batch.finish(shapes.release_fields);
}

fn cleared(ctx: *Ctx) error{Usage} {
    return common.usage(ctx, "release notes cannot be cleared because the server ignores empty ones; replace them, or delete and recreate the release", .{});
}

fn editOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, tag: []const u8, wanted: Fields) !json.Value {
    const release = try tagged(ctx, t, tag);
    var fields = wanted;
    const old = shape.text(release, "tag_name");
    if (!shape.on(release, "draft")) try keepCommit(ctx, t, release, &fields);
    if (fields.target_commitish) |ref| try code.requireCommit(ctx, t, ref);
    if (fields.tag_name) |new| if (!std.mem.eql(u8, new, old)) {
        const path = try t.repo.path(ctx.alloc, "/releases/tags/{s}", .{try api.escape(ctx.alloc, new)});
        if (try code.exists(t, path)) return ctx.fail("release {s} already exists in {s}", .{ new, try t.repo.fullName(ctx.alloc) });
    };
    const item = try t.client.sendValue(.PATCH, try releasePath(ctx, t, release), fields);
    try common.done(ctx, inv, "Edited release {s} in {s}", .{ shape.text(item, "tag_name"), try t.repo.fullName(ctx.alloc) });
    return item;
}

/// A published release stays at its commit: an existing tag cannot be moved
/// by a target, and a new tag is made where the old one was.
fn keepCommit(ctx: *Ctx, t: *target.Place, release: json.Value, fields: *Fields) !void {
    const old = shape.text(release, "tag_name");
    const tag = fields.tag_name orelse old;
    const same = std.mem.eql(u8, tag, old);
    if (fields.target_commitish) |ref| {
        if (same and std.mem.eql(u8, ref, shape.text(release, "target_commitish"))) return;
        if (try tagAt(ctx, t, tag) != null) return ctx.fail("tag {s} exists already, so the release target cannot move it", .{tag});
        return;
    }
    if (same or try tagAt(ctx, t, tag) != null) return;
    const kept = try tagAt(ctx, t, old) orelse return ctx.fail("tag {s} does not exist; pass --target to choose the commit of tag {s}", .{ old, tag });
    fields.target_commitish = shape.text(kept, "commit.sha");
}

fn publish(ctx: *Ctx, inv: *const Invocation) !u8 {
    const tags = inv.positionals;
    try code.requireText(ctx, "tag", tags);
    var batch = try common.Batch.init(ctx, inv, tags.len);
    var t = try target.repository(ctx, inv, null);
    for (tags) |tag| try batch.add(tag, publishOne(ctx, inv, &t, tag));
    return batch.finish(shapes.release_fields);
}

fn publishOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, tag: []const u8) !json.Value {
    const release = try tagged(ctx, t, tag);
    if (!shape.on(release, "draft")) {
        try common.warn(ctx, "release {s} is already published", .{tag});
        return release;
    }
    const item = try t.client.sendValue(.PATCH, try releasePath(ctx, t, release), Fields{ .draft = false });
    try common.done(ctx, inv, "Published release {s} in {s}", .{ tag, try t.repo.fullName(ctx.alloc) });
    return item;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const tags = inv.positionals;
    try code.requireText(ctx, "tag", tags);
    var t = try target.repository(ctx, inv, null);
    const with_tag = inv.on("delete-tag");
    try common.confirm(ctx, inv, "Delete {s}{s} from {s}?", .{ try code.quantity(ctx, tags, "release", "releases"), if (!with_tag) "" else if (tags.len == 1) " and its tag" else " with their tags", try t.repo.fullName(ctx.alloc) });
    var batch = try common.Batch.init(ctx, inv, tags.len);
    for (tags) |tag| try batch.add(tag, deleteOne(ctx, inv, &t, tag, with_tag));
    return batch.finish(shapes.release_fields);
}

fn deleteOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, tag: []const u8, with_tag: bool) !json.Value {
    const release = try tagged(ctx, t, tag);
    _ = try t.client.call(.DELETE, try releasePath(ctx, t, release), .{});
    if (with_tag) {
        const path = try t.repo.path(ctx.alloc, "/tags/{s}", .{try api.refPath(ctx, shape.text(release, "tag_name"))});
        const r = try t.client.raw(.DELETE, path, .{});
        if (!r.ok()) {
            try ctx.err.print("release {s} was deleted, but its tag was not\n", .{tag});
            return t.client.failStatus(.DELETE, path, r);
        }
    }
    try common.done(ctx, inv, "Deleted release {s}{s} from {s}", .{ tag, if (with_tag) " and its tag" else "", try t.repo.fullName(ctx.alloc) });
    return release;
}

fn assetList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "tag", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const all = shape.elements(try tagged(ctx, &t, inv.arg(0).?), "assets");
    try p.hint(all.len);
    return p.list(p.window(all), shapes.asset_fields, &.{ "id", "name", "size", "download_count", "created_at", "url" });
}

fn assetName(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    const name = inv.get("name") orelse return null;
    if (code.blank(name)) return common.usage(ctx, "--name cannot be empty", .{});
    if (!code.fileName(name)) return common.usage(ctx, "--name \"{s}\" is not a valid file name", .{name});
    return name;
}

/// The asset an ID or an exact name picks.
fn findAsset(ctx: *Ctx, release: json.Value, raw: []const u8, by_name: bool) !json.Value {
    const all = shape.elements(release, "assets");
    const wanted = raw;
    if (!by_name) if (std.fmt.parseInt(i64, std.mem.trim(u8, raw, " \t\r\n"), 10)) |id| {
        for (all) |a| if (shape.int(a, "id") == id) return a;
    } else |_| {};
    var found: ?json.Value = null;
    for (all) |a| if (std.mem.eql(u8, shape.text(a, "name"), wanted)) {
        if (found != null) return ctx.fail("release {s} has several assets named {s}; use an ID", .{ shape.text(release, "tag_name"), wanted });
        found = a;
    };
    return found orelse ctx.fail("release {s} has no asset {s}", .{ shape.text(release, "tag_name"), wanted });
}

fn assetPath(ctx: *Ctx, t: *const target.Place, release: json.Value, asset: json.Value) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{s}/assets/{d}", .{ try releasePath(ctx, t, release), shape.int(asset, "id") });
}

fn upload(ctx: *Ctx, inv: *const Invocation) !u8 {
    try code.requireText(ctx, "a tag or file", inv.positionals);
    const paths = inv.positionals[1..];
    const name = try assetName(ctx, inv);
    if (name != null and paths.len != 1) return common.usage(ctx, "--name requires exactly one file", .{});
    const files = try open(ctx, paths);
    defer for (files) |f| f.file.close(ctx.io);
    var batch = try common.Batch.init(ctx, inv, files.len);
    var t = try target.repository(ctx, inv, null);
    const release = try tagged(ctx, &t, inv.arg(0).?);
    if (!inv.on("clobber")) for (files) |f| for (shape.elements(release, "assets")) |a|
        if (std.mem.eql(u8, shape.text(a, "name"), name orelse f.name)) return ctx.fail("release {s} already has an asset {s}; pass --clobber to replace it", .{ inv.arg(0).?, name orelse f.name });
    for (files) |f| try batch.add(f.name, replace(ctx, inv, &t, release, f, name orelse f.name));
    return batch.finish(shapes.asset_fields);
}

fn replace(ctx: *Ctx, inv: *const Invocation, t: *target.Place, release: json.Value, file: Upload, name: []const u8) !json.Value {
    const sent = try send(ctx, inv, t, release, file, name);
    for (shape.elements(release, "assets")) |old| if (std.mem.eql(u8, shape.text(old, "name"), name)) {
        const path = try assetPath(ctx, t, release, old);
        const r = try t.client.raw(.DELETE, path, .{});
        if (!r.ok()) {
            try ctx.err.print("uploaded {s}, but the asset it replaces was not deleted\n", .{name});
            return t.client.failStatus(.DELETE, path, r);
        }
    };
    return sent;
}

fn assetEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "a tag or asset", inv.positionals);
    const name = try assetName(ctx, inv) orelse return common.usage(ctx, "release asset edit requires --name", .{});
    var t = try target.repository(ctx, inv, null);
    const release = try tagged(ctx, &t, inv.arg(0).?);
    const asset = try findAsset(ctx, release, inv.arg(1).?, false);
    for (shape.elements(release, "assets")) |other| if (shape.int(other, "id") != shape.int(asset, "id") and std.mem.eql(u8, shape.text(other, "name"), name))
        return ctx.fail("release {s} already has an asset {s}; delete it first", .{ inv.arg(0).?, name });
    const item = try t.client.sendValue(.PATCH, try assetPath(ctx, &t, release, asset), .{ .name = name });
    try common.done(ctx, inv, "Renamed asset {s} to {s}", .{ shape.text(asset, "name"), name });
    if (p.out == null) return 0;
    return p.one(item, shapes.asset_fields);
}

fn deleteNamedAsset(ctx: *Ctx, inv: *const Invocation) !u8 {
    return deleteAssets(ctx, inv, true);
}

fn assetDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    return deleteAssets(ctx, inv, inv.on("by-name"));
}

fn deleteAssets(ctx: *Ctx, inv: *const Invocation, by_name: bool) !u8 {
    try code.requireText(ctx, "a tag or asset", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const release = try tagged(ctx, &t, inv.arg(0).?);
    var assets: std.ArrayList(json.Value) = .empty;
    var labels: std.ArrayList([]const u8) = .empty;
    for (inv.positionals[1..]) |raw| {
        const asset = try findAsset(ctx, release, raw, by_name);
        for (assets.items) |a| if (shape.int(a, "id") == shape.int(asset, "id")) return common.usage(ctx, "asset {s} is selected more than once", .{shape.text(asset, "name")});
        try assets.append(ctx.alloc, asset);
        try labels.append(ctx.alloc, shape.text(asset, "name"));
    }
    try common.confirm(ctx, inv, "Delete {s} from release {s}?", .{ try code.quantity(ctx, labels.items, "asset", "assets"), inv.arg(0).? });
    var batch = try common.Batch.init(ctx, inv, assets.items.len);
    for (assets.items, labels.items) |asset, label| try batch.add(label, deleteAsset(ctx, inv, &t, release, asset));
    return batch.finish(shapes.asset_fields);
}

fn deleteAsset(ctx: *Ctx, inv: *const Invocation, t: *target.Place, release: json.Value, asset: json.Value) !json.Value {
    _ = try t.client.call(.DELETE, try assetPath(ctx, t, release, asset), .{});
    try common.done(ctx, inv, "Deleted asset {s}", .{shape.text(asset, "name")});
    return asset;
}

/// Where a download goes, or that it is skipped because it is there already.
const Destination = struct { path: []const u8, skip: bool = false };

fn isDirectory(ctx: *Ctx, path: []const u8) !bool {
    if (std.mem.endsWith(u8, path, "/")) return true;
    return (Io.Dir.cwd().statFile(ctx.io, try common.inCwd(ctx, path), .{}) catch return false).kind == .directory;
}

fn destination(ctx: *Ctx, inv: *const Invocation, name: []const u8) !Destination {
    const output: []const u8 = code.given(inv, "output");
    if (std.mem.eql(u8, output, "-")) return .{ .path = "-" };
    const path = if (output.len > 0 and !try isDirectory(ctx, output)) output else path: {
        if (!code.fileName(name)) return common.usage(ctx, "cannot use \"{s}\" as a file name; pass --output", .{name});
        const dir = code.given(inv, "dir");
        break :path try std.fs.path.join(ctx.alloc, &.{ if (output.len > 0) output else if (dir.len > 0) dir else ".", name });
    };
    if (Io.Dir.cwd().statFile(ctx.io, try common.inCwd(ctx, path), .{ .follow_symlinks = false })) |_| {
        if (inv.on("skip-existing")) return .{ .path = path, .skip = true };
        if (!inv.on("clobber")) return common.usage(ctx, "{s} already exists; pass --clobber to replace it or --skip-existing to keep it", .{path});
    } else |e| if (e != error.FileNotFound) return ctx.fail("cannot write {s}: {t}", .{ path, e });
    return .{ .path = path };
}

fn save(ctx: *Ctx, inv: *const Invocation, t: *target.Place, url: []const u8, name: []const u8, to: Destination) !void {
    if (to.skip) return common.warn(ctx, "skipped {s}: {s} exists", .{ name, to.path });
    if (std.mem.eql(u8, to.path, "-")) {
        if (!ctx.stdout_tty) {
            _ = try t.client.call(.GET, url, .{ .accept = "*/*", .sink = ctx.out });
            return;
        }
        const r = try t.client.call(.GET, url, .{ .accept = "*/*" });
        if (std.mem.indexOfScalar(u8, r.body, 0) != null or !std.unicode.utf8ValidateSlice(r.body)) return common.usage(ctx, "refusing to write binary data to the terminal; pass --output FILE or redirect standard output", .{});
        return ctx.out.writeAll(try @import("../term.zig").clean(ctx.alloc, r.body, true));
    }
    const path = try common.inCwd(ctx, to.path);
    if (std.fs.path.dirname(path)) |dir| Io.Dir.cwd().createDirPath(ctx.io, dir) catch |e| return ctx.fail("cannot create {s}: {t}", .{ dir, e });
    _ = try t.client.download(url, path, inv.on("clobber"));
    try common.done(ctx, inv, "Downloaded {s} to {s}", .{ name, to.path });
}

fn download(ctx: *Ctx, inv: *const Invocation) !u8 {
    try code.requireText(ctx, "a tag or asset", inv.positionals);
    const output: []const u8 = code.given(inv, "output");
    const to_stdout = std.mem.eql(u8, output, "-");
    if (output.len > 0 and code.given(inv, "dir").len > 0) return common.usage(ctx, "--output cannot be combined with --dir", .{});
    if (inv.on("clobber") and inv.on("skip-existing")) return common.usage(ctx, "--clobber cannot be combined with --skip-existing", .{});
    if (to_stdout and (inv.on("clobber") or inv.on("skip-existing"))) return common.usage(ctx, "--output - writes no file, so it cannot be combined with --clobber or --skip-existing", .{});
    const patterns = try code.separated(ctx, inv, "pattern");
    for (patterns) |pattern| if (code.matches(pattern, "") == null) return common.usage(ctx, "invalid --pattern \"{s}\"", .{pattern});
    const names = inv.positionals[@min(1, inv.positionals.len)..];
    const format = if (inv.given("archive")) try common.choice(ctx, inv, "archive", &.{ "zip", "tar.gz" }) else null;
    if (format != null and names.len + patterns.len > 0) return common.usage(ctx, "--archive downloads the source code only; it cannot be combined with assets or --pattern", .{});

    var t = try target.repository(ctx, inv, null);
    const release = if (inv.arg(0)) |tag| try tagged(ctx, &t, tag) else try t.client.getValue(try t.repo.path(ctx.alloc, "/releases/latest", .{}));
    const tag = shape.text(release, "tag_name");
    if (format) |f| {
        const name = try std.fmt.allocPrint(ctx.alloc, "{s}-{s}.{s}", .{ t.repo.name, try std.mem.replaceOwned(u8, ctx.alloc, tag, "/", "-"), f });
        const to = try destination(ctx, inv, name);
        const url = try t.repo.path(ctx.alloc, "/archive/refs/tags/{s}.{s}", .{ try code.escapePath(ctx.alloc, tag), f });
        try save(ctx, inv, &t, url, name, to);
        return 0;
    }
    const all = shape.elements(release, "assets");
    if (names.len + patterns.len == 0 and all.len == 0) return ctx.fail("release {s} has no assets; pass --archive zip or --archive tar.gz to download its source code", .{tag});

    var picked: std.ArrayList(json.Value) = .empty;
    for (names) |name| try pick(ctx, &picked, try findAsset(ctx, release, name, false));
    for (patterns) |pattern| {
        var matched = false;
        for (all) |a| if (code.matches(pattern, shape.text(a, "name")).?) {
            try pick(ctx, &picked, a);
            matched = true;
        };
        if (!matched) return ctx.fail("no asset of release {s} matches \"{s}\"", .{ tag, pattern });
    }
    if (names.len + patterns.len == 0) try picked.appendSlice(ctx.alloc, all);
    if (names.len == 0 and !to_stdout and (output.len == 0 or try isDirectory(ctx, output))) try skipUnnameable(ctx, &picked);
    if (picked.items.len > 1 and output.len > 0 and (to_stdout or !try isDirectory(ctx, output))) return common.usage(ctx, "--output names one file, but {d} assets match; name one or pass --dir", .{picked.items.len});

    var places: std.ArrayList(Destination) = .empty;
    for (picked.items) |a| {
        const to = try destination(ctx, inv, shape.text(a, "name"));
        for (places.items) |other| if (std.ascii.eqlIgnoreCase(other.path, to.path)) return common.usage(ctx, "two assets would both be saved as {s}; download one at a time with --output", .{to.path});
        try places.append(ctx.alloc, to);
    }
    for (picked.items, places.items) |a, to| {
        const uuid = shape.text(a, "uuid");
        const url = if (uuid.len > 0) try std.fmt.allocPrint(ctx.alloc, "{s}/attachments/{s}", .{ try t.repo.host.webBase(ctx.alloc), try api.escape(ctx.alloc, uuid) }) else shape.text(a, "browser_download_url");
        try save(ctx, inv, &t, url, shape.text(a, "name"), to);
    }
    return 0;
}

fn pick(ctx: *Ctx, picked: *std.ArrayList(json.Value), asset: json.Value) !void {
    for (picked.items) |a| if (shape.int(a, "id") == shape.int(asset, "id")) return;
    try picked.append(ctx.alloc, asset);
}

/// Leaves out assets whose name cannot be a file's, unless none would be left.
fn skipUnnameable(ctx: *Ctx, picked: *std.ArrayList(json.Value)) !void {
    var usable: std.ArrayList(json.Value) = .empty;
    for (picked.items) |a| if (code.fileName(shape.text(a, "name"))) try usable.append(ctx.alloc, a);
    if (usable.items.len == 0 or usable.items.len == picked.items.len) return;
    for (picked.items) |a| if (!code.fileName(shape.text(a, "name"))) try common.warn(ctx, "skipped asset {d}: its name cannot be a file name; download it alone with --output", .{shape.int(a, "id")});
    picked.* = usable;
}
