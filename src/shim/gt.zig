//! smith standing in for `gt`, Gitea's CLI: the few commands tools such as
//! T3 Code run, answered from smith's logins in gt's output format. `main`
//! picks this tree over smith's own when the program is called `gt`.
const std = @import("std");
const app = @import("../app.zig");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const api = @import("../api.zig");

/// The gt release whose output is imitated.
const gt_version = "2.0.0";

const host_flag: cli.Flag = .{ .long = "host", .value = "url", .help = "The server's URL" };

pub const root: cli.Command = .{
    .name = "gt",
    .summary = "smith answering as gt, Gitea's CLI, for tools that run it. Use smith itself for anything else.",
    .subs = &.{
        .{ .name = "version", .summary = "Show the version.", .run = version },
        .{
            .name = "auth",
            .summary = "Show smith's logins.",
            .subs = &.{.{
                .name = "status",
                .summary = "List the logins as JSON.",
                .flags = &.{
                    .{ .long = "json", .value = "fields", .help = "Fields to print: host, user, active, verified, error" },
                    .{ .long = "verify", .help = "Check each login with its server" },
                },
                .run = authStatus,
            }},
        },
        .{
            .name = "config",
            .summary = "Read settings.",
            .subs = &.{.{
                .name = "get",
                .summary = "Print default_host, or a server's ssh_host.",
                .usage = "<key>",
                .min_args = 1,
                .max_args = 1,
                .flags = &.{host_flag},
                .run = configGet,
            }},
        },
        .{
            .name = "api",
            .summary = "Make an authenticated request to a server's API.",
            .usage = "<url>",
            .min_args = 1,
            .max_args = 1,
            .flags = &.{
                host_flag,
                .{ .long = "user", .value = "string", .help = "The account to use (default: the active one)" },
                .{ .long = "method", .short = 'X', .value = "string", .help = "HTTP method (default GET)" },
                .{ .long = "input", .value = "file", .help = "Request body; only \"-\", standard input" },
                .{ .long = "include", .short = 'i', .help = "Print the response's status and headers to standard error" },
            },
            .run = request,
        },
    },
};

/// Whether smith was started under gt's name.
pub fn isCalled(program: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.stem(program), "gt");
}

fn version(ctx: *Ctx, _: *const cli.Args) !u8 {
    try ctx.out.print("gt version {s} (smith {s})\n", .{ gt_version, app.version });
    return 0;
}

const Field = enum { host, user, active, verified, @"error" };

fn authStatus(ctx: *Ctx, args: *const cli.Args) !u8 {
    const names = try args.all(ctx.alloc, "json");
    if (names.len == 0) return ctx.fail("pass --json with the fields to print, or run `smith auth status`", .{});
    const fields = try ctx.alloc.alloc(Field, names.len);
    for (names, fields) |name, *f| f.* = std.meta.stringToEnum(Field, name) orelse
        return ctx.fail("unknown field \"{s}\"; expected host, user, active, verified or error", .{name});

    const cfg = try config.load(ctx);
    var json: std.json.Stringify = .{ .writer = ctx.out };
    try json.beginArray();
    for (cfg.hosts) |h| {
        const problem: ?[]const u8 = if (args.has("verify")) try verify(ctx, cfg, h) else null;
        try json.beginObject();
        for (fields) |f| {
            try json.objectField(@tagName(f));
            switch (f) {
                .host => try json.write(try h.webBase(ctx.alloc)),
                .user => try json.write(h.user orelse ""),
                .active => try json.write(h.active),
                .verified => try json.write(if (args.has("verify")) problem == null else null),
                .@"error" => try json.write(problem),
            }
        }
        try json.endObject();
    }
    try json.endArray();
    try ctx.out.writeByte('\n');
    return 0;
}

