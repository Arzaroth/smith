//! Runs the user's git, always with an argument vector, never a shell.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Ctx = @import("Ctx.zig");
const platform = @import("platform.zig");

fn argv(ctx: *const Ctx, args: []const []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    try list.append(ctx.alloc, "git");
    if (ctx.cwd) |d| try list.appendSlice(ctx.alloc, &.{ "-C", d });
    try list.appendSlice(ctx.alloc, args);
    return list.toOwnedSlice(ctx.alloc);
}

/// Runs git and returns its trimmed stdout, or null when it exits non-zero.
pub fn capture(ctx: *Ctx, args: []const []const u8) !?[]const u8 {
    const result = ctx.run(.{ .argv = try argv(ctx, args), .environ_map = ctx.env }) catch |e|
        return ctx.fail("cannot run git: {t}", .{e});
    if (result.term != .exited or result.term.exited != 0) return null;
    return std.mem.trim(u8, result.stdout, " \r\n\t");
}

pub fn checkLiteral(ctx: *Ctx, url: []const u8) !void {
    const names = try capture(ctx, &.{"remote"}) orelse return ctx.fail("cannot verify Git remotes", .{});
    var list = std.mem.tokenizeAny(u8, names, "\n\r");
    while (list.next()) |name| if (std.mem.eql(u8, name, url)) return ctx.fail("Git destination is also a remote name", .{});
    try checkRewrites(ctx, url);
}

pub fn checkRewrites(ctx: *Ctx, url: []const u8) !void {
    const result = ctx.run(.{ .argv = try argv(ctx, &.{ "config", "--null", "--get-regexp", "^url\\..*\\.(push)?insteadof$" }), .environ_map = ctx.env }) catch |e|
        return ctx.fail("cannot check Git URL rewrites: {t}", .{e});
    if (result.term == .exited and result.term.exited == 1 and result.stdout.len == 0 and result.stderr.len == 0) return;
    if (result.term != .exited or result.term.exited != 0) return ctx.fail("cannot check Git URL rewrites", .{});
    var rules = std.mem.tokenizeScalar(u8, result.stdout, 0);
    while (rules.next()) |rule| {
        const sep = std.mem.indexOfScalar(u8, rule, '\n') orelse return ctx.fail("cannot read Git URL rewrite", .{});
        if (std.mem.startsWith(u8, url, rule[sep + 1 ..])) return ctx.fail("Git would rewrite the selected repository URL", .{});
    }
}

/// Runs git with its output on stderr, keeping smith's stdout for smith's own
/// output; a failure is reported.
pub fn run(ctx: *Ctx, args: []const []const u8) !void {
    try ctx.out.flush();
    try ctx.err.flush();
    var child = ctx.spawn(.{
        .argv = try argv(ctx, args),
        .stdin = .ignore,
        .stdout = platform.stdoutToStderr(),
        .environ_map = ctx.env,
    }) catch |e|
        return ctx.fail("cannot run git: {t}", .{e});
    platform.copyOut(ctx.io, &child);
    const term = try child.wait(ctx.io);
    if (term != .exited or term.exited != 0) {
        const joined = try std.mem.join(ctx.alloc, " ", args);
        return ctx.fail("git {s} failed", .{joined});
    }
}

pub fn updateRefs(ctx: *Ctx, transaction: []const u8) !void {
    var child = try ctx.spawn(.{ .argv = try argv(ctx, &.{ "update-ref", "--stdin" }), .stdin = .pipe, .environ_map = ctx.env });
    defer if (child.id != null) child.kill(ctx.io);
    try child.stdin.?.writeStreamingAll(ctx.io, transaction);
    child.stdin.?.close(ctx.io);
    child.stdin = null;
    const term = try child.wait(ctx.io);
    if (term != .exited or term.exited != 0) return ctx.fail("could not update stack branches atomically", .{});
}

pub const Remote = struct {
    name: []const u8,
    /// The URL git fetches from, after `insteadOf` rewriting.
    url: []const u8,
    /// The URL as configured, when it differs from `url`.
    configured: ?[]const u8 = null,

    /// Parses the effective URL, else the configured one: an `insteadOf`
    /// alias can hide the host either way round.
    pub fn parse(r: Remote) ?RemoteUrl {
        if (parseRemoteUrl(r.url)) |u| return u;
        return parseRemoteUrl(r.configured orelse return null);
    }
};

