//! smith answering as `fj`, forgejo-cli, from smith's own logins. Its text
//! is the only output it has, so what it prints to a pipe is matched.
const std = @import("std");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const types = @import("../types.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const recorded: surface.Surface = @import("fj.zon");

pub const tool: Tool = Tool.validate(.{
    .name = "fj",
    .title = "forgejo-cli",
    .grammar = .{
        .surface = &recorded,
        .dialect = .clap,
        .globals = &.{
            .{ .long = "host", .short = 'H', .kind = .value },
            .{ .long = "cwd", .short = 'C', .kind = .value },
            .{ .long = "style", .kind = .value },
        },
        .everywhere = &.{ "host", "cwd", "style" },
    },
    // fj has one code for every failure, a missing login included.
    .exit = .{ .usage = 2, .auth = 1, .no_command = 2 },
    .answers = &.{
        .{ .path = "version", .takes = &.{ "host", "verbose" }, .run = version },
        .{ .path = "whoami", .takes = &.{ "host", "remote" }, .run = whoami },
        .{ .path = "auth list", .takes = &.{"host"}, .run = authList },
    },
});

fn version(ctx: *Ctx, inv: *const Invocation) !u8 {
    try ctx.out.print("fj v{s}\n", .{recorded.version});
    if (inv.given("verbose")) try ctx.out.print("answered by smith {s}\n", .{app.version});
    return 0;
}

fn whoami(ctx: *Ctx, inv: *const Invocation) !u8 {
    const h = try server(ctx, inv);
    var client = try api.Client.init(ctx, h);
    if (client.host.token == null) return ctx.fail("not signed in to {s}; run `smith auth login --hostname {s}`", .{ h.name, h.name });
    const user = try api.decode(types.User, ctx, try client.getValue("/user"));
    try ctx.out.print("currently signed into {s}@{s}\n", .{ user.login, h.name });
    return 0;
}

fn authList(ctx: *Ctx, _: *const Invocation) !u8 {
    const cfg = try config.load(ctx);
    if (cfg.hosts.len == 0) try ctx.out.writeAll("No logins.\n");
    for (cfg.hosts, 0..) |h, i| {
        const seen = for (cfg.hosts[0..i]) |before| {
            if (std.ascii.eqlIgnoreCase(before.name, h.name)) break true;
        } else false;
        if (!seen) try ctx.out.print("{s}\n", .{h.name});
    }
    return 0;
}

/// The server a command talks to, in fj's order: `--remote`, `--host`, then
/// the clone's remote (the only one, or the one its branch tracks), then
/// `FJ_FALLBACK_HOST`. smith's default server is not used: fj has none.
fn server(ctx: *Ctx, inv: *const Invocation) !config.Host {
    const cfg = try config.load(ctx);
    if (inv.get("remote")) |name| {
        for (try git.remotes(ctx)) |r| if (std.mem.eql(u8, r.name, name)) if (r.parse()) |u| return known(ctx, cfg, u.host, u.scheme);
        return ctx.fail("no remote named {s} points at a server", .{name});
    }
    if (inv.get("host")) |url| return fromUrl(ctx, cfg, url);
    if (try trackedRemote(ctx)) |r| if (r.parse()) |u| return known(ctx, cfg, u.host, u.scheme);
    if (ctx.getenv("FJ_FALLBACK_HOST")) |url| return fromUrl(ctx, cfg, url);
    return ctx.fail("could not find host, try specifying with --host", .{});
}

fn fromUrl(ctx: *Ctx, cfg: config.Config, url: []const u8) !config.Host {
    const bare = std.mem.trimEnd(u8, url, "/");
    const at = std.mem.indexOf(u8, bare, "://") orelse return known(ctx, cfg, bare, "https");
    return known(ctx, cfg, bare[at + 3 ..], bare[0..at]);
}

fn known(ctx: *Ctx, cfg: config.Config, name: []const u8, scheme: []const u8) !config.Host {
    return config.withEnv(ctx, cfg, cfg.find(name) orelse .{ .name = name, .scheme = scheme });
}

fn trackedRemote(ctx: *Ctx) !?git.Remote {
    const remotes = try git.remotes(ctx);
    if (remotes.len == 1) return remotes[0];
    const branch = try git.currentBranch(ctx) orelse return null;
    const key = try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch});
    const name = std.mem.trim(u8, try git.capture(ctx, &.{ "config", "--get", key }) orelse return null, " \r\n");
    for (remotes) |r| if (std.mem.eql(u8, r.name, name)) return r;
    return null;
}