/// Why a login does not work, or null when it does. As in gt, "cannot
/// reach" opens the message only when the server gave no verdict on it.
fn verify(ctx: *Ctx, cfg: config.Config, stored: config.Host) !?[]const u8 {
    var said: std.Io.Writer.Allocating = .init(ctx.alloc);
    const saved = ctx.err;
    ctx.err = &said.writer;
    defer ctx.err = saved;

    const h = try withToken(ctx, cfg, stored);
    if (h.token == null) return "no token stored; run `smith auth login`";
    var client = api.Client.init(ctx, h) catch |e| switch (e) {
        error.Reported => return std.mem.trim(u8, said.written(), " \n"),
        else => return e,
    };
    const r = client.raw(.GET, "/user", .{}) catch |e| switch (e) {
        error.Reported => {
            const why = std.mem.trim(u8, said.written(), " \n");
            if (std.mem.startsWith(u8, why, "cannot reach")) return why;
            return try std.fmt.allocPrint(ctx.alloc, "cannot reach {s}: {s}", .{ h.name, why });
        },
        else => return e,
    };
    return switch (r.status) {
        200, 403 => null,
        401 => "the token is invalid or expired; run `smith auth login`",
        else => try std.fmt.allocPrint(ctx.alloc, "cannot reach {s}: it answered HTTP {d}", .{ h.name, r.status }),
    };
}

/// Tokens from the environment stand in for the active account only.
fn withToken(ctx: *Ctx, cfg: config.Config, stored: config.Host) !config.Host {
    return if (stored.active) config.withEnv(ctx, cfg, stored) else config.withSecrets(ctx, stored);
}

/// The login on the server at `url`: `user`'s, else the active one.
fn login(ctx: *Ctx, cfg: config.Config, url: []const u8, user: ?[]const u8) !?config.Host {
    var first: ?config.Host = null;
    for (cfg.hosts) |h| {
        if (!std.ascii.eqlIgnoreCase(try h.webBase(ctx.alloc), std.mem.trimEnd(u8, url, "/"))) continue;
        if (user) |u| {
            if (std.ascii.eqlIgnoreCase(h.user orelse "", u)) return h;
            continue;
        }
        if (h.active) return h;
        if (first == null) first = h;
    }
    return first;
}

fn configGet(ctx: *Ctx, args: *const cli.Args) !u8 {
    const key = args.arg(0).?;
    const cfg = try config.load(ctx);
    if (std.mem.eql(u8, key, "default_host")) {
        const h = cfg.defaultHost(ctx) orelse return 1;
        try ctx.out.print("{s}\n", .{try h.webBase(ctx.alloc)});
        return 0;
    }
    if (std.mem.eql(u8, key, "ssh_host")) {
        const url = args.get("host") orelse return ctx.fail("pass --host with the server's URL", .{});
        const h = try login(ctx, cfg, url, null) orelse return 1;
        try ctx.out.print("{s}\n", .{h.ssh_host orelse return 1});
        return 0;
    }
    return ctx.fail("unknown setting \"{s}\"; smith answers default_host and ssh_host", .{key});
}

fn request(ctx: *Ctx, args: *const cli.Args) !u8 {
    const url = args.get("host") orelse return ctx.fail("pass --host with the server's URL", .{});
    const cfg = try config.load(ctx);
    const stored = try login(ctx, cfg, url, args.get("user"));
    const h = if (stored) |s| try withToken(ctx, cfg, s) else null;
    if (h == null or h.?.token == null) {
        try ctx.err.print("not logged in to {s}; run `smith auth login`\n", .{url});
        return error.AuthRequired;
    }

    const endpoint = args.arg(0).?;
    const base = try h.?.apiBase(ctx.alloc);
    if (!std.ascii.startsWithIgnoreCase(endpoint, base) or !std.mem.startsWith(u8, endpoint[base.len..], "/"))
        return ctx.fail("expected a URL under {s}/, got {s}", .{ base, endpoint });

    const name = args.get("method") orelse "GET";
    var upper: [16]u8 = undefined;
    const method = (if (name.len > upper.len) null else std.meta.stringToEnum(std.http.Method, std.ascii.upperString(&upper, name))) orelse
        return ctx.fail("unknown method {s}", .{name});
    const body: ?[]const u8 = if (args.get("input")) |input| blk: {
        if (!std.mem.eql(u8, input, "-")) return ctx.fail("--input only takes \"-\", standard input", .{});
        break :blk try ctx.readStdin();
    } else null;

    var client = try api.Client.init(ctx, h.?);
    const resp = try client.raw(method, endpoint[base.len..], .{ .body = body });
    if (args.has("include")) try ctx.err.writeAll(resp.head);
    try ctx.out.writeAll(resp.body);
    return if (resp.ok()) 0 else 1;
}
