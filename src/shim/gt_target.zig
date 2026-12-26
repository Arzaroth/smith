//! Which server, account and repository a gt command is for, in gt's order.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const config = @import("../config.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const surface = @import("surface.zig");
const Invocation = surface.Invocation;

/// The instance the arguments or gt's environment variables name.
pub fn instance(ctx: *Ctx, inv: *const Invocation) ?[]const u8 {
    if (inv.native != null) return null;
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
    return loginAt(ctx, inv, null);
}

fn loginAt(ctx: *Ctx, inv: *const Invocation, at: ?[]const u8) !?config.Host {
    const cfg = try config.load(ctx);
    if (inv.native != null) return try repo.hostFor(ctx, cfg, at);
    const url = at orelse instance(ctx, inv) orelse blk: {
        const h = cfg.defaultHost(ctx) orelse return null;
        break :blk try h.webBase(ctx.alloc);
    };
    const user = inv.get("user") orelse ctx.getenv("GITEA_CLI_USER");
    if (ctx.getenv("GITEA_TOKEN")) |token| {
        if (environmentInstance(ctx)) |theirs| {
            const h = try parseInstance(ctx, theirs);
            if (try names(ctx, h, url)) {
                if (user != null) return ctx.fail("smith cannot check whose GITEA_TOKEN is; leave out --user and GITEA_CLI_USER, or unset it", .{});
                return .{ .name = h.name, .scheme = h.scheme, .token = token, .git_protocol = (try @import("../settings.zig").load(ctx)).git_protocol orelse .https };
            }
        }
        try ctx.err.writeAll("GITEA_TOKEN requires GITEA_CLI_HOST or GITEA_INSTANCE_URL naming the server this command is for\n");
        return error.AuthRequired;
    }
    const h = try account(ctx, cfg, url, user) orelse return null;
    const ready = try withToken(ctx, cfg, h);
    if (ready.token == null) return null;
    if (user) |requested| if (ready.user == null) {
        const verified = try identified(ctx, ready);
        if (!std.ascii.eqlIgnoreCase(requested, verified.user.?))
            return ctx.fail("credentials do not belong to the requested account", .{});
        return verified;
    };
    return ready;
}

pub fn identified(ctx: *Ctx, host: config.Host) !config.Host {
    var direct = ctx.*;
    direct.sudo = null;
    var client = try api.Client.init(&direct, host);
    if (client.host.user == null) {
        if (client.host.token == null) return error.AuthRequired;
        if (!segment(try me(&direct, &client))) return ctx.fail("the server returned an invalid username", .{});
    }
    return client.host;
}

pub fn parseInstance(ctx: *Ctx, url: []const u8) !config.Host {
    const bare = std.mem.trimEnd(u8, url, "/");
    const at = std.mem.indexOf(u8, bare, "://") orelse return .{ .name = bare };
    const scheme = bare[0..at];
    if (!std.mem.eql(u8, scheme, "https") and !std.mem.eql(u8, scheme, "http")) return ctx.fail("expected an http(s) URL, got {s}", .{url});
    return .{ .name = bare[at + 3 ..], .scheme = scheme };
}

pub fn requireLogin(ctx: *Ctx, inv: *const Invocation) !config.Host {
    return requireAt(ctx, inv, null);
}