pub fn remotes(ctx: *Ctx) ![]const Remote {
    const out = try capture(ctx, &.{ "remote", "-v" }) orelse return &.{};
    const list = try parseRemotes(ctx.alloc, out);
    const raw = try capture(ctx, &.{ "config", "--get-regexp", "^remote\\..+\\.url$" }) orelse return list;
    var lines = std.mem.tokenizeScalar(u8, raw, '\n');
    while (lines.next()) |line| {
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
        const key = line[0..space];
        const name = key["remote.".len .. key.len - ".url".len];
        const url = line[space + 1 ..];
        for (list) |*r| if (std.mem.eql(u8, r.name, name) and !std.mem.eql(u8, r.url, url)) {
            r.configured = url;
        };
    }
    return list;
}

pub fn parseRemotes(alloc: Allocator, out: []const u8) ![]Remote {
    var list: std.ArrayList(Remote) = .empty;
    var lines = std.mem.tokenizeScalar(u8, out, '\n');
    while (lines.next()) |line| {
        if (!std.mem.endsWith(u8, line, "(fetch)")) continue;
        var fields = std.mem.tokenizeAny(u8, line, " \t");
        const name = fields.next() orelse continue;
        const url = fields.next() orelse continue;
        try list.append(alloc, .{ .name = name, .url = url });
    }
    return list.toOwnedSlice(alloc);
}

/// Refuses a name from the server (a branch, a directory) that git would
/// read as an option or that is not a plain name: `git switch -Cmain` resets
/// main, whatever a fork chose to call its branch.
pub fn safeName(ctx: *const Ctx, what: []const u8, name: []const u8) ![]const u8 {
    if (name.len == 0 or name[0] == '-') return ctx.fail("refusing {s} \"{s}\": git would read it as an option", .{ what, name });
    for (name) |c| if (c < 0x20 or c == 0x7f or c == ' ') return ctx.fail("refusing {s} with control characters or spaces", .{what});
    if (std.mem.indexOfAny(u8, name, "~^:?*[\\") != null or std.mem.indexOf(u8, name, "@{") != null or std.mem.indexOf(u8, name, "..") != null or
        std.mem.endsWith(u8, name, "/") or std.mem.endsWith(u8, name, ".") or std.mem.endsWith(u8, name, ".lock"))
        return ctx.fail("refusing {s} \"{s}\": git would read it as more than a name", .{ what, name });
    return name;
}

pub fn currentBranch(ctx: *Ctx) !?[]const u8 {
    return capture(ctx, &.{ "symbolic-ref", "--quiet", "--short", "HEAD" });
}

pub const RemoteUrl = struct {
    host: []const u8,
    owner: []const u8,
    repo: []const u8,
    ssh: bool,
    ssh_port: ?u16 = null,
    /// "https", "http" or "ssh".
    scheme: []const u8 = "ssh",
};

