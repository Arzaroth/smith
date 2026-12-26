const Registry = @This();
const std = @import("std");
const api = @import("api.zig");
const Ctx = @import("Ctx.zig");
const json = std.json;
const same = std.ascii.eqlIgnoreCase;

client: *api.Client,
owner: []const u8,

pub fn component(ctx: *Ctx, s: []const u8) ![]const u8 {
    if (std.mem.trim(u8, s, " \t\r\n").len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) {
        try ctx.err.writeAll("expected a package path component\n");
        return error.Usage;
    }
    return api.escape(ctx.alloc, s);
}

fn path(reg: Registry, parts: []const []const u8) ![]const u8 {
    const ctx = reg.client.ctx;
    var out: std.ArrayList(u8) = .empty;
    try out.print(ctx.alloc, "/packages/{s}", .{try component(ctx, reg.owner)});
    for (parts) |s| try out.print(ctx.alloc, "/{s}", .{try component(ctx, s)});
    return out.items;
}

fn text(v: json.Value, key: []const u8) []const u8 {
    const item = if (v == .object) v.object.get(key) orelse return "" else return "";
    return if (item == .string) item.string else "";
}

const Filter = struct {
    kind: ?[]const u8,
    exact: ?[]const u8,
    pub fn keep(filter: Filter, v: json.Value) !bool {
        if (filter.kind) |k| if (!same(k, text(v, "type"))) return false;
        if (filter.exact) |name| if (!same(name, text(v, "name"))) return false;
        return true;
    }
};

pub fn list(reg: Registry, kind: ?[]const u8, search: ?[]const u8, exact: ?[]const u8, limit: u32) ![]json.Value {
    const ctx = reg.client.ctx;
    var url: std.ArrayList(u8) = .empty;
    try url.appendSlice(ctx.alloc, try reg.path(&.{}));
    if (kind) |k| try url.print(ctx.alloc, "?type={s}", .{try component(ctx, k)});
    if (exact orelse search) |q| try url.print(ctx.alloc, "{c}q={s}", .{ @as(u8, if (kind != null) '&' else '?'), try api.escape(ctx.alloc, q) });
    return reg.client.listMatching(url.items, limit, null, Filter{ .kind = kind, .exact = exact });
}

fn fraction(timestamp: []const u8) []const u8 {
    if (timestamp.len <= 20 or timestamp[19] != '.') return "";
    const raw = timestamp[20..];
    const end = std.mem.indexOfNone(u8, raw, "0123456789") orelse raw.len;
    return std.mem.trimEnd(u8, raw[0..end], "0");
}

fn newer(a: []const u8, b: []const u8) bool {
    const parse = @import("term.zig").parseTime;
    const left = parse(a) orelse return false;
    const right = parse(b) orelse return true;
    if (left != right) return left > right;
    return std.mem.lessThan(u8, fraction(b), fraction(a));
}

fn latest(reg: Registry, kind: []const u8, name: []const u8) !json.Value {
    const versions = try reg.list(kind, null, name, std.math.maxInt(u32));
    if (versions.len == 0) return reg.client.ctx.fail("no versions of {s} found", .{name});
    var newest = versions[0];
    for (versions[1..]) |v| if (newer(text(v, "created_at"), text(newest, "created_at"))) {
        newest = v;
    };
    return newest;
}

pub fn view(reg: Registry, kind: []const u8, name: []const u8, version: ?[]const u8) !json.Value {
    var item = if (version) |v| try reg.client.getValue(try reg.path(&.{ kind, name, v })) else try reg.latest(kind, name);
    if (item != .object or !same(name, text(item, "name")) or !same(kind, text(item, "type"))) return reg.client.ctx.fail("unexpected package", .{});
    const files = try reg.client.getValue(try reg.path(&.{ kind, name, text(item, "version"), "files" }));
    try item.object.put(reg.client.ctx.alloc, "files", files);
    return item;
}

pub fn delete(reg: Registry, kind: []const u8, name: []const u8, version: ?[]const u8) !void {
    const url = if (version) |v| try reg.path(&.{ kind, name, v }) else try reg.path(&.{ kind, name });
    _ = try reg.client.call(.DELETE, url, .{});
}

pub fn link(reg: Registry, kind: []const u8, name: []const u8, repository: ?[]const u8) !void {
    const url = if (repository) |repo| try reg.path(&.{ kind, name, "-", "link", repo }) else try reg.path(&.{ kind, name, "-", "unlink" });
    const r = try reg.client.raw(.POST, url, .{});
    if (r.ok()) return;
    if (r.status == 400) {
        const v = try reg.latest(kind, name);
        const current = if (v == .object) v.object.get("repository") orelse .null else return reg.client.failStatus(.POST, url, r);
        if (repository) |repo| {
            if (same(text(current, "full_name"), try std.mem.join(reg.client.ctx.alloc, "/", &.{ reg.owner, repo }))) return;
        } else if (current == .null) return;
    }
    return reg.client.failStatus(.POST, url, r);
}

pub fn upload(reg: Registry, name: []const u8, version: []const u8, paths: []const []const u8) !void {
    const ctx = reg.client.ctx;
    const File = struct { file: std.Io.File, size: u64, name: []const u8 };
    var files: std.ArrayList(File) = .empty;
    defer for (files.items) |f| f.file.close(ctx.io);
    for (paths) |file_path| {
        const base = std.fs.path.basename(file_path);
        _ = try component(ctx, base);
        for (files.items) |prev| if (same(prev.name, base)) {
            try ctx.err.print("duplicate package file {s}\n", .{base});
            return error.Usage;
        };
        const file = std.Io.Dir.cwd().openFile(ctx.io, file_path, .{}) catch |e| return ctx.fail("cannot open {s}: {t}", .{ file_path, e });
        errdefer file.close(ctx.io);
        const stat = try file.stat(ctx.io);
        if (stat.kind != .file) return ctx.fail("expected a regular file", .{});
        try files.append(ctx.alloc, .{ .file = file, .size = stat.size, .name = base });
    }
    const url = try reg.path(&.{ "generic", name, version, "files" });
    const r = try reg.client.raw(.GET, url, .{});
    if (r.ok()) {
        const existing = try reg.client.parseValue(r.body);
        if (existing != .array) return ctx.fail("invalid package file list", .{});
        for (existing.array.items) |item| for (files.items) |f| if (same(f.name, text(item, "name"))) return ctx.fail("package already contains {s}", .{f.name});
    } else if (r.status != 404) return reg.client.failStatus(.GET, url, r);
    const host = try reg.client.host.webBase(ctx.alloc);
    for (files.items, 0..) |f, i| {
        const endpoint = try std.mem.concat(ctx.alloc, u8, &.{ host, "/api", try reg.path(&.{ "generic", name, version, f.name }) });
        errdefer if (i > 0) ctx.err.print("{d} files already uploaded\n", .{i}) catch {};
        _ = try reg.client.call(.PUT, endpoint, .{ .content_type = "application/octet-stream", .upload = .{ .prefix = "", .file = f.file, .size = f.size, .suffix = "" } });
    }
}
test "package creation times compare offsets before fractional seconds" {
    try std.testing.expect(newer("2026-01-01T12:00:00.900Z", "2026-01-01T13:00:00.100+01:00"));
    try std.testing.expect(!newer("2026-01-01T12:00:00.900Z", "2026-01-01T12:00:00.9Z"));
}
