//! What fj's commands share: which server and repository, and references.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const config = @import("../config.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const surface = @import("surface.zig");
const Invocation = surface.Invocation;

pub fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

const Named = struct { owner: []const u8, name: []const u8 };

/// Where a command acts. fj has no default server: smith's is never used.
pub const Place = struct {
    host: config.Host,
    owner: ?[]const u8 = null,
    name: ?[]const u8 = null,
    /// The git remote it came from.
    remote: ?[]const u8 = null,
};

/// The server a command is for, and the repository when one is known. A server
/// named by `arg` (`[HOST/]OWNER/REPO`) wins, then `--host`, then the clone's
/// remote, then `FJ_FALLBACK_HOST`; `--remote` picks the remote, which is
/// otherwise the only one, the one the branch tracks, or one on `--host`.
pub fn place(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !Place {
    const cfg = try config.load(ctx);
    if (arg) |raw| try checkPath(ctx, raw);
    const spec: ?repo.Spec = if (arg) |a| repo.parseSpec(a) orelse return usage(ctx, "invalid repository \"{s}\": use [HOST/]OWNER/NAME", .{a}) else null;
    if (spec) |s| if (s.host) |h| return .{ .host = try exact(ctx, cfg, h, if (std.mem.startsWith(u8, arg.?, "http://")) "http" else "https"), .owner = s.owner, .name = s.name };
    const host: ?config.Host = if (inv.get("host")) |url| try fromUrl(ctx, cfg, url) else null;
    const wanted = inv.get("remote");
    const remote = try chooseRemote(ctx, cfg, wanted, host);
    if (wanted != null and remote == null) return ctx.fail("no remote named {s} points at a repository", .{wanted.?});
    const url: ?git.RemoteUrl = if (remote) |r| r.parse() else null;
    if (remote) |r| try checkPath(ctx, if (git.parseRemoteUrl(r.url) != null) r.url else r.configured orelse r.url);
    const remote_host: ?config.Host = if (url) |u| (if (u.ssh) try known(ctx, cfg, u.host, "https") else try exact(ctx, cfg, u.host, u.scheme)) else null;
    const remote_name: ?[]const u8 = if (remote) |r| r.name else null;
    if (spec) |s| {
        const at = host orelse remote_host orelse try fallback(ctx, cfg) orelse return ctx.fail("could not find host, try specifying with --host", .{});
        return .{ .host = at, .owner = s.owner, .name = s.name, .remote = remote_name };
    }
    if (remote_host) |rh| if (wanted != null or host == null or std.ascii.eqlIgnoreCase(rh.name, host.?.name))
        return .{ .host = rh, .owner = url.?.owner, .name = url.?.repo, .remote = remote_name };
    const at = host orelse try fallback(ctx, cfg) orelse return ctx.fail("could not find host, try specifying with --host", .{});
    return .{ .host = at };
}

fn chooseRemote(ctx: *Ctx, cfg: config.Config, wanted: ?[]const u8, host: ?config.Host) !?git.Remote {
    const remotes = try git.remotes(ctx);
    if (wanted) |name| {
        for (remotes) |r| if (std.mem.eql(u8, r.name, name) and r.parse() != null) return r;
        return null;
    }
    if (remotes.len == 1) return if (remotes[0].parse() != null) remotes[0] else null;
    if (try git.currentBranch(ctx)) |branch| {
        const key = try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch});
        if (try git.capture(ctx, &.{ "config", "--get", key })) |out| {
            const name = std.mem.trim(u8, out, " \r\n");
            for (remotes) |r| {
                if (!std.mem.eql(u8, r.name, name)) continue;
                const u = r.parse() orelse continue;
                if (host == null or std.ascii.eqlIgnoreCase((try known(ctx, cfg, u.host, u.scheme)).name, host.?.name)) return r;
            }
        }
    }
    const h = host orelse return null;
    for (remotes) |r| {
        const u = r.parse() orelse continue;
        if (std.ascii.eqlIgnoreCase((try known(ctx, cfg, u.host, u.scheme)).name, h.name)) return r;
    }
    return null;
}

fn fallback(ctx: *Ctx, cfg: config.Config) !?config.Host {
    return if (ctx.getenv("FJ_FALLBACK_HOST")) |url| try fromUrl(ctx, cfg, url) else null;
}

fn fromUrl(ctx: *Ctx, cfg: config.Config, url: []const u8) !config.Host {
    const bare = std.mem.trimEnd(u8, url, "/");
    const at = std.mem.indexOf(u8, bare, "://") orelse return exact(ctx, cfg, bare, "https");
    return exact(ctx, cfg, bare[at + 3 ..], bare[0..at]);
}

fn checkPath(ctx: *Ctx, raw: []const u8) !void {
    const start = std.mem.indexOf(u8, raw, "://") orelse return;
    const rest = std.mem.trimEnd(u8, raw[start + 3 ..], "/");
    if (std.mem.countScalar(u8, rest, '/') != 2 or std.mem.indexOfAny(u8, rest, "?#") != null)
        return usage(ctx, "expected a repository URL ending in /OWNER/NAME at the server root", .{});
}

fn exact(ctx: *Ctx, cfg: config.Config, name: []const u8, scheme: []const u8) !config.Host {
    var first: ?config.Host = null;
    for (cfg.hosts) |host| {
        if (!std.ascii.eqlIgnoreCase(host.name, name)) continue;
        if (first == null or host.active) first = host;
        if (host.active) break;
    }
    return config.withEnv(ctx, cfg, first orelse .{ .name = name, .scheme = scheme });
}

fn known(ctx: *Ctx, cfg: config.Config, name: []const u8, scheme: []const u8) !config.Host {
    return config.withEnv(ctx, cfg, cfg.find(name) orelse .{ .name = name, .scheme = scheme });
}

/// A client for a command that needs no repository.
pub fn server(ctx: *Ctx, inv: *const Invocation) !api.Client {
    if (inv.native != null) return api.Client.init(ctx, try repo.hostFor(ctx, try config.load(ctx), null));
    return api.Client.init(ctx, (try place(ctx, inv, null)).host);
}

pub const Target = struct { client: api.Client, repo: repo.Repo };

/// A client and the repository, which must be known.
pub fn repository(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !Target {
    if (inv.native != null) {
        const t = try @import("gt_target.zig").repository(ctx, inv, arg);
        return .{ .repo = t.repo, .client = t.client };
    }
    const p = try place(ctx, inv, arg);
    const owner = p.owner orelse return ctx.fail("couldn't get repo name, please specify", .{});
    const client = try api.Client.init(ctx, p.host);
    return .{ .client = client, .repo = .{ .host = client.host, .owner = owner, .name = p.name.?, .remote = p.remote } };
}

pub const Issue = struct { client: api.Client, repo: repo.Repo, number: u64 };

/// `[[HOST/]OWNER/NAME#]<number>`, for issues and pull requests.
pub fn issue(ctx: *Ctx, inv: *const Invocation, arg: []const u8) !Issue {
    const hash = std.mem.lastIndexOfScalar(u8, arg, '#');
    const number = std.fmt.parseInt(u64, if (hash) |h| arg[h + 1 ..] else arg, 10) catch return usage(ctx, "invalid issue \"{s}\": use [OWNER/NAME#]NUMBER", .{arg});
    const t = try repository(ctx, inv, if (hash) |h| (if (h > 0) arg[0..h] else null) else null);
    return .{ .client = t.client, .repo = t.repo, .number = number };
}
