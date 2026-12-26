//! fj's logins, which are smith's own, and its shell completion.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const auth = @import("../cmd/auth.zig");
const caps = @import("../caps.zig");
const cli = @import("../cli.zig");
const common = @import("fj_common.zig");
const completion = @import("fj_completion.zig");
const config = @import("../config.zig");
const input = @import("fj_input.zig");
const settings = @import("../settings.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "auth add-token", .takes = &.{"host"}, .run = addToken },
    .{ .path = "auth login", .takes = &.{"host"}, .run = login },
    .{ .path = "auth logout", .takes = &.{"host"}, .run = logout },
    .{ .path = "auth use-ssh", .takes = &.{"host"}, .run = useSsh },
    .{ .path = "completion", .takes = &.{ "host", "bin-name" }, .run = complete },
};

pub const refusals = [_]Tool.Refusal{};

/// The logins on exactly this server; `Config.find` also takes an SSH or a
/// portless name.
fn logins(ctx: *Ctx, cfg: config.Config, name: []const u8) ![]const config.Host {
    var out: std.ArrayList(config.Host) = .empty;
    for (cfg.hosts) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) try out.append(ctx.alloc, h);
    return out.items;
}

/// Runs `smith auth login`, with fj's default of git over HTTPS for a server
/// smith does not know yet.
fn signIn(ctx: *Ctx, host: config.Host, how: []const u8) !u8 {
    var args: cli.Args = .{ .positionals = &.{}, .names = &.{ "hostname", "scheme", "skip-ssh-key", how }, .values = &.{ host.name, host.scheme, "true", "true" }, .err = ctx.err };
    if ((try logins(ctx, try config.load(ctx), host.name)).len == 0) {
        const protocol = (try settings.load(ctx)).git_protocol orelse .https;
        args = try args.with(ctx.alloc, "git-protocol", @tagName(protocol));
    }
    const command = for (auth.command.subs) |*s| {
        if (std.mem.eql(u8, s.name, "login")) break s;
    } else unreachable;
    return command.run.?(ctx, &args);
}

fn login(ctx: *Ctx, inv: *const Invocation) !u8 {
    const host = (try common.place(ctx, inv, null)).host;
    const found = try caps.discover(ctx, host);
    const known = host.oauth_client_id != null or found.builtin_client != null or ctx.interactive();
    if (found.oauth and known) return signIn(ctx, host, "web");
    try ctx.err.print("smith cannot sign in to {s} through the browser\n\nPlease visit {s}/user/settings/applications\nto create a token, and use it to log in with `fj auth add-token`\n", .{ host.name, try host.webBase(ctx.alloc) });
    return 0;
}

fn addToken(ctx: *Ctx, inv: *const Invocation) !u8 {
    const host = (try common.place(ctx, inv, null)).host;
    const token = inv.arg(0) orelse try input.ask(ctx, "new key:", true);
    if ((try logins(ctx, try config.load(ctx), host.name)).len > 0) {
        try ctx.err.print("key for {s} already exists\n", .{host.name});
        return 0;
    }
    ctx.stdin_data = token;
    return signIn(ctx, host, "with-token");
}

fn logout(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    const lock = try config.lockHosts(ctx);
    defer lock.close(ctx.io);
    var cfg = try config.load(ctx);
    const there = try logins(ctx, cfg, name);
    if (there.len == 0) {
        try ctx.out.print("already not signed in to {s}\n", .{name});
        return 0;
    }
    if (there.len > 1) {
        var users: std.ArrayList([]const u8) = .empty;
        for (there) |h| try users.append(ctx.alloc, h.user orelse "?");
        return ctx.fail("smith has several accounts on {s} ({s}); choose one with `smith auth logout --hostname {s} --user <login>`", .{ name, try std.mem.join(ctx.alloc, ", ", users.items), name });
    }
    var left: std.ArrayList(config.Host) = .empty;
    for (cfg.hosts) |h| if (!std.ascii.eqlIgnoreCase(h.name, name)) try left.append(ctx.alloc, h);
    cfg.hosts = left.items;
    if (cfg.default_host) |d| if (std.ascii.eqlIgnoreCase(d, name)) {
        cfg.default_host = null;
    };
    try config.save(ctx, cfg);
    try config.forgetSecrets(ctx, there[0]);
    try ctx.out.print("signed out of {s}\n", .{name});
    return 0;
}

fn useSsh(ctx: *Ctx, inv: *const Invocation) !u8 {
    const wanted: config.Protocol = if (inv.arg(0)) |v| (if (try input.truth(ctx, "use-ssh", v)) .ssh else .https) else .ssh;
    const name = (try common.place(ctx, inv, null)).host.name;
    const lock = try config.lockHosts(ctx);
    defer lock.close(ctx.io);
    var cfg = try config.load(ctx);
    const hosts = try ctx.alloc.dupe(config.Host, cfg.hosts);
    var known = false;
    var changed = false;
    for (hosts) |*h| {
        if (!std.ascii.eqlIgnoreCase(h.name, name)) continue;
        known = true;
        if (h.git_protocol == wanted) continue;
        h.git_protocol = wanted;
        changed = true;
    }
    if (!known) {
        try ctx.err.print("not logged in to {s}\n", .{name});
        return 0;
    }
    if (changed) {
        cfg.hosts = hosts;
        try config.save(ctx, cfg);
    }
    const said = if (wanted == .ssh) (if (changed) "now will use" else "already using") else if (changed) "will no longer use" else "already not using";
    try ctx.out.print("{s} SSH for {s} by default\n", .{ said, name });
    return 0;
}

const shells = [_]struct { []const u8, completion.Shell }{
    .{ "bash", .bash },
    .{ "elvish", .elvish },
    .{ "fish", .fish },
    .{ "power-shell", .powershell },
    .{ "zsh", .zsh },
    .{ "nushell", .nushell },
};

fn complete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const shell = for (shells) |s| {
        if (std.mem.eql(u8, s[0], inv.arg(0).?)) break s[1];
    } else return common.usage(ctx, "invalid value '{s}' for the shell: use bash, elvish, fish, power-shell, zsh or nushell", .{inv.arg(0).?});
    const name = inv.get("bin-name") orelse "fj";
    if (name.len == 0 or name[0] == '-') return common.usage(ctx, "invalid value '{s}' for --bin-name", .{name});
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "._-", c) == null)
        return common.usage(ctx, "invalid value '{s}' for --bin-name: use letters, digits, '.', '_' and '-'", .{name});
    const grammar = @import("fj.zig").tool.grammar;
    var full = grammar.surface.*;
    const commands = try ctx.alloc.dupe(surface.Command, full.commands);
    for (commands) |*c| c.flags = try std.mem.concat(ctx.alloc, surface.Flag, &.{ c.flags, grammar.globals });
    full.commands = commands;
    try completion.write(ctx.out, name, &full, shell);
    return 0;
}
