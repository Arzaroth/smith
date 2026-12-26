//! What gt's account and organization commands share: plain arguments, the
//! answer to a write, and questions that want more than a yes.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const repo = @import("../repo.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

pub const login_flags = [_][]const u8{ "host", "user" };
/// Of a command that answers with one object and acts on no repository.
pub const item_flags = output.flags ++ login_flags;
pub const delete_flags = login_flags ++ [_][]const u8{"yes"};

/// Every argument, none of them blank; the last of `what` names the rest.
pub fn named(ctx: *Ctx, inv: *const Invocation, what: []const []const u8) !void {
    for (inv.positionals, 0..) |arg, i| if (blank(arg)) return common.usage(ctx, "the {s} cannot be empty", .{what[@min(i, what.len - 1)]});
}

pub fn blank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\r\n").len == 0;
}

/// `7` or `#7`.
pub fn number(ctx: *Ctx, raw: []const u8) !u64 {
    const n = std.fmt.parseInt(u64, if (std.mem.startsWith(u8, raw, "#")) raw[1..] else raw, 10) catch 0;
    return if (n > 0 and n <= std.math.maxInt(i64)) n else common.usage(ctx, "invalid resource number \"{s}\"", .{raw});
}

/// A value the command cannot do without, asked for on a terminal.
pub fn required(ctx: *Ctx, given: ?[]const u8, comptime how: []const u8, comptime label: []const u8) ![]const u8 {
    if (given) |v| if (!blank(v)) return v;
    if (!ctx.interactive()) return common.usage(ctx, "a value is missing: pass " ++ how, .{});
    const answer = try ctx.prompt(label ++ ": ");
    return if (blank(answer)) common.usage(ctx, "a value is missing: pass " ++ how, .{}) else answer;
}

/// A page of the web interface, its segments escaped.
pub fn page(ctx: *Ctx, client: *const api.Client, segments: []const []const u8) ![]const u8 {
    var url: std.ArrayList(u8) = .empty;
    try url.appendSlice(ctx.alloc, try client.host.webBase(ctx.alloc));
    for (segments) |s| try url.print(ctx.alloc, "/{s}", .{try api.escape(ctx.alloc, s)});
    return url.items;
}

/// Prints what a command made: its JSON, or its URL.
pub fn created(p: *const common.Printer, item: json.Value, fields: []const Field, url: []const u8) !u8 {
    if (p.out != null) return p.one(item, fields);
    try p.ctx.out.print("{s}\n", .{url});
    return 0;
}

/// Prints what a command changed, only as machine output.
pub fn changed(p: *const common.Printer, item: json.Value, fields: []const Field) !u8 {
    return if (p.out != null) p.one(item, fields) else 0;
}

/// The flag's value unless it is empty: a new item has nothing to clear.
pub fn filled(inv: *const Invocation, name: []const u8) ?[]const u8 {
    const v = inv.get(name) orelse return null;
    return if (v.len > 0) v else null;
}

/// Whether the server has what `path` names; other failures are reported.
pub fn exists(client: *api.Client, path: []const u8) !bool {
    const r = try client.raw(.GET, path, .{});
    if (r.status == 404) return false;
    if (!r.ok()) return client.failStatus(.GET, path, r);
    return true;
}

/// Asks for `word` to be typed before something is lost for good.
pub fn confirmTyped(ctx: *Ctx, inv: *const Invocation, word: []const u8, comptime question: []const u8, args: anytype) !void {
    if (inv.on("yes") or ctx.dry_run != null or !ctx.interactive()) return common.confirm(ctx, inv, question, args);
    const answer = try ctx.prompt(try std.fmt.allocPrint(ctx.alloc, question ++ " Type {s} to confirm: ", args ++ .{word}));
    if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, answer, " "), word)) return error.Canceled;
}

pub fn joined(ctx: *Ctx, names: []const []const u8) ![]const u8 {
    if (names.len < 2) return std.mem.join(ctx.alloc, "", names);
    return std.fmt.allocPrint(ctx.alloc, "{s} and {s}", .{ try std.mem.join(ctx.alloc, ", ", names[0 .. names.len - 1]), names[names.len - 1] });
}

/// Where a command acts that takes a repository only when one is named.
pub const Scope = struct { client: api.Client, repo: ?repo.Repo };

pub fn scope(ctx: *Ctx, inv: *const Invocation, needed: bool) !Scope {
    if (!needed and !inv.given("remote") and !repositoryNamed(ctx, inv)) return .{ .client = try target.server(ctx, inv), .repo = null };
    const t = try target.repository(ctx, inv, null);
    return .{ .client = t.client, .repo = t.repo };
}

pub fn repositoryNamed(ctx: *Ctx, inv: *const Invocation) bool {
    if (inv.native != null) return inv.given("repo");
    const env = ctx.getenv("GITEA_CLI_REPO") orelse return inv.given("repo");
    return inv.given("repo") or env.len > 0;
}

/// Nanoseconds of a duration as Go writes them, such as `1h25m` or `1.5s`.
pub fn nanoseconds(text: []const u8) ?i64 {
    const signed = text.len > 0 and (text[0] == '-' or text[0] == '+');
    var rest = if (signed) text[1..] else text;
    if (std.mem.eql(u8, rest, "0")) return 0;
    if (rest.len == 0) return null;
    var total: f64 = 0;
    while (rest.len > 0) {
        const digits = std.mem.indexOfNone(u8, rest, "0123456789.") orelse return null;
        if (digits == 0) return null;
        const n = std.fmt.parseFloat(f64, rest[0..digits]) catch return null;
        rest = rest[digits..];
        const units = [_]struct { []const u8, f64 }{ .{ "ns", 1 }, .{ "us", 1e3 }, .{ "µs", 1e3 }, .{ "ms", 1e6 }, .{ "s", 1e9 }, .{ "m", 60e9 }, .{ "h", 3600e9 } };
        total += for (units) |u| {
            if (std.mem.startsWith(u8, rest, u[0])) {
                rest = rest[u[0].len..];
                break n * u[1];
            }
        } else return null;
    }
    if (total > 9e18) return null;
    const whole: i64 = @round(total);
    return if (text[0] == '-') -whole else whole;
}

test nanoseconds {
    try std.testing.expectEqual(5100 * std.time.ns_per_s, nanoseconds("1h25m").?);
    try std.testing.expectEqual(1500 * std.time.ns_per_ms, nanoseconds("1.5s").?);
    try std.testing.expectEqual(-std.time.ns_per_min, nanoseconds("-1m").?);
    try std.testing.expectEqual(0, nanoseconds("0").?);
    for ([_][]const u8{ "", "-", "5", "1d", "h", "1h5", "1.2.3s" }) |s| try std.testing.expectEqual(null, nanoseconds(s));
}
