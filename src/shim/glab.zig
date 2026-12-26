const std = @import("std");
const common = @import("glab_common.zig");
const cli = @import("../cli.zig");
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
    .help = help,
    .grammar = .{ .surface = &recorded, .dialect = .cobra, .globals = &.{}, .everywhere = &.{} },
    .exit = .{ .usage = 1, .auth = 1, .no_command = 0 },
    .answers = &([_]Tool.Answer{
        .{ .path = "completion", .takes = &.{ "shell", "no-desc" }, .run = complete },
        .{ .path = "version", .run = version },
    } ++ mr.answers ++ issue.answers ++ registry.answers ++ local.answers ++ keys.answers ++ variables.answers ++ catalog.answers ++ project.answers ++ ci.answers),
    .refusals = &(unavailable ++ mr.refusals ++ issue.refusals ++ registry.refusals ++ local.refusals ++ keys.refusals ++ variables.refusals ++ catalog.refusals ++ project.refusals ++ ci.refusals),
});

fn version(ctx: *Ctx, _: *const Tool.Invocation) !u8 {
    try ctx.out.print("glab {s} (smith {s})\n", .{ recorded.version, app.version });
    return 0;
}

const unavailable = [_]Tool.Refusal{
    .{ .path = "analytics", .why = "Forgejo has no GitLab analytics queries" },
    .{ .path = "artifact-central", .why = "Forgejo uses its own package registry" },
    .{ .path = "attestation", .why = "Forgejo has no GitLab attestation API" },
    .{ .path = "changelog", .why = "Forgejo cannot generate a GitLab changelog" },
    .{ .path = "check-update", .why = "update smith through its installer or package manager" },
    .{ .path = "cluster", .why = "Forgejo has no GitLab Kubernetes agent" },
    .{ .path = "dependency-firewall", .why = "Forgejo has no GitLab dependency firewall" },
    .{ .path = "deploy-token", .why = "Forgejo has no GitLab deploy tokens" },
    .{ .path = "duo", .why = "GitLab Duo requires GitLab" },
    .{ .path = "minder", .why = "Minder uses a separate client and GitLab settings" },
    .{ .path = "opentofu", .why = "Forgejo has no managed OpenTofu state" },
    .{ .path = "orbit", .why = "Orbit requires GitLab" },
    .{ .path = "search semantic", .why = "Forgejo has no semantic search endpoint" },
    .{ .path = "securefile", .why = "Forgejo has no secure file API" },
    .{ .path = "security", .why = "Forgejo has no GitLab security configuration" },
    .{ .path = "service-account", .why = "Forgejo has no GitLab service accounts" },
    .{ .path = "skills", .why = "these skills belong to the GitLab CLI" },
    .{ .path = "snippet", .why = "Forgejo has no snippet API" },
    .{ .path = "stack", .why = "this requires glab's local stack state and GitLab merge requests" },
    .{ .path = "todo", .why = "Forgejo notifications have no GitLab to-do IDs. Use smith notification list" },
    .{ .path = "token", .why = "GitLab token scopes and expiry cannot be applied to Forgejo tokens" },
    .{ .path = "whatsnew", .why = "see smith's changelog for release notes" },
};

fn supported(ctx: *Ctx) !surface.Surface {
    var commands: std.ArrayList(surface.Command) = .empty;
    for (recorded.commands) |c| {
        var flags: std.ArrayList(surface.Flag) = .empty;
        var included = false;
        for (tool.answers) |a| {
            if (common.eql(a.path, c.path)) {
                included = true;
                for (c.flags) |f| {
                    if (mr.mergeOnly(c.path, f.long) != null) continue;
                    if (surface.contains(a.takes, f.long) or common.eql(f.long, "dry-run")) try flags.append(ctx.alloc, f);
                }
                break;
            }
            if (a.path.len > c.path.len and a.path[c.path.len] == ' ' and std.mem.startsWith(u8, a.path, c.path)) included = true;
        }
        if (!included) continue;
        var entry = c;
        if (c.runs) entry.flags = flags.items;
        try commands.append(ctx.alloc, entry);
    }
    return .{ .version = recorded.version, .commands = commands.items };
}

fn help(ctx: *Ctx, w: *std.Io.Writer, inv: *const Tool.Invocation) !void {
    const visible = try supported(ctx);
    var grammar = tool.grammar;
    grammar.surface = &visible;
    const cmd = visible.find(inv.path());
    if (inv.command != null and cmd == null) {
        for (tool.refusals) |r| if (common.eql(r.path, inv.path()) or (std.mem.startsWith(u8, inv.path(), r.path) and inv.path()[r.path.len] == ' ')) return w.print("{s}\n", .{r.why});
        return w.writeAll("No commands in this group are available on Forgejo.\n");
    }
    try surface.writeHelp(w, tool.name, grammar, cmd);
}

pub fn commandTree(ctx: *Ctx) !cli.Command {
    const visible = try supported(ctx);
    return .{ .name = "glab", .summary = "Use glab commands with Forgejo.", .subs = try children(ctx, &visible, "") };
}

fn children(ctx: *Ctx, visible: *const surface.Surface, parent: []const u8) ![]const cli.Command {
    var subs: std.ArrayList(cli.Command) = .empty;
    for (visible.commands) |c| {
        const name = c.below(parent) orelse continue;
        var flags: std.ArrayList(cli.Flag) = .empty;
        for (c.flags) |f| try flags.append(ctx.alloc, .{ .long = f.long, .short = f.short, .value = if (f.kind == .none) null else "value", .help = "" });
        try subs.append(ctx.alloc, .{ .name = name, .summary = "", .flags = flags.items, .subs = try children(ctx, visible, c.path) });
    }
    return subs.items;
}

fn complete(ctx: *Ctx, inv: *const Tool.Invocation) !u8 {
    const shell = try common.choice(ctx, inv, "shell", &.{ "bash", "zsh", "fish" });
    var script: std.Io.Writer.Allocating = .init(ctx.alloc);
    const out = ctx.out;
    ctx.out = &script.writer;
    defer ctx.out = out;
    const tree = try commandTree(ctx);
    const code = try @import("../cmd/completion.zig").generate(ctx, &tree, shell);
    try out.writeAll(try std.mem.replaceOwned(u8, ctx.alloc, script.written(), "smith", "glab"));
    return code;
}
