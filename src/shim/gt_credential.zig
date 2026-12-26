const std = @import("std");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const target = @import("gt_target.zig");
const common = @import("gt_common.zig");
const surface = @import("surface.zig");
const eql = std.mem.eql;
const same = std.ascii.eqlIgnoreCase;

const Request = struct {
    protocol: ?[]const u8 = null,
    host: ?[]const u8 = null,
    username: ?[]const u8 = null,
    path: ?[]const u8 = null,
    url: ?[]const u8 = null,

    fn from(ctx: *Ctx, data: []const u8) !Request {
        var r: Request = .{};
        var lines = std.mem.splitScalar(u8, data, '\n');
        while (lines.next()) |raw| {
            if (lines.index orelse data.len > 65536) return error.InvalidRequest;
            const line = if (std.mem.endsWith(u8, raw, "\r")) raw[0 .. raw.len - 1] else raw;
            if (line.len == 0) break;
            if (unsafe(line)) return error.InvalidRequest;
            const i = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidRequest;
            inline for (@typeInfo(Request).@"struct".field_names) |field| if (eql(u8, field, line[0..i])) {
                if (@field(r, field) != null) return error.InvalidRequest;
                @field(r, field) = line[i + 1 ..];
            };
        }
        if (r.url) |url| {
            const uri = std.Uri.parse(url) catch return error.InvalidRequest;
            if (uri.password != null or uri.query != null or uri.fragment != null or uri.host == null) return error.InvalidRequest;
            const tail = url[(std.mem.indexOf(u8, url, "://") orelse return error.InvalidRequest) + 3 ..];
            const end = std.mem.indexOfScalar(u8, tail, '/') orelse tail.len;
            const host = tail[if (std.mem.lastIndexOfScalar(u8, tail[0..end], '@')) |i| i + 1 else 0..end];
            try combine(&r.protocol, uri.scheme);
            try combine(&r.host, host);
            try combine(&r.path, if (end < tail.len) tail[end + 1 ..] else "");
            if (uri.user) |u| try combine(&r.username, try u.toRawMaybeAlloc(ctx.alloc));
        }
        if (unsafe(r.username orelse "")) return error.InvalidRequest;
        if (r.path) |path| {
            var segments = std.mem.splitScalar(u8, path, '/');
            while (segments.next()) |part| {
                const s = std.Uri.percentDecodeInPlace(try ctx.alloc.dupe(u8, part));
                if (eql(u8, s, ".") or eql(u8, s, "..") or unsafe(s) or std.mem.indexOfAny(u8, s, "/\\%") != null) return error.InvalidRequest;
            }
        }
        return r;
    }

    fn combine(field: *?[]const u8, value: []const u8) !void {
        if (field.*) |old| if (!eql(u8, old, value)) return error.InvalidRequest;
        field.* = value;
    }
};

fn unsafe(s: []const u8) bool {
    return std.mem.indexOfAny(u8, s, "\x00\r\n") != null;
}

pub fn run(ctx: *Ctx, inv: *const surface.Invocation) !u8 {
    const op = inv.arg(0).?;
    if (!surface.contains(&.{ "get", "store", "erase" }, op)) return common.usage(ctx, "expected get, store or erase", .{});
    const r = Request.from(ctx, try ctx.readStdin()) catch |err| switch (err) {
        error.InvalidRequest => return common.usage(ctx, "invalid Git credential request", .{}),
        else => return err,
    };
    if (!eql(u8, op, "get")) return 0;
    const scheme = r.protocol orelse return 0;
    if (!surface.contains(&.{ "http", "https" }, scheme)) return 0;
    const name = r.host orelse "";
    if (!target.segment(name) or std.mem.indexOfScalar(u8, name, '@') != null) return common.usage(ctx, "invalid Git host", .{});
    const requested = config.Host{ .scheme = scheme, .name = name };
    if (inv.get("host")) |h| if (!try target.names(ctx, requested, h)) return 0;
    const username = inv.get("user") orelse ctx.getenv("GITEA_CLI_USER") orelse r.username;
    if (r.username) |u| if (!same(u, username.?)) return 0;
    const url = try requested.webBase(ctx.alloc);
    const h: config.Host = if (ctx.getenv("GITEA_TOKEN")) |token| blk: {
        const host = target.environmentInstance(ctx) orelse return 0;
        if (!try target.names(ctx, try target.parseInstance(ctx, host), url)) return 0;
        var client = try @import("../api.zig").Client.init(ctx, .{ .name = name, .scheme = scheme, .token = token });
        const actual = try target.me(ctx, &client);
        if (username) |u| if (!same(u, actual)) return 0;
        break :blk client.host;
    } else blk: {
        const cfg = try config.load(ctx);
        const account = try target.account(ctx, cfg, url, username) orelse return 0;
        break :blk try @import("../oauth.zig").refreshIfDue(ctx, try target.withToken(ctx, cfg, account));
    };
    const user = h.user orelse return 0;
    const secret = h.token orelse return 0;
    if (unsafe(user) or unsafe(secret)) return error.AuthRequired;
    try ctx.out.print("username={s}\npassword={s}\n\n", .{ user, secret });
    return 0;
}
