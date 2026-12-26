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
    if (arg) |raw| try checkPath(ctx, raw, true);
    const spec: ?repo.Spec = if (arg) |a| repo.parseSpec(a) orelse return usage(ctx, "invalid repository \"{s}\": use [HOST/]OWNER/NAME", .{a}) else null;
    const wanted = inv.get("remote");
    var host: ?config.Host = if (inv.get("host")) |url| try fromUrl(ctx, cfg, url) else null;
    if (spec) |s| {
        if (!segment(s.owner) or !segment(s.name)) return usage(ctx, "invalid repository name", .{});
        if (s.host) |h| {
            const u = git.parseRemoteUrl(arg.?);
            const selected = if (u != null and std.ascii.eqlIgnoreCase(u.?.host, h))
                try remoteHost(ctx, cfg, u.?)
            else
                try exact(ctx, cfg, h, null);
            if (host) |explicit| if (!sameHost(explicit, selected))
                return usage(ctx, "--host and the repository select different servers", .{});
            host = selected;
            if (wanted == null) return .{ .host = selected, .owner = s.owner, .name = s.name };
        }
    }
    const remote = try chooseRemote(ctx, cfg, wanted, host);
    if (wanted != null and remote == null) return ctx.fail("no remote named {s} points at a repository", .{wanted.?});
    const url: ?git.RemoteUrl = if (remote) |r| r.parse() else null;
    if (remote) |r| try checkPath(ctx, if (git.parseRemoteUrl(r.url) != null) r.url else r.configured orelse r.url, false);
    if (url) |u| if (!segment(u.owner) or !segment(u.repo)) return usage(ctx, "invalid repository in remote", .{});
    const remote_host: ?config.Host = if (url) |u| try remoteHost(ctx, cfg, u) else null;
    if (wanted != null and host != null and remote_host != null and !sameHost(host.?, remote_host.?))
        return usage(ctx, "--remote and the selected host or repository select different servers", .{});
    const remote_name: ?[]const u8 = if (remote) |r| r.name else null;
    if (spec) |s| {
        const at = host orelse remote_host orelse try fallback(ctx, cfg) orelse return ctx.fail("could not find host, try specifying with --host", .{});
        return .{ .host = at, .owner = s.owner, .name = s.name, .remote = remote_name };
    }
    if (remote_host) |rh| if (wanted != null or host == null or sameHost(rh, host.?))
        return .{ .host = host orelse rh, .owner = url.?.owner, .name = url.?.repo, .remote = remote_name };
    const at = host orelse try fallback(ctx, cfg) orelse return ctx.fail("could not find host, try specifying with --host", .{});
    return .{ .host = at };
}

fn sameHost(a: config.Host, b: config.Host) bool {
    return std.ascii.eqlIgnoreCase(a.name, b.name) and std.mem.eql(u8, a.scheme, b.scheme);
}

fn remoteHost(ctx: *Ctx, cfg: config.Config, u: git.RemoteUrl) !config.Host {
    if (u.ssh) return config.withEnv(ctx, cfg, cfg.find(u.host) orelse .{ .name = u.host, .scheme = "https" });
    return exact(ctx, cfg, u.host, u.scheme);
}

fn matchesRemote(cfg: config.Config, u: git.RemoteUrl, host: config.Host) bool {
    if (u.ssh) {
        const name = if (cfg.find(u.host)) |login| login.name else u.host;
        return std.ascii.eqlIgnoreCase(name, host.name);
    }
    return std.ascii.eqlIgnoreCase(u.host, host.name) and std.mem.eql(u8, u.scheme, host.scheme);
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
                if (host == null or matchesRemote(cfg, u, host.?)) return r;
            }
        }
    }
    const h = host orelse return null;
    for (remotes) |r| {
        const u = r.parse() orelse continue;
        if (matchesRemote(cfg, u, h)) return r;
    }
    return null;
}

fn fallback(ctx: *Ctx, cfg: config.Config) !?config.Host {
    return if (ctx.getenv("FJ_FALLBACK_HOST")) |url| try fromUrl(ctx, cfg, url) else null;
}

