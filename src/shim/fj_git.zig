//! fj's clones and remotes, made with the user's git.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const git = @import("../git.zig");
const input = @import("fj_input.zig");
const shape = @import("shape.zig");
const Invocation = @import("surface.zig").Invocation;

/// Whether git goes over SSH: what `--ssh` says, else the login's protocol
/// (`fj auth use-ssh` sets it), else no.
pub fn ssh(ctx: *Ctx, inv: *const Invocation, host: config.Host) !bool {
    if (inv.bare("ssh")) return true;
    if (try input.boolean(ctx, inv, "ssh")) |chosen| return chosen;
    const cfg = try config.load(ctx);
    for (cfg.hosts) |h| if (std.ascii.eqlIgnoreCase(h.name, host.name)) return host.git_protocol == .ssh;
    return false;
}

pub fn address(ctx: *Ctx, repository: json.Value, over_ssh: bool) ![]const u8 {
    const url = shape.text(repository, if (over_ssh) "ssh_url" else "clone_url");
    if (url.len == 0) return ctx.fail("repo does not have {s} url", .{if (over_ssh) "ssh" else "clone"});
    return url;
}

/// `./NAME`, for a name that comes from the server and must stay a plain one.
pub fn directory(ctx: *Ctx, name: []const u8, comptime suffix: []const u8) ![]const u8 {
    _ = try git.safeName(ctx, "directory", name);
    if (std.mem.indexOfAny(u8, name, "/\\") != null) return ctx.fail("refusing directory \"{s}\" from the server; name one", .{name});
    return std.fmt.allocPrint(ctx.alloc, "./{s}" ++ suffix, .{name});
}

pub fn clone(ctx: *Ctx, url: []const u8, dir: []const u8, identity: ?[]const u8) !void {
    const env = ctx.env;
    defer ctx.env = env;
    if (identity) |file| {
        const own = try ctx.alloc.create(std.process.Environ.Map);
        own.* = try env.clone(ctx.alloc);
        const program = ctx.getenv("GIT_SSH_COMMAND") orelse try git.capture(ctx, &.{ "config", "--get", "core.sshCommand" }) orelse "ssh";
        const quoted = try std.mem.replaceOwned(u8, ctx.alloc, try input.path(ctx, file), "'", "'\\''");
        try own.put("GIT_SSH_COMMAND", try std.fmt.allocPrint(ctx.alloc, "{s} -i '{s}' -o IdentitiesOnly=yes", .{ program, quoted }));
        ctx.env = own;
    }
    try git.run(ctx, &.{ "clone", "--", url, dir });
}
