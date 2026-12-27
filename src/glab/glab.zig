const std = @import("std");
const common = @import("common.zig");
const cli = @import("../cli.zig");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const mr = @import("mr.zig");
const issue = @import("issue.zig");
const registry = @import("registry.zig");
const local = @import("local.zig");
const keys = @import("keys.zig");
const variables = @import("variables.zig");
const catalog = @import("catalog.zig");
const project = @import("project.zig");
const ci = @import("ci.zig");
const reports = @import("reports.zig");

const recorded: surface.Surface = @import("glab.zon");

pub const tool: Tool = Tool.validate(.{
    .name = "smith --mode glab",
    .title = "GitLab's CLI",
    .help = help,
    .grammar = .{ .surface = &recorded, .dialect = .cobra, .globals = &.{}, .everywhere = &.{} },
    .exit = .{ .usage = 1, .auth = 1, .no_command = 0 },
    .answers = &([_]Tool.Answer{
        .{ .path = "completion", .takes = &.{ "shell", "no-desc" }, .run = complete },
        .{ .path = "version", .run = version },
    } ++ mr.answers ++ issue.answers ++ registry.answers ++ local.answers ++ keys.answers ++ variables.answers ++ catalog.answers ++ project.answers ++ ci.answers ++ reports.answers ++ @import("stack.zig").answers ++ @import("maintenance.zig").answers ++ @import("credentials.zig").answers),
    .refusals = &(unavailable ++ issue.refusals ++ registry.refusals ++ local.refusals ++ keys.refusals ++ variables.refusals ++ catalog.refusals ++ project.refusals ++ ci.refusals),
});

fn version(ctx: *Ctx, _: *const Tool.Invocation) !u8 {
    try ctx.out.print("glab {s} (smith {s})\n", .{ recorded.version, app.version });
    return 0;
}

