const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;
const eql = common.eql;

const fmt = std.fmt.allocPrint;
const native = @import("../cmd/common.zig");
const cwd = std.Io.Dir.cwd;

pub const answers = [_]Tool.Answer{
    .{ .path = "packages list", .takes = &.{ "repo", "name", "package-type", "page", "per-page", "jq" }, .run = list },
    .{ .path = "packages upload", .takes = &.{ "repo", "name", "version", "filename" }, .run = upload },
    .{ .path = "packages download", .takes = &.{ "repo", "name", "version", "filename", "no-verify", "path", "force" }, .run = download },
    .{ .path = "packages delete", .takes = &.{ "repo", "id", "name", "version", "package-type", "yes" }, .run = delete },
    .{ .path = "runner list", .takes = &(common.list_flags ++ [_][]const u8{ "group", "instance" }), .run = runner },
    .{ .path = "runner create", .takes = &(common.read_flags ++ [_][]const u8{ "group", "instance", "description" }), .run = runner },
    .{ .path = "user events", .takes = &(common.page_flags ++ common.out_flags ++ [_][]const u8{"all"}), .run = events },
};
pub const refusals = [_]Tool.Refusal{
    .{ .path = "runner assign", .why = "Forgejo registers a runner in one scope" },
    .{ .path = "runner unassign", .why = "Forgejo registers a runner in one scope" },
    .{ .path = "runner delete", .why = "Forgejo requires the runner's registration scope as well as an ID" },
    .{ .path = "runner jobs", .why = "Forgejo has no job history by runner ID" },
    .{ .path = "runner managers", .why = "Forgejo has no runner managers" },
    .{ .path = "runner update", .why = "Forgejo cannot pause a runner through the API" },
    .{ .path = "runner-controller", .why = "Forgejo has no GitLab runner controllers" },
    .{ .path = "container-registry", .why = "Forgejo exposes container versions as packages without GitLab registry repository IDs. Use smith --mode glab packages list --package-type container" },
};

const Wanted = struct {
    project: []const u8,
    name: ?[]const u8 = null,
    pub fn keep(w: Wanted, v: json.Value) !bool {
        if (w.name) |s| if (std.ascii.findIgnoreCase(shape.text(v, "name"), s) == null) return false;
        return std.ascii.eqlIgnoreCase(w.project, shape.text(v, "repository.full_name"));
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const page = try common.Page.init(ctx, inv);
    const path = try native.query(ctx, try fmt(ctx.alloc, "/packages/{s}", .{at.repo.owner}), &.{.{ "type", inv.get("package-type") }});
    const items = try page.fetch(&at.client, path, null, Wanted{ .project = try at.name(), .name = inv.get("name") });
    ctx.jq = inv.get("jq");
    var out: json.Array = .init(ctx.alloc);
    for (items) |v| {
        if (ctx.jq != null) {
            var obj = try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "name" }, .{ .name = "version" }, .{ .name = "package_type", .from = "type" }, .{ .name = "created_at", .as = .time } }, v);
            try shapes.put(ctx, &obj, "project_id", shape.int(v, "repository.id"));
            try out.append(obj);
        } else try ctx.out.print("{d}\t{s}\t{s}\t{s}\n", .{ shape.int(v, "id"), try common.clean(ctx, shape.text(v, "name")), try common.clean(ctx, shape.text(v, "version")), try common.clean(ctx, shape.text(v, "type")) });
    }
    if (ctx.jq != null) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn segment(ctx: *Ctx, s: []const u8) ![]const u8 {
    if (s.len == 0 or eql(s, ".") or eql(s, "..") or std.mem.indexOfAny(u8, s, "/\\") != null) return common.usage(ctx, "expected one package path component", .{});
    return api.escape(ctx.alloc, s);
}

fn packagePath(at: *Place, kind: []const u8, name: []const u8, version: []const u8) ![]const u8 {
    const ctx = at.ctx;
    return fmt(ctx.alloc, "/packages/{s}/{s}/{s}/{s}", .{ at.repo.owner, try segment(ctx, kind), try segment(ctx, name), try segment(ctx, version) });
}

