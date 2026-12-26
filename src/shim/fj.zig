//! smith answering as `fj`, forgejo-cli, from smith's own logins. Its text
//! is the only output it has, so what it prints to a pipe is matched.
const std = @import("std");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const api = @import("../api.zig");
const types = @import("../types.zig");
const common = @import("fj_common.zig");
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
    .answers = &([_]Tool.Answer{
        .{ .path = "version", .takes = &.{ "host", "verbose", "check" }, .run = version },
        .{ .path = "whoami", .takes = &.{ "host", "remote" }, .run = whoami },
        .{ .path = "auth list", .takes = &.{"host"}, .run = authList },
    } ++ @import("fj_issue.zig").answers ++ @import("fj_pull.zig").answers ++ @import("fj_repo.zig").answers ++ @import("fj_release.zig").answers ++ @import("fj_wiki.zig").answers ++ @import("fj_actions.zig").answers ++ @import("fj_local.zig").answers ++ @import("fj_org.zig").answers ++ @import("fj_user.zig").answers),
    .refusals = &(@import("fj_issue.zig").refusals ++ @import("fj_pull.zig").refusals ++ @import("fj_repo.zig").refusals ++ @import("fj_release.zig").refusals ++ @import("fj_wiki.zig").refusals ++ @import("fj_actions.zig").refusals ++ @import("fj_local.zig").refusals ++ @import("fj_org.zig").refusals ++ @import("fj_user.zig").refusals),
});

fn version(ctx: *Ctx, inv: *const Invocation) !u8 {
    try ctx.out.print("fj v{s}\n", .{recorded.version});
    if (inv.given("verbose")) try ctx.out.print("answered by smith {s}\n", .{app.version});
    if (inv.given("check")) {
        try ctx.out.print("This fj is smith {s}, so there is no forgejo-cli release to update to: update smith instead\n", .{app.version});
    } else try ctx.out.writeAll("Check for a new version with `fj version --check`\n");
    return 0;
}

fn whoami(ctx: *Ctx, inv: *const Invocation) !u8 {
    const h = (try common.place(ctx, inv, null)).host;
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
