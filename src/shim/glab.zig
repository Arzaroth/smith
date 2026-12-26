const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const mr = @import("glab_mr.zig");
const issue = @import("glab_issue.zig");
const registry = @import("glab_registry.zig");
const local = @import("glab_local.zig");
const keys = @import("glab_keys.zig");
const variables = @import("glab_variables.zig");
const catalog = @import("glab_catalog.zig");
const project = @import("glab_project.zig");
const ci = @import("glab_ci.zig");

const recorded: surface.Surface = @import("glab.zon");

pub const tool: Tool = Tool.validate(.{
    .name = "glab",
    .title = "GitLab's CLI",
    .expand = local.expand,
    .grammar = .{ .surface = &recorded, .dialect = .cobra, .globals = &.{}, .everywhere = &.{} },
    .exit = .{ .usage = 1, .auth = 1, .no_command = 0 },
    .answers = &([_]Tool.Answer{
        .{ .path = "version", .run = version },
    } ++ mr.answers ++ issue.answers ++ registry.answers ++ local.answers ++ keys.answers ++ variables.answers ++ catalog.answers ++ project.answers ++ ci.answers),
    .refusals = &(mr.refusals ++ issue.refusals ++ registry.refusals ++ local.refusals ++ keys.refusals ++ variables.refusals ++ catalog.refusals ++ project.refusals ++ ci.refusals),
});

fn version(ctx: *Ctx, _: *const Tool.Invocation) !u8 {
    try ctx.out.print("glab {s} (smith {s})\n", .{ recorded.version, app.version });
    return 0;
}
