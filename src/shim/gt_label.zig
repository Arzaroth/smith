const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const metadata = @import("gt_metadata.zig");
const scope = @import("gt_scope.zig");
const base = common.write_flags ++ [_][]const u8{"org"};
const edit_flags = base ++ [_][]const u8{ "archived", "color", "description", "exclusive" };
const copy_flags = base ++ [_][]const u8{"force"};

pub const answers = [_]Tool.Answer{
    .{ .path = "label create", .takes = &(edit_flags ++ [_][]const u8{"force"}), .run = write },
    .{ .path = "label edit", .takes = &(edit_flags ++ [_][]const u8{ "by-name", "name" }), .run = write },
    .{ .path = "label delete", .takes = &.{ "by-name", "org", "yes", "repo", "remote", "host", "user" }, .run = remove },
    .{ .path = "label clone", .takes = &copy_flags, .run = copy },
    .{ .path = "label import", .takes = &copy_flags, .run = copy },
    .{ .path = "label export", .takes = &(base ++ [_][]const u8{"output"}), .run = save },
};

const Row = struct {
    name: ?[]const u8 = null,
    color: ?[]const u8 = null,
    description: ?[]const u8 = null,
    exclusive: ?bool = null,
    is_archived: ?bool = null,

    fn from(item: json.Value) Row {
        return .{ .name = shape.text(item, "name"), .color = shape.text(item, "color"), .description = shape.text(item, "description"), .exclusive = shape.on(item, "exclusive"), .is_archived = shape.on(item, "is_archived") };
    }

    fn validate(row: *Row, ctx: *Ctx) !void {
        if (row.name) |v| {
            row.name = trim(v);
            if (row.name.?.len == 0) return common.usage(ctx, "label name cannot be empty", .{});
        }
        if (row.color) |v| {
            const hex = if (std.mem.startsWith(u8, v, "#")) v[1..] else v;
            if (hex.len != 6 or !validColor(hex)) return common.usage(ctx, "expected six hex digits for the label color", .{});
            row.color = hex;
        }
    }

    fn validColor(hex: []const u8) bool {
        for (hex) |c| if (!std.ascii.isHex(c)) return false;
        return true;
    }
};

const Catalog = struct {
    client: api.Client,
    path: []const u8,
    entries: []const json.Value,

    fn load(ctx: *Ctx, inv: *const Invocation) !Catalog {
        if (inv.given("org") and inv.given("remote")) return common.usage(ctx, "--org conflicts with --remote", .{});
        var owner = try scope.resolve(ctx, inv);
        const path = try std.mem.concat(ctx.alloc, u8, &.{ owner.base, "/labels" });
        const entries = try owner.client.listValues(path, std.math.maxInt(u32), null);
        return .{ .client = owner.client, .path = path, .entries = entries };
    }

    fn itemPath(c: *const Catalog, ctx: *Ctx, item: json.Value) ![]const u8 {
        const id = shape.int(item, "id");
        if (id <= 0) return ctx.fail("server returned a label without an ID", .{});
        return std.fmt.allocPrint(ctx.alloc, "{s}/{d}", .{ c.path, id });
    }

    fn apply(c: *Catalog, ctx: *Ctx, inv: *const Invocation, fields: Row, old: ?json.Value) !json.Value {
        var row = fields;
        var current = old;
        if (row.name) |name| if (metadata.namesake(c.entries, "name", name, current) != null) {
            if (!inv.on("force")) return ctx.fail("label {s} already exists", .{name});
            current = try metadata.find(ctx, c.entries, "label", "name", name, true);
            row.name = null;
        };
        if (current) |item| {
            if (row.is_archived == null) row.is_archived = shape.on(item, "is_archived");
            return c.client.sendValue(.PATCH, try c.itemPath(ctx, item), row);
        }
        if (row.color == null) row.color = @import("../cmd/label.zig").randomColor(ctx);
        return c.client.sendValue(.POST, c.path, row);
    }
};

fn write(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const edit = eql(u8, inv.path(), "label edit");
    var row = Row{ .name = if (edit) inv.get("name") else inv.arg(0), .color = inv.get("color"), .description = inv.get("description"), .exclusive = code.switched(inv, "exclusive"), .is_archived = code.switched(inv, "archived") };
    if (edit and row.name == null and row.color == null and row.description == null and row.exclusive == null and row.is_archived == null) {
        if (!ctx.interactive()) return common.usage(ctx, "specify a label field to edit", .{});
        row.name = try ctx.prompt("New label name");
    }
    try row.validate(ctx);
    var c = try Catalog.load(ctx, inv);
    const old = if (edit) try metadata.find(ctx, c.entries, "label", "name", inv.arg(0).?, inv.on("by-name")) else null;
    return p.one(try c.apply(ctx, inv, row, old), shapes.label_fields);
}

fn remove(ctx: *Ctx, inv: *const Invocation) !u8 {
    var c = try Catalog.load(ctx, inv);
    const paths = try ctx.alloc.alloc([]const u8, inv.positionals.len);
    for (inv.positionals, paths) |name, *path| path.* = try c.itemPath(ctx, try metadata.find(ctx, c.entries, "label", "name", name, inv.on("by-name")));
    try code.requireDistinct(ctx, "label", paths);
    try common.confirm(ctx, inv, "Delete {d} label(s) from {s}?", .{ paths.len, c.path });
    for (paths) |path| _ = try c.client.call(.DELETE, path, .{});
    return 0;
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \r\n\t");
}

