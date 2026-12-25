//! What gt's commands share: flags, output, references to issues.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const output = @import("output.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

pub const page_flags = output.flags ++ [_][]const u8{ "limit", "page", "host", "user" };
pub const repo_flags = [_][]const u8{ "repo", "remote" };
pub const in_repo = page_flags ++ repo_flags;
pub const view_flags = output.flags ++ repo_flags ++ [_][]const u8{ "host", "user", "web" };

pub fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

/// The flag's value when it is one of `allowed`; the first of them when absent.
pub fn choice(ctx: *Ctx, inv: *const Invocation, name: []const u8, allowed: []const []const u8) ![]const u8 {
    const v = inv.get(name) orelse return allowed[0];
    if (surface.contains(allowed, v)) return v;
    return usage(ctx, "--{s} takes {s}, not \"{s}\"", .{ name, try std.mem.join(ctx.alloc, ", ", allowed), v });
}

/// Every value of a flag that repeats or lists with commas.
pub fn listed(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, name)) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const one = std.mem.trim(u8, part, " ");
            if (one.len > 0) try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

pub const Query = struct {
    ctx: *Ctx,
    path: std.ArrayList(u8) = .empty,

    pub fn init(ctx: *Ctx, comptime fmt: []const u8, args: anytype) !Query {
        var q: Query = .{ .ctx = ctx };
        try q.path.print(ctx.alloc, fmt, args);
        return q;
    }

    pub fn add(q: *Query, name: []const u8, value: ?[]const u8) !void {
        const v = value orelse return;
        const sep: u8 = if (std.mem.indexOfScalar(u8, q.path.items, '?') == null) '?' else '&';
        try q.path.print(q.ctx.alloc, "{c}{s}={s}", .{ sep, name, try api.escape(q.ctx.alloc, v) });
    }
};

/// What a command prints; made before any request, so a bad field or page
/// number costs none.
pub const Printer = struct {
    ctx: *Ctx,
    out: ?output.Output,
    limit: u32,
    page: u32,

    pub fn init(ctx: *Ctx, inv: *const Invocation) !Printer {
        return .{
            .ctx = ctx,
            .out = try output.wanted(ctx, inv),
            .limit = try number(ctx, inv, "limit", 30, 1000),
            .page = try number(ctx, inv, "page", 1, 1_000_000),
        };
    }

    fn number(ctx: *Ctx, inv: *const Invocation, name: []const u8, default: u32, max: u32) !u32 {
        const text = inv.get(name) orelse return default;
        const n = std.fmt.parseInt(u32, text, 10) catch 0;
        if (n < 1 or n > max) return usage(ctx, "--{s} takes a number from 1 to {d}, not \"{s}\"", .{ name, max, text });
        return n;
    }

    pub fn wants(p: *const Printer, field: []const u8) bool {
        return if (p.out) |*o| o.wants(field) else false;
    }

    pub fn wantsReviews(p: *const Printer) bool {
        return p.wants("reviews") or p.wants("reviewers") or p.wants("reviewer_teams") or p.wants("review_decision");
    }

    /// The page asked for of the items `keep` accepts, or of all without it.
    pub fn fetch(p: *const Printer, client: *api.Client, path: []const u8, keep: anytype) ![]const json.Value {
        const upto = std.math.mul(u32, p.limit, p.page) catch return &.{};
        const found = if (@TypeOf(keep) == @TypeOf(null)) try client.listValues(path, upto, null) else try client.listMatching(path, upto, null, keep);
        return window(p, found);
    }

    pub fn window(p: *const Printer, all: []const json.Value) []const json.Value {
        const start = @min(all.len, @as(usize, p.limit) * (p.page - 1));
        return all[start..@min(all.len, start + p.limit)];
    }

    pub fn list(p: *const Printer, items: []const json.Value, fields: []const Field, columns: []const []const u8) !u8 {
        const alloc = p.ctx.alloc;
        if (p.out) |*o| {
            var built: std.ArrayList(json.ObjectMap) = .empty;
            for (items) |item| try built.append(alloc, try shape.build(alloc, fields, item, o.fields));
            try o.write(p.ctx, built.items, false);
            return 0;
        }
        var table: term.Table = .{};
        for (items) |item| {
            const built = try shape.build(alloc, fields, item, columns);
            var cells: std.ArrayList(term.Cell) = .empty;
            for (columns) |c| try cells.append(alloc, .{ .text = try plain(alloc, built.get(c).?) });
            try table.add(alloc, cells.items);
        }
        try table.write(p.ctx);
        return 0;
    }

    pub fn one(p: *const Printer, item: json.Value, fields: []const Field) !u8 {
        const ctx = p.ctx;
        if (p.out) |*o| {
            try o.write(ctx, &.{try shape.build(ctx.alloc, fields, item, o.fields)}, true);
            return 0;
        }
        const built = try shape.build(ctx.alloc, fields, item, null);
        for (built.keys(), built.values()) |name, v| {
            if (std.mem.eql(u8, name, "body")) continue;
            const text = try plain(ctx.alloc, v);
            if (text.len > 0) try ctx.out.print("{s}:\t{s}\n", .{ name, try term.clean(ctx.alloc, text, false) });
        }
        if (built.get("body")) |body| if (body.string.len > 0) try ctx.out.print("\n{s}\n", .{try term.clean(ctx.alloc, body.string, true)});
        return 0;
    }
};

pub fn plain(alloc: Allocator, v: json.Value) Allocator.Error![]const u8 {
    return switch (v) {
        .null => "",
        .string => |s| s,
        .bool => |b| if (b) "true" else "false",
        .integer => |n| std.fmt.allocPrint(alloc, "{d}", .{n}),
        .array => |list| {
            var parts: std.ArrayList([]const u8) = .empty;
            for (list.items) |item| try parts.append(alloc, try plain(alloc, item));
            return std.mem.join(alloc, ", ", parts.items);
        },
        .object => |o| for ([_][]const u8{ "title", "name", "full_name", "number" }) |key| {
            if (o.get(key)) |named| break plain(alloc, named);
        } else "",
        else => "",
    };
}

/// Prints the page's URL in the browser instead of the answer, for `--web`.
pub fn web(ctx: *Ctx, inv: *const Invocation, url: []const u8) !bool {
    if (!inv.on("web")) return false;
    try ctx.openBrowser(url);
    return true;
}

pub fn person(ctx: *Ctx, client: *api.Client, name: ?[]const u8) !?[]const u8 {
    const n = name orelse return null;
    return if (std.mem.eql(u8, n, "@me")) try target.me(ctx, client) else n;
}

pub const Reference = struct { repo: ?[]const u8 = null, number: u64 };

/// `<number>`, `#<number>` or the URL of an issue or pull request.
pub fn reference(arg: []const u8) ?Reference {
    const bare = if (std.mem.startsWith(u8, arg, "#")) arg[1..] else arg;
    if (std.fmt.parseInt(u64, bare, 10)) |n| return if (n > 0) .{ .number = n } else null else |_| {}
    if (std.mem.indexOf(u8, arg, "://") == null) return null;
    const url = arg[0 .. std.mem.indexOfAny(u8, arg, "?#") orelse arg.len];
    for ([_][]const u8{ "/issues/", "/pulls/" }) |kind| {
        const i = std.mem.lastIndexOf(u8, url, kind) orelse continue;
        const rest = url[i + kind.len ..];
        const n = std.fmt.parseInt(u64, rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len], 10) catch return null;
        return .{ .repo = url[0..i], .number = n };
    }
    return null;
}