fn selected(at: *Place, inv: *const Invocation) ![]const u8 {
    const ctx = at.ctx;
    const path = try packagePath(at, inv.get("package-type") orelse "generic", try common.required(ctx, inv, "name"), try common.required(ctx, inv, "version"));
    const v = try at.client.getValue(path);
    if (!try (Wanted{ .project = try at.name() }).keep(v)) return ctx.fail("that package is not linked to {s}", .{try at.name()});
    return path;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const path = if (inv.arg(0) orelse inv.get("id")) |text| by_id: {
        if (inv.given("name") or inv.given("version") or inv.given("package-type") or (inv.arg(0) != null and inv.given("id"))) return common.usage(ctx, "select by ID or by name and version", .{});
        const id = try common.id(ctx, text, "package ID");
        const wanted = Wanted{ .project = try at.name() };
        for (try at.client.listValues(try fmt(ctx.alloc, "/packages/{s}", .{at.repo.owner}), 10000, null)) |v| {
            if (shape.int(v, "id") == id and try wanted.keep(v)) break :by_id try packagePath(&at, shape.text(v, "type"), shape.text(v, "name"), shape.text(v, "version"));
        }
        return ctx.fail("no package {d} in {s}", .{ id, try at.name() });
    } else try selected(&at, inv);
    if (!try ctx.confirm(try fmt(ctx.alloc, "Delete {s}?", .{path}), inv.on("yes"))) return error.Canceled;
    _ = try at.client.call(.DELETE, path, .{});
    return 0;
}

fn fileUrl(at: *Place, path: []const u8, name: []const u8) ![]const u8 {
    return fmt(at.ctx.alloc, "{s}/api{s}/{s}", .{ try at.repo.host.webBase(at.ctx.alloc), path, try segment(at.ctx, name) });
}

fn upload(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const name = try common.required(ctx, inv, "name");
    const path = try packagePath(&at, "generic", name, try common.required(ctx, inv, "version"));
    const file = inv.arg(0).?;
    const url = try fileUrl(&at, path, inv.get("filename") orelse std.fs.path.basename(file));
    const wanted = Wanted{ .project = try at.name() };
    const search = try native.query(ctx, try fmt(ctx.alloc, "/packages/{s}", .{at.repo.owner}), &.{ .{ "type", "generic" }, .{ "q", name } });
    var exists = false;
    for (try at.client.listValues(search, 10000, null)) |v| {
        if (!std.ascii.eqlIgnoreCase(shape.text(v, "name"), name)) continue;
        if (!try wanted.keep(v)) return ctx.fail("a package with this name exists outside {s}", .{wanted.project});
        exists = true;
    }
    const source = try cwd().openFile(ctx.io, file, .{});
    defer source.close(ctx.io);
    _ = try at.client.call(.PUT, url, .{ .content_type = "application/octet-stream", .upload = .{ .file = source, .size = (try source.stat(ctx.io)).size, .prefix = "", .suffix = "" } });
    if (!exists) {
        const link = try fmt(ctx.alloc, "/packages/{s}/generic/{s}/-/link/{s}", .{ at.repo.owner, try segment(ctx, name), at.repo.name });
        _ = at.client.call(.POST, link, .{}) catch |err| {
            try ctx.err.writeAll("The file was uploaded but linking the package failed.\n");
            return err;
        };
    }
    return 0;
}

