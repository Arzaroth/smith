const std = @import("std");
const json = std.json;
const api = @import("../api.zig");
const unpack = @import("../unpack.zig");
const term = @import("../term.zig");
const files = @import("../cmd/common.zig");
const Ctx = @import("../Ctx.zig");
const Tool = @import("Tool.zig");
const Invocation = Tool.Invocation;
const common = @import("gt_common.zig");
const act = @import("gt_actions.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const cwd = std.Io.Dir.cwd;

pub const Destination = struct {
    dir: []const u8,
    output: ?[]const u8,
    existing: unpack.Existing,

    pub fn init(ctx: *Ctx, inv: *const Invocation) !Destination {
        if (inv.given("dir") and inv.given("output")) return common.usage(ctx, "--output conflicts with --dir", .{});
        if (inv.on("clobber") and inv.on("skip-existing")) return common.usage(ctx, "--clobber conflicts with --skip-existing", .{});
        const output = inv.get("output");
        if (output) |value| {
            if (value.len == 0) return common.usage(ctx, "--output needs a file name", .{});
            if (std.mem.eql(u8, value, "-") and (inv.on("clobber") or inv.on("skip-existing"))) return common.usage(ctx, "cannot overwrite or skip standard output", .{});
        }
        return .{
            .dir = try common.inCwd(ctx, inv.get("dir") orelse "."),
            .output = output,
            .existing = if (inv.on("clobber")) .replace else if (inv.on("skip-existing")) .keep else .refuse,
        };
    }

    pub fn save(d: Destination, client: *api.Client, url: []const u8, name: []const u8) !void {
        const ctx = client.ctx;
        const path = if (d.output) |out| blk: {
            if (std.mem.eql(u8, out, "-")) {
                if (ctx.stdout_tty) return common.usage(ctx, "refusing to write an archive to a terminal", .{});
                _ = try client.call(.GET, url, .{ .accept = "application/zip", .sink = ctx.out });
                return;
            }
            break :blk try common.inCwd(ctx, out);
        } else try std.fs.path.join(ctx.alloc, &.{ d.dir, name });
        if (std.fs.path.dirname(path)) |parent| try cwd().createDirPath(ctx.io, parent);
        if (d.existing != .replace) {
            if (cwd().statFile(ctx.io, path, .{ .follow_symlinks = false })) |_| {
                if (d.existing == .keep) return;
                return common.usage(ctx, "{s} already exists", .{path});
            } else |e| if (e != error.FileNotFound) return ctx.fail("cannot check {s}: {t}", .{ path, e });
        }
        _ = try client.download(url, path, d.existing == .replace);
    }
};

pub fn download(ctx: *Ctx, inv: *const Invocation) !u8 {
    const dest = try Destination.init(ctx, inv);
    const names = try common.listed(ctx, inv, "name");
    const patterns = try common.listed(ctx, inv, "pattern");
    if ((inv.given("name") and names.len == 0) or (inv.given("pattern") and patterns.len == 0)) return common.usage(ctx, "empty artifact selector", .{});
    const single = names.len == 1 and patterns.len == 0;
    if (dest.output != null and (!single or !inv.on("zip"))) return common.usage(ctx, "--output requires --zip and one --name without --pattern", .{});
    const ref = try act.Reference.parse(ctx, inv);
    if (ref.job != null) return common.usage(ctx, "supply a run URL instead of a job URL", .{});
    const s = try act.select(ctx, inv, ref, &.{});
    const reader: act.Reader = .init(ctx, s.place);
    const items = try reader.client.listValues(try reader.path("/runs/{d}/artifacts", .{s.id}), std.math.maxInt(u32), "artifacts");
    var latest: json.ObjectMap = .empty;
    for (items) |item| {
        const name = shape.text(item, "name");
        if (latest.get(name)) |seen| if (shape.int(seen, "id") >= shape.int(item, "id")) continue;
        try latest.put(ctx.alloc, name, item);
    }
    for (names) |name| if (!latest.contains(name)) return ctx.fail("no artifact named {s}", .{name});
    var chosen: std.ArrayList(json.Value) = .empty;
    var paths: std.StringHashMapUnmanaged(void) = .empty;
    for (latest.keys(), latest.values()) |name, item| {
        if (names.len + patterns.len > 0 and !surface.contains(names, name)) {
            for (patterns) |pattern| {
                if (term.glob(pattern, name)) break;
            } else continue;
        }
        if (shape.on(item, "expired")) continue;
        if (shape.int(item, "id") <= 0) return ctx.fail("invalid artifact ID", .{});
        if (!single or (inv.on("zip") and dest.output == null)) {
            _ = try files.fileName(ctx, name);
            if (std.mem.indexOfScalar(u8, name, ':') != null) return common.usage(ctx, "unsafe artifact name", .{});
            const entry = try paths.getOrPut(ctx.alloc, try std.ascii.allocLowerString(ctx.alloc, name));
            if (entry.found_existing) return common.usage(ctx, "artifact names would collide on disk", .{});
        }
        try chosen.append(ctx.alloc, item);
    }
    if (chosen.items.len == 0) return ctx.fail("no matching unexpired artifacts in run {d}", .{s.id});
    for (chosen.items) |item| {
        const name = shape.text(item, "name");
        const url = try reader.path("/artifacts/{d}/zip", .{shape.int(item, "id")});
        if (inv.on("zip")) {
            try dest.save(reader.client, url, try std.fmt.allocPrint(ctx.alloc, "{s}.zip", .{name}));
            continue;
        }
        try cwd().createDirPath(ctx.io, dest.dir);
        const dir = if (single) dest.dir else try std.fs.path.join(ctx.alloc, &.{ dest.dir, name });
        if (!single) {
            if (cwd().statFile(ctx.io, dir, .{ .follow_symlinks = false })) |stat| {
                if (stat.kind != .directory) return ctx.fail("unsafe artifact directory", .{});
            } else |e| if (e != error.FileNotFound) return e;
        }
        const path = try std.fs.path.join(ctx.alloc, &.{ dest.dir, try ctx.nonce() });
        _ = try reader.client.download(url, path, false);
        defer cwd().deleteFile(ctx.io, path) catch {};
        try unpack.unpack(ctx, path, dir, dest.existing);
    }
    return 0;
}