/// Understands `git@host:owner/repo.git`, `ssh://git@host:22/owner/repo.git`
/// and `https://host[:port]/owner/repo(.git)`. An http(s) host keeps its port,
/// since it is part of the web address. SSH keeps its port separately.
pub fn parseRemoteUrl(url: []const u8) ?RemoteUrl {
    var host: []const u8 = undefined;
    var path: []const u8 = undefined;
    var ssh = false;
    var ssh_port: ?u16 = null;
    var url_scheme: []const u8 = "ssh";
    if (std.mem.indexOf(u8, url, "://")) |i| {
        const scheme = url[0..i];
        const rest = url[i + 3 ..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
        var authority = rest[0..slash];
        if (std.mem.lastIndexOfScalar(u8, authority, '@')) |at| authority = authority[at + 1 ..];
        ssh = std.mem.eql(u8, scheme, "ssh") or std.mem.eql(u8, scheme, "git+ssh");
        if (!ssh) url_scheme = scheme;
        if (!ssh and !std.mem.eql(u8, scheme, "https") and !std.mem.eql(u8, scheme, "http")) return null;
        host = authority;
        if (ssh) {
            const start = if (std.mem.startsWith(u8, authority, "[")) (std.mem.indexOfScalar(u8, authority, ']') orelse return null) + 1 else 0;
            if (std.mem.indexOfScalarPos(u8, authority, start, ':')) |c| {
                const port = authority[c + 1 ..];
                if (std.mem.indexOfNone(u8, port, "0123456789") != null) return null;
                ssh_port = std.fmt.parseInt(u16, port, 10) catch return null;
                if (ssh_port == 0) return null;
                host = authority[0..c];
            }
        }
        path = rest[slash + 1 ..];
    } else {
        const colon = std.mem.indexOfScalar(u8, url, ':') orelse return null;
        if (std.mem.indexOfScalar(u8, url[0..colon], '/') != null) return null;
        host = url[0..colon];
        if (std.mem.lastIndexOfScalar(u8, host, '@')) |at| host = host[at + 1 ..];
        path = url[colon + 1 ..];
        ssh = true;
    }
    path = std.mem.trim(u8, path, "/");
    if (std.mem.endsWith(u8, path, ".git")) path = path[0 .. path.len - 4];
    const last = std.mem.lastIndexOfScalar(u8, path, '/') orelse return null;
    const repo = path[last + 1 ..];
    const before = path[0..last];
    const owner = if (std.mem.lastIndexOfScalar(u8, before, '/')) |s| before[s + 1 ..] else before;
    if (host.len == 0 or owner.len == 0 or repo.len == 0) return null;
    return .{ .host = host, .owner = owner, .repo = repo, .ssh = ssh, .ssh_port = ssh_port, .scheme = url_scheme };
}

const testing = std.testing;

fn expectUrl(url: []const u8, host: []const u8, owner: []const u8, repo: []const u8) !void {
    const r = parseRemoteUrl(url) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(host, r.host);
    try testing.expectEqualStrings(owner, r.owner);
    try testing.expectEqualStrings(repo, r.repo);
}

test parseRemoteUrl {
    try testing.expectEqual(@as(?u16, 2222), parseRemoteUrl("ssh://git@host:2222/o/r").?.ssh_port);
    try testing.expectEqual(null, parseRemoteUrl("git@host:o/r").?.ssh_port);
    try testing.expect(parseRemoteUrl("ssh://git@host:65536/o/r") == null);
    try testing.expect(parseRemoteUrl("ssh://git@host:0/o/r") == null);
    try expectUrl("git@box.example.com:Arzaroth/smith.git", "box.example.com", "Arzaroth", "smith");
    try expectUrl("ssh://git@box.example.com/Arzaroth/smith.git", "box.example.com", "Arzaroth", "smith");
    try expectUrl("ssh://git@box.example.com:2222/Arzaroth/smith", "box.example.com", "Arzaroth", "smith");
    try expectUrl("https://git.example.com/Arzaroth/smith.git", "git.example.com", "Arzaroth", "smith");
    try expectUrl("http://127.0.0.1:3000/o/r/", "127.0.0.1:3000", "o", "r");
    try expectUrl("https://user:pw@git.example.com/sub/o/r.git", "git.example.com", "o", "r");
    try testing.expect(parseRemoteUrl("/local/path/repo.git") == null);
    try testing.expect(parseRemoteUrl("file:///srv/o/r.git") == null);
    try testing.expect(parseRemoteUrl("https://git.example.com/onlyone") == null);
}

test parseRemotes {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rs = try parseRemotes(arena.allocator(), "origin\tgit@h:o/r.git (fetch)\norigin\tgit@h:o/r.git (push)\n" ++
        "upstream\thttps://h/u/r (fetch)\nupstream\thttps://h/u/r (push)\n");
    try testing.expectEqual(@as(usize, 2), rs.len);
    try testing.expectEqualStrings("upstream", rs[1].name);
    try testing.expectEqualStrings("https://h/u/r", rs[1].url);
}

pub fn rootRemote(url: []const u8) bool {
    if (std.mem.indexOfAny(u8, url, "?#") != null) return false;
    const raw = if (std.mem.indexOf(u8, url, "://")) |i| blk: {
        const rest = url[i + 3 ..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return false;
        break :blk rest[slash + 1 ..];
    } else blk: {
        const colon = std.mem.indexOfScalar(u8, url, ':') orelse return false;
        if (std.mem.indexOfScalar(u8, url[0..colon], '/') != null) return false;
        const path = url[colon + 1 ..];
        break :blk if (std.mem.startsWith(u8, path, "/")) path[1..] else path;
    };
    const path = std.mem.trimEnd(u8, raw, "/");
    return std.mem.countScalar(u8, path, '/') == 1 and path[0] != '/' and parseRemoteUrl(url) != null;
}

test "rootRemote checks the full path before parsing the repository" {
    for ([_][]const u8{ "git@forge:team/project.git", "ssh://git@forge:22/team/project.git", "https://forge/team/project" }) |url| try testing.expect(rootRemote(url));
    for ([_][]const u8{ "git@forge:archive/team/project.git", "forge:archive/team/project.git", "ssh://git@forge/archive/team/project", "https://forge/archive/team/project" }) |url| try testing.expect(!rootRemote(url));
}