fn download(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const name = try native.fileName(ctx, try common.required(ctx, inv, "filename"));
    const path = try selected(&at, inv);
    var dest = inv.get("path") orelse ".";
    if (std.mem.endsWith(u8, dest, "/")) try cwd().createDirPath(ctx.io, dest);
    if (cwd().statFile(ctx.io, dest, .{})) |stat| {
        if (stat.kind == .directory) dest = try std.fs.path.join(ctx.alloc, &.{ dest, name });
    } else |err| if (err != error.FileNotFound) return err;
    if (std.fs.path.dirname(dest)) |dir| try cwd().createDirPath(ctx.io, dir);
    const tmp = try fmt(ctx.alloc, "{s}.{s}.part", .{ dest, try ctx.nonce() });
    _ = try at.client.download(try fileUrl(&at, path, name), tmp, false);
    errdefer cwd().deleteFile(ctx.io, tmp) catch {};
    if (!inv.on("no-verify")) {
        const files = try at.client.listValues(try fmt(ctx.alloc, "{s}/files", .{path}), 10000, null);
        const expected = for (files) |v| {
            if (eql(shape.text(v, "name"), name)) break shape.text(v, "sha256");
        } else return ctx.fail("package has no checksum for {s}", .{name});
        const file = try cwd().openFile(ctx.io, tmp, .{});
        defer file.close(ctx.io);
        var hash = std.crypto.hash.sha2.Sha256.init(.{});
        var buf: [65536]u8 = undefined;
        var offset: u64 = 0;
        while (true) {
            const n = try file.readPositionalAll(ctx.io, &buf, offset);
            hash.update(buf[0..n]);
            if (n < buf.len) break;
            offset += n;
        }
        const hex = std.fmt.bytesToHex(hash.finalResult(), .lower);
        if (!std.ascii.eqlIgnoreCase(expected, &hex)) return ctx.fail("checksum mismatch for {s}", .{name});
    }
    if (inv.on("force")) try cwd().rename(tmp, cwd(), dest, ctx.io) else try cwd().renamePreserve(tmp, cwd(), dest, ctx.io);
    try ctx.out.print("{s}\n", .{dest});
    return 0;
}

fn runner(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "instance", "group", "repo" });
    const at = if (!inv.on("instance") and !inv.given("group")) try common.place(ctx, inv, null) else null;
    var client = if (at) |p| p.client else try common.hostClient(ctx, null);
    const path = if (at) |p| try p.path("/actions/runners", .{}) else if (inv.get("group")) |g| try fmt(ctx.alloc, "/orgs/{s}/actions/runners", .{try segment(ctx, g)}) else "/admin/actions/runners";
    if (eql(inv.path(), "runner create")) {
        const name = try common.required(ctx, inv, "description");
        const made = try client.sendValue(.POST, path, .{ .name = name, .description = name });
        if (as_json) return common.printJson(ctx, made);
        try ctx.out.print("{s}\n", .{shape.text(made, "token")});
        return 0;
    }
    var out: json.Array = .init(ctx.alloc);
    for (try page.all(&client, path, null)) |r| {
        const desc = shape.text(r, "description");
        if (as_json) {
            var v = try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "description" }, .{ .name = "status" }, .{ .name = "tag_list", .from = "labels", .as = .strings } }, r);
            try shapes.put(ctx, &v, "name", shape.text(r, "name"));
            try out.append(v);
        } else try ctx.out.print("{d}\t{s}\t{s}\n", .{ shape.int(r, "id"), try common.clean(ctx, shape.text(r, "status")), try common.clean(ctx, desc) });
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn events(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    const at = if (inv.on("all")) null else try common.place(ctx, inv, null);
    var client = if (at) |p| p.client else try common.hostClient(ctx, null);
    const login = try common.me(ctx, &client);
    const path = try fmt(ctx.alloc, "/users/{s}/activities/feeds?only-performed-by=true", .{try api.escape(ctx.alloc, login)});
    const Filter = struct {
        repo: ?[]const u8,
        pub fn keep(f: @This(), v: json.Value) !bool {
            return if (f.repo) |r| std.ascii.eqlIgnoreCase(r, shape.text(v, "repo.full_name")) else true;
        }
    };
    const items = try page.fetch(&client, path, null, Filter{ .repo = if (at) |p| try p.name() else null });
    var out: json.Array = .init(ctx.alloc);
    for (items) |v| {
        if (as_json) try out.append(try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "project_id", .from = "repo_id", .as = .int }, .{ .name = "action_name", .from = "op_type" }, .{ .name = "author", .from = "act_user", .as = .{ .one = &shapes.user } }, .{ .name = "created_at", .from = "created", .as = .time } }, v)) else try ctx.out.print("{s}\t{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, "created")), try common.clean(ctx, shape.text(v, "op_type")), try common.clean(ctx, shape.text(v, "repo.full_name")) });
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    return 0;
}