fn fromUrl(ctx: *Ctx, cfg: config.Config, url: []const u8) !config.Host {
    const bare = std.mem.trimEnd(u8, url, "/");
    if (std.mem.indexOfAny(u8, bare, "?#@") != null) return usage(ctx, "invalid host", .{});
    const at = std.mem.indexOf(u8, bare, "://") orelse return exact(ctx, cfg, bare, null);
    return exact(ctx, cfg, bare[at + 3 ..], bare[0..at]);
}

pub fn segment(value: []const u8) bool {
    if (value.len == 0 or std.mem.eql(u8, value, ".") or std.mem.eql(u8, value, "..")) return false;
    for (value) |ch| if (ch <= 32 or ch == 127 or std.mem.indexOfScalar(u8, "/\\?#%", ch) != null) return false;
    return true;
}

pub fn checkPath(ctx: *Ctx, raw: []const u8, allow_port: bool) !void {
    if (std.mem.indexOfAny(u8, raw, "?#\\") != null) return usage(ctx, "invalid repository URL", .{});
    const target = if (std.mem.indexOf(u8, raw, "://")) |start| blk: {
        const rest = raw[start + 3 ..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return usage(ctx, "missing repository path", .{});
        const at = std.mem.lastIndexOfScalar(u8, rest[0..slash], '@') orelse break :blk rest;
        break :blk rest[at + 1 ..];
    } else raw;
    if (std.mem.indexOfScalar(u8, target, '%') != null) return usage(ctx, "invalid repository URL", .{});
    if (allow_port and std.mem.indexOf(u8, raw, "://") == null) {
        const colon = std.mem.indexOfScalar(u8, raw, ':') orelse return;
        const end = std.mem.indexOfScalar(u8, raw, '/') orelse return usage(ctx, "missing repository path", .{});
        if (end <= colon) return;
        const port = raw[colon + 1 .. end];
        if (std.mem.indexOfScalar(u8, raw[0..colon], '@') == null and port.len > 0 and std.mem.indexOfNone(u8, port, "0123456789") == null) {
            const path = std.mem.trimEnd(u8, raw[end + 1 ..], "/");
            if (std.mem.countScalar(u8, path, '/') != 1) return usage(ctx, "expected HOST:PORT/OWNER/NAME", .{});
            const number = std.fmt.parseInt(u16, port, 10) catch return usage(ctx, "invalid repository port", .{});
            if (number == 0) return usage(ctx, "invalid repository port", .{});
            return;
        }
    }
    if (!git.rootRemote(raw))
        return usage(ctx, "expected a repository URL ending in /OWNER/NAME at the server root", .{});
}

fn exact(ctx: *Ctx, cfg: config.Config, name: []const u8, scheme: ?[]const u8) !config.Host {
    if (!segment(name) or std.mem.indexOfScalar(u8, name, '@') != null) return usage(ctx, "invalid host", .{});
    if (scheme) |s| if (!std.mem.eql(u8, s, "http") and !std.mem.eql(u8, s, "https")) return usage(ctx, "expected an HTTP or HTTPS host", .{});
    var first: ?config.Host = null;
    for (cfg.hosts) |host| {
        if (!std.ascii.eqlIgnoreCase(host.name, name)) continue;
        if (first == null or host.active) first = host;
        if (host.active) break;
    }
    if (first) |login| if (scheme) |s| if (!std.mem.eql(u8, s, login.scheme))
        return usage(ctx, "the requested scheme for {s} differs from the saved login", .{name});
    return config.withEnv(ctx, cfg, first orelse .{ .name = name, .scheme = scheme orelse "https" });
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
    const digits = if (hash) |h| arg[h + 1 ..] else arg;
    for (digits) |c| if (!std.ascii.isDigit(c)) return usage(ctx, "invalid issue number", .{});
    const number = std.fmt.parseInt(u64, digits, 10) catch return usage(ctx, "invalid issue \"{s}\": use [OWNER/NAME#]NUMBER", .{arg});
    const t = try repository(ctx, inv, if (hash) |h| (if (h > 0) arg[0..h] else null) else null);
    return .{ .client = t.client, .repo = t.repo, .number = number };
}