fn requireAt(ctx: *Ctx, inv: *const Invocation, at: ?[]const u8) !config.Host {
    if (try loginAt(ctx, inv, at)) |h| return h;
    const url = at orelse instance(ctx, inv);
    try ctx.err.print("not logged in{s}{s}; run `smith auth login`\n", .{ if (url != null) " to " else "", url orelse "" });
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

fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

pub fn server(ctx: *Ctx, inv: *const Invocation) !api.Client {
    return api.Client.init(ctx, try requireLogin(ctx, inv));
}

/// The user the client acts as.
pub fn me(ctx: *Ctx, client: *api.Client) ![]const u8 {
    if (ctx.sudo) |user| return user;
    if (client.host.user) |u| return u;
    const user = try client.getValue("/user");
    const name = if (user == .object) user.object.get("login") orelse .null else .null;
    if (name != .string) return ctx.fail("the server did not say whose token this is", .{});
    client.host.user = name.string;
    return name.string;
}

pub const Place = struct { client: api.Client, repo: repo.Repo };

/// `selected` is a repository a command's argument named.
pub fn repository(ctx: *Ctx, inv: *const Invocation, selected: ?[]const u8) !Place {
    if (inv.given("remote") and (selected != null or inv.given("repo"))) return usage(ctx, "--remote conflicts with an explicit repository", .{});
    if (selected) |raw| try checkRoot(ctx, raw);
    if (inv.get("repo")) |raw| try checkRoot(ctx, raw);
    var requested = selected;
    if (selected) |s| if (inv.get("repo")) |r| {
        const a = repo.parseSpec(s) orelse return invalid(ctx, s);
        const b = repo.parseSpec(r) orelse return invalid(ctx, r);
        const same_host = a.host == null or b.host == null or std.ascii.eqlIgnoreCase(a.host.?, b.host.?);
        if (!same_host or !std.ascii.eqlIgnoreCase(a.owner, b.owner) or !std.ascii.eqlIgnoreCase(a.name, b.name))
            return usage(ctx, "--repo {s} does not match {s}", .{ r, s });
        if (a.host == null and b.host != null) requested = r;
    };
    if (inv.native) |args| {
        const chosen = if (requested) |r| try args.with(ctx.alloc, "repo", r) else args.*;
        const r = try repo.resolve(ctx, &chosen);
        if (!segment(r.owner) or !segment(r.name)) return usage(ctx, "invalid repository name", .{});
        return .{ .repo = r, .client = try r.client(ctx) };
    }
    const named = requested orelse inv.get("repo") orelse if (inv.given("remote")) null else ctx.getenv("GITEA_CLI_REPO");
    const raw = named orelse try discover(ctx, inv);
    try checkRoot(ctx, raw);
    if (std.mem.indexOfAny(u8, raw, "/:") == null) {
        if (!segment(raw)) return invalid(ctx, raw);
        var client = try server(ctx, inv);
        const owner = try me(ctx, &client);
        return .{ .client = client, .repo = .{ .host = client.host, .owner = owner, .name = raw } };
    }
    const spec = repo.parseSpec(raw) orelse return invalid(ctx, raw);
    if (!segment(spec.owner) or !segment(spec.name)) return invalid(ctx, raw);
    const at: ?[]const u8 = if (spec.host) |name| blk: {
        if (git.parseRemoteUrl(raw)) |u| if (!u.ssh) break :blk try std.fmt.allocPrint(ctx.alloc, "{s}://{s}", .{ u.scheme, name });
        break :blk try serverUrl(ctx, name);
    } else null;
    if (at) |url| if (inv.get("host")) |wanted| {
        if (!try names(ctx, try parseInstance(ctx, url), wanted)) return usage(ctx, "--host {s} does not match the server of {s}", .{ wanted, raw });
    };
    const client = try api.Client.init(ctx, try requireAt(ctx, inv, at));
    return .{ .client = client, .repo = .{ .host = client.host, .owner = spec.owner, .name = spec.name } };
}

/// The repository a command without a selection would act on, if there is one.
pub fn current(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    if (inv.native == null and !inv.given("remote")) if (ctx.getenv("GITEA_CLI_REPO")) |r| if (r.len > 0) return r;
    var quiet: std.Io.Writer.Discarding = .init(&.{});
    const err = ctx.err;
    ctx.err = &quiet.writer;
    defer ctx.err = err;
    if (inv.native) |args| {
        const r = repo.resolve(ctx, args) catch |e| switch (e) {
            error.OutOfMemory => return e,
            else => return null,
        };
        return try r.fullName(ctx.alloc);
    }
    return discover(ctx, inv) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => null,
    };
}

