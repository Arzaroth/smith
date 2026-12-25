//! Which server and account a gt command is for, in gt's order.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const surface = @import("surface.zig");
const Invocation = surface.Invocation;

/// The instance the arguments or gt's environment variables name.
pub fn instance(ctx: *Ctx, inv: *const Invocation) ?[]const u8 {
    return inv.get("host") orelse environmentInstance(ctx);
}

pub fn environmentInstance(ctx: *Ctx) ?[]const u8 {
    if (ctx.getenv("GITEA_CLI_HOST") orelse ctx.getenv("GITEA_INSTANCE_URL")) |url| return url;
    const job = std.mem.eql(u8, ctx.getenv("GITEA_ACTIONS") orelse "", "true") and ctx.getenv("GITEA_TOKEN") != null;
    return if (job) ctx.getenv("GITEA_SERVER_URL") orelse ctx.getenv("GITHUB_SERVER_URL") else null;
}

/// Whether `url`, with or without a scheme, names this server.
pub fn names(ctx: *Ctx, h: config.Host, url: []const u8) !bool {
    const bare = std.mem.trimEnd(u8, url, "/");
    if (std.mem.indexOf(u8, bare, "://") == null) return std.ascii.eqlIgnoreCase(h.name, bare);
    return std.ascii.eqlIgnoreCase(try h.webBase(ctx.alloc), bare);
}

/// The login a command uses, its token included; null when there is none.
/// `GITEA_TOKEN` replaces the logins, but only on the instance the environment
/// names: elsewhere, going on with a login could act as someone else.
pub fn login(ctx: *Ctx, inv: *const Invocation) !?config.Host {
    const cfg = try config.load(ctx);
    const url = instance(ctx, inv) orelse blk: {
        const h = cfg.defaultHost(ctx) orelse return null;
        break :blk try h.webBase(ctx.alloc);
    };
    const user = inv.get("user") orelse ctx.getenv("GITEA_CLI_USER");
    if (ctx.getenv("GITEA_TOKEN")) |token| {
        if (environmentInstance(ctx)) |theirs| {
            const h = try parseInstance(ctx, theirs);
            if (try names(ctx, h, url)) {
                if (user != null) return ctx.fail("smith cannot check whose GITEA_TOKEN is; leave out --user and GITEA_CLI_USER, or unset it", .{});
                return .{ .name = h.name, .scheme = h.scheme, .token = token };
            }
        }
        try ctx.err.writeAll("GITEA_TOKEN requires GITEA_CLI_HOST or GITEA_INSTANCE_URL naming the server this command is for\n");
        return error.AuthRequired;
    }
    const h = try account(ctx, cfg, url, user) orelse return null;
    const ready = try withToken(ctx, cfg, h);
    return if (ready.token == null) null else ready;
}

pub fn parseInstance(ctx: *Ctx, url: []const u8) !config.Host {
    const bare = std.mem.trimEnd(u8, url, "/");
    const at = std.mem.indexOf(u8, bare, "://") orelse return .{ .name = bare };
    const scheme = bare[0..at];
    if (!std.mem.eql(u8, scheme, "https") and !std.mem.eql(u8, scheme, "http")) return ctx.fail("expected an http(s) URL, got {s}", .{url});
    return .{ .name = bare[at + 3 ..], .scheme = scheme };
}

pub fn requireLogin(ctx: *Ctx, inv: *const Invocation) !config.Host {
    if (try login(ctx, inv)) |h| return h;
    try ctx.err.print("not logged in{s}{s}; run `smith auth login`\n", .{ if (instance(ctx, inv) != null) " to " else "", instance(ctx, inv) orelse "" });
    return error.AuthRequired;
}

/// The account on the server at `url`: `user`'s, else the active one.
pub fn account(ctx: *Ctx, cfg: config.Config, url: []const u8, user: ?[]const u8) !?config.Host {
    var first: ?config.Host = null;
    for (cfg.hosts) |h| {
        if (!try names(ctx, h, url)) continue;
        if (user) |u| {
            if (std.ascii.eqlIgnoreCase(h.user orelse "", u)) return h;
            continue;
        }
        if (h.active) return h;
        if (first == null) first = h;
    }
    return first;
}

/// smith's own token variables stand in for the active account only.
pub fn withToken(ctx: *Ctx, cfg: config.Config, stored: config.Host) !config.Host {
    return if (stored.active) config.withEnv(ctx, cfg, stored) else config.withSecrets(ctx, stored);
}