const unavailable = [_]Tool.Refusal{
    .{ .path = "analytics", .why = "Forgejo has no GitLab analytics queries" },
    .{ .path = "artifact-central", .why = "Forgejo uses its own package registry" },
    .{ .path = "attestation", .why = "Forgejo has no GitLab attestation API" },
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
    .{ .path = "token create", .why = "GitLab token scopes and expiry cannot be applied to Forgejo tokens" },
    .{ .path = "token rotate", .why = "Forgejo has no atomic token rotation endpoint" },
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

pub fn isCommand(name: []const u8) bool {
    if (common.eql(name, "help") or common.eql(name, "shim")) return true;
    for (recorded.commands) |c| if (c.below("") != null and (common.eql(c.path, name) or surface.contains(c.aliases, name))) return true;
    return false;
}

pub fn shared(argv: []const []const u8) bool {
    if (argv.len == 0) return false;
    const cmd = argv[0];
    if (surface.contains(&.{ "shim", "help", "--version", "-V" }, cmd)) return true;
    if (argv.len < 2) return false;
    if (common.eql(cmd, "auth")) return common.eql(argv[1], "git-credential");
    if (common.eql(cmd, "config")) return surface.contains(&.{ "list", "unset" }, argv[1]);
    return common.eql(cmd, "completion") and !std.mem.startsWith(u8, argv[1], "-");
}

fn help(ctx: *Ctx, w: *std.Io.Writer, inv: *const Tool.Invocation) !void {
    if (inv.command == null or common.eql(inv.path(), "config")) {
        var tree = try commandTree(ctx);
        tree.name = tool.name;
        const path = try cli.resolve(ctx.alloc, &tree, if (inv.command == null) &.{} else &.{"config"});
        return cli.writeHelp(w, path.path);
    }
    const visible = try supported(ctx);
    var grammar = tool.grammar;
    grammar.surface = &visible;
    const cmd = visible.find(inv.path());
    if (inv.command != null and cmd == null) {
        for (tool.refusals) |r| if (common.eql(r.path, inv.path()) or (std.mem.startsWith(u8, inv.path(), r.path) and inv.path()[r.path.len] == ' ')) return w.print("{s}\n", .{r.why});
        return w.writeAll("No commands in this group are available on Forgejo.\n");
    }
    try surface.writeHelp(w, tool.name, grammar, cmd);
    if (std.mem.startsWith(u8, inv.path(), "stack ")) {
        const key = inv.path()["stack ".len..];
        for (@import("../cmd/stack.zig").command.subs) |sub| if (common.eql(sub.name, key)) {
            try w.print("\n{s}\n", .{sub.summary});
            if (sub.usage.len != 0) try w.print("Arguments  {s}\n", .{sub.usage});
        };
    }
}

pub fn commandTree(ctx: *Ctx) !cli.Command {
    const visible = try supported(ctx);
    return .{ .name = "smith", .summary = "Work with Forgejo using glab commands.", .flags = app.root.flags, .subs = try children(ctx, &visible, "") };
}

fn summary(path: []const u8) []const u8 {
    const groups = .{
        .{ "mr", "Work with Forgejo pull requests as merge requests." },
        .{ "ci", "Inspect and manage Actions runs and jobs." },
        .{ "user", "Show your Forgejo activity." },
        .{ "packages", "Manage packages linked to a repository." },
        .{ "deploy-key", "Manage repository deploy keys." },
        .{ "version", "Show the glab compatibility version." },
        .{ "completion", "Generate shell completions for smith." },
        .{ "config", "Read or change smith preferences, including the default mode." },
        .{ "config path", "Print the path of smith's preferences." },
    };
    inline for (groups) |pair| if (common.eql(path, pair[0])) return pair[1];
    for (app.root.subs) |group| {
        if (common.eql(path, group.name)) return group.summary;
        if (std.mem.startsWith(u8, path, group.name) and path.len > group.name.len and path[group.name.len] == ' ') {
            for (group.subs) |sub| if (common.eql(path[group.name.len + 1 ..], sub.name)) return sub.summary;
        }
    }
    return "";
}

fn usage(ctx: *Ctx, c: surface.Command) ![]const u8 {
    if (std.mem.startsWith(u8, c.path, "stack ")) {
        for (@import("../cmd/stack.zig").command.subs) |sub| if (common.eql(sub.name, c.path[6..])) return sub.usage;
    }
    var parts: std.ArrayList([]const u8) = .empty;
    for (0..c.min) |_| try parts.append(ctx.alloc, "<arg>");
    if (c.max) |max| {
        for (c.min..max) |_| try parts.append(ctx.alloc, "[<arg>]");
    } else try parts.append(ctx.alloc, "[<arg>...]");
    return std.mem.join(ctx.alloc, " ", parts.items);
}

fn children(ctx: *Ctx, visible: *const surface.Surface, parent: []const u8) ![]const cli.Command {
    var subs: std.ArrayList(cli.Command) = .empty;
    for (visible.commands) |c| {
        const name = c.below(parent) orelse continue;
        var flags: std.ArrayList(cli.Flag) = .empty;
        for (c.flags) |f| try flags.append(ctx.alloc, .{ .long = f.long, .short = f.short, .value = if (f.kind == .none) null else "value", .help = "" });
        try subs.append(ctx.alloc, .{ .name = name, .summary = summary(c.path), .usage = try usage(ctx, c), .flags = flags.items, .subs = try children(ctx, visible, c.path) });
    }
    if (parent.len == 0) {
        try subs.append(ctx.alloc, @import("../cmd/shim.zig").command);
        try subs.append(ctx.alloc, @import("../cmd/help.zig").command);
    } else {
        for (app.root.subs) |group| {
            if (!common.eql(parent, group.name)) continue;
            for (group.subs) |sub| {
                if (shared(&.{ parent, sub.name })) try subs.append(ctx.alloc, sub);
            }
        }
    }
    return subs.items;
}

fn complete(ctx: *Ctx, inv: *const Tool.Invocation) !u8 {
    const shell = try common.choice(ctx, inv, "shell", &.{ "bash", "zsh", "fish", "powershell" });
    return @import("../cmd/completion.zig").generate(ctx, shell, !inv.on("no-desc"));
}