fn flags(field: []const u8) ?struct { exclusive: bool, archived: bool } {
    var it = std.mem.splitScalar(u8, field, ',');
    var exclusive = false;
    var archived = false;
    while (it.next()) |s| {
        if (eql(u8, trim(s), "exclusive")) exclusive = true else if (eql(u8, trim(s), "archived")) archived = true else return null;
    }
    return .{ .exclusive = exclusive, .archived = archived };
}

fn parse(ctx: *Ctx, raw: []const u8) !?Row {
    const line = trim(raw);
    if (line.len == 0 or (line[0] == '#' and (line.len == 1 or std.mem.indexOfScalar(u8, "# \t", line[1]) != null))) return null;
    const stop = std.mem.indexOfScalar(u8, line, ';') orelse line.len;
    var words = std.mem.tokenizeAny(u8, line[0..stop], " \t");
    const color = words.next() orelse return error.InvalidRow;
    var names: std.ArrayList([]const u8) = .empty;
    while (words.next()) |word| try names.append(ctx.alloc, word);
    if (names.items.len == 0) return error.InvalidRow;
    var row = Row{ .color = color, .name = try std.mem.join(ctx.alloc, " ", names.items), .exclusive = false, .is_archived = false, .description = "" };
    if (stop < line.len) {
        var description = line[stop + 1 ..];
        const last = std.mem.lastIndexOfScalar(u8, description, ';');
        if (flags(if (last) |i| description[i + 1 ..] else description)) |bits| {
            row.exclusive = bits.exclusive;
            row.is_archived = bits.archived;
            description = description[0 .. last orelse 0];
        }
        var pieces = std.mem.splitScalar(u8, description, ';');
        while (pieces.next()) |part| if (flags(part) != null) return error.InvalidRow;
        row.description = trim(description);
    }
    try row.validate(ctx);
    return row;
}

fn copy(ctx: *Ctx, inv: *const Invocation) !u8 {
    var rows: std.ArrayList(Row) = .empty;
    var batch = try common.Batch.init(ctx, inv, 0);
    const arg = inv.arg(0).?;
    const clone = eql(u8, inv.path(), "label clone");
    if (!clone) {
        var lines = std.mem.splitScalar(u8, try common.readInput(ctx, arg), '\n');
        var n: usize = 0;
        while (lines.next()) |line| {
            n += 1;
            const row = parse(ctx, line) catch |err| switch (err) {
                error.InvalidRow => return common.usage(ctx, "invalid label row {d}", .{n}),
                else => return err,
            };
            if (row) |v| try rows.append(ctx.alloc, v);
        }
        if (rows.items.len == 0) return common.usage(ctx, "no labels to import", .{});
    }
    var c = try Catalog.load(ctx, inv);
    if (clone) {
        const source = @import("../repo.zig").parseSpec(arg) orelse return common.usage(ctx, "expected owner/repo", .{});
        if (source.host != null or eql(u8, source.name, "..") or eql(u8, source.owner, "..")) return common.usage(ctx, "clone labels from owner/repo on the same host", .{});
        const path = try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/{s}/labels", .{ try api.escape(ctx.alloc, source.owner), try api.escape(ctx.alloc, source.name) });
        if (std.ascii.eqlIgnoreCase(path, c.path)) return common.usage(ctx, "choose a different source repository", .{});
        for (try c.client.listValues(path, std.math.maxInt(u32), null)) |item| {
            var row = Row.from(item);
            try row.validate(ctx);
            try rows.append(ctx.alloc, row);
        }
    }
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (rows.items) |row| if ((try seen.getOrPut(ctx.alloc, try std.ascii.allocLowerString(ctx.alloc, row.name.?))).found_existing) return common.usage(ctx, "duplicate label {s}", .{row.name.?});
    batch.selected = rows.items.len;
    for (rows.items) |row| try batch.add(row.name.?, c.apply(ctx, inv, row, null));
    _ = try batch.printer.list(batch.results.items, shapes.label_fields, &.{ "id", "name", "color" });
    return batch.failed orelse 0;
}

fn save(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const c = try Catalog.load(ctx, inv);
    var buf: std.Io.Writer.Allocating = .init(ctx.alloc);
    const saved = ctx.out;
    ctx.out = &buf.writer;
    defer ctx.out = saved;
    if (p.out != null) {
        _ = try p.list(c.entries, shapes.label_fields, &.{});
    } else for (c.entries) |item| {
        const original = Row.from(item);
        var row = original;
        try row.validate(ctx);
        const start = buf.written().len;
        const x = row.exclusive.?;
        const a = row.is_archived.?;
        try ctx.out.print("#{s} {s}", .{ row.color.?, row.name.? });
        if (row.description.?.len > 0 or x or a) try ctx.out.print(" ;{s}", .{row.description.?});
        if (x or a) try ctx.out.writeAll(if (x and a) " ;exclusive,archived" else if (x) " ;exclusive" else " ;archived");
        const line = buf.written()[start..];
        const back = parse(ctx, line) catch null;
        if (std.mem.indexOfAny(u8, line, "\r\n") != null or back == null or !eql(u8, back.?.name.?, original.name.?) or !eql(u8, back.?.description.?, original.description.?) or back.?.exclusive != x or back.?.is_archived != a) return ctx.fail("use --json to preserve this label's text", .{});
        try ctx.out.writeByte('\n');
    }
    if (inv.get("output")) |dest| if (!eql(u8, dest, "-")) {
        const path = try common.inCwd(ctx, dest);
        std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = buf.written(), .flags = .{ .exclusive = true } }) catch |err| return ctx.fail("cannot write {s}: {t}", .{ path, err });
        return 0;
    };
    try saved.writeAll(buf.written());
    return 0;
}