pub fn segment(s: []const u8) bool {
    if (s.len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    for (s) |c| if (c <= 32 or c == 127 or std.mem.indexOfScalar(u8, "/\\?#%", c) != null) return false;
    return true;
}

fn checkRoot(ctx: *Ctx, raw: []const u8) !void {
    if (std.mem.indexOf(u8, raw, "://") == null and std.mem.indexOfScalar(u8, raw, '@') == null) return;
    if (!git.rootRemote(raw))
        return usage(ctx, "expected a repository URL at the server root", .{});
}

fn invalid(ctx: *Ctx, raw: []const u8) error{Usage} {
    return usage(ctx, "invalid repository \"{s}\": use OWNER/REPO, HOST/OWNER/REPO or a URL", .{raw});
}

/// The URL of the server a remote or repository names, SSH hosts included.
fn serverUrl(ctx: *Ctx, name: []const u8) !?[]const u8 {
    const cfg = try config.load(ctx);
    if (cfg.find(name)) |h| return try h.webBase(ctx.alloc);
    if (environmentInstance(ctx)) |url| {
        const h = try parseInstance(ctx, url);
        if (std.ascii.eqlIgnoreCase(h.name, name)) return url;
    }
    return name;
}

fn usable(ctx: *Ctx, r: git.Remote) !bool {
    const u = r.parse() orelse return false;
    if ((try config.load(ctx)).find(u.host) != null) return true;
    const url = environmentInstance(ctx) orelse return false;
    return std.ascii.eqlIgnoreCase((try parseInstance(ctx, url)).name, u.host);
}

/// The repository of the clone: the one git config picks, the remote the
/// branch tracks, `upstream`, `origin`, then any others when they agree.
fn discover(ctx: *Ctx, inv: *const Invocation) ![]const u8 {
    const remotes = try git.remotes(ctx);
    if (inv.get("remote")) |name| {
        for (remotes) |r| if (std.mem.eql(u8, r.name, name)) return located(ctx, r);
        return usage(ctx, "Git remote \"{s}\" does not exist", .{name});
    }
    if (try git.capture(ctx, &.{ "config", "--get", "gt.repository" })) |saved| {
        const picked = std.mem.trim(u8, saved, " \r\n");
        if (picked.len > 0) return picked;
    }
    const has_upstream = for (remotes) |r| {
        if (std.mem.eql(u8, r.name, "upstream")) break true;
    } else false;
    var tracked: ?[]const u8 = null;
    if (try git.currentBranch(ctx)) |branch| {
        const key = try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch});
        if (try git.capture(ctx, &.{ "config", "--get", key })) |name| tracked = std.mem.trim(u8, name, " \r\n");
        // A fork's clone tracks origin, but its base repository is upstream.
        if (has_upstream and std.mem.eql(u8, tracked orelse "", "origin")) tracked = null;
    }
    for ([_]?[]const u8{ (try @import("../settings.zig").load(ctx)).gt_remote, try repo.defaultRemote(ctx), tracked, "upstream", "origin" }) |wanted| {
        const name = wanted orelse continue;
        for (remotes) |r| if (std.mem.eql(u8, r.name, name) and try usable(ctx, r)) return located(ctx, r);
    }
    var found: ?[]const u8 = null;
    for (remotes) |r| {
        if (!try usable(ctx, r)) continue;
        const this = try located(ctx, r);
        if (found) |f| if (!std.ascii.eqlIgnoreCase(f, this)) return usage(ctx, "ambiguous repository: select --remote or --repo", .{});
        found = this;
    }
    return found orelse usage(ctx, "no repository here: use --repo OWNER/REPO, or run this in a clone", .{});
}

fn located(ctx: *Ctx, r: git.Remote) ![]const u8 {
    const url = if (git.parseRemoteUrl(r.url) != null) r.url else r.configured orelse r.url;
    if (!git.rootRemote(url)) return usage(ctx, "expected a remote at the server root", .{});
    const u = r.parse() orelse return usage(ctx, "Git remote \"{s}\" does not point at a repository", .{r.name});
    if (!u.ssh) return url;
    return std.fmt.allocPrint(ctx.alloc, "{s}/{s}/{s}", .{ u.host, u.owner, u.repo });
}
