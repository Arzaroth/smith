//! The command tree and dispatch, separate from process setup so tests can
//! drive a whole invocation.
const std = @import("std");
const build_options = @import("build_options");
const cli = @import("cli.zig");
const Ctx = @import("Ctx.zig");
const glab = @import("glab/glab.zig");
const settings = @import("settings.zig");

pub const version = build_options.version;

pub const root: cli.Command = .{
    .name = "smith",
    .summary = "Work with Forgejo from the command line.",
    .flags = &.{
        .{ .long = "mode", .value = "gh|glab", .help = "Choose the command syntax for this invocation (before the command)" },
        .{ .long = "version", .short = 'V', .help = "Show the version" },
    },
    .subs = &.{
        @import("cmd/auth.zig").command,
        @import("cmd/repo.zig").command,
        @import("cmd/issue.zig").command,
        @import("cmd/pr.zig").command,
        @import("cmd/run.zig").command,
        @import("cmd/release.zig").command,
        @import("cmd/branch.zig").command,
        @import("cmd/stack.zig").command,
        @import("cmd/tag.zig").command,
        @import("cmd/commit.zig").command,
        @import("cmd/label.zig").command,
        @import("cmd/milestone.zig").command,
        @import("cmd/project.zig").command,
        @import("cmd/time.zig").command,
        @import("cmd/package.zig").command,
        @import("cmd/workflow.zig").command,
        @import("cmd/secret.zig").secret_command,
        @import("cmd/secret.zig").variable_command,
        @import("cmd/runner.zig").command,
        @import("cmd/webhook.zig").command,
        @import("cmd/wiki.zig").command,
        @import("cmd/search.zig").command,
        @import("cmd/status.zig").command,
        @import("cmd/notification.zig").command,
        @import("cmd/key.zig").ssh_command,
        @import("cmd/key.zig").gpg_command,
        @import("cmd/organization.zig").org,
        @import("cmd/organization.zig").team,
        @import("cmd/organization.zig").admin,
        @import("cmd/shared.zig").command("activity", "[<user>]", "List account activity."),
        @import("cmd/user.zig").command,
        @import("cmd/settings.zig").alias_command,
        @import("cmd/settings.zig").config_command,
        @import("cmd/api.zig").command,
        @import("cmd/browse.zig").command,
        @import("cmd/shared.zig").command("doctor", "", "Check the connection, account and Git setup."),
        @import("cmd/completion.zig").command,
        @import("cmd/shim.zig").command,
        @import("cmd/help.zig").command,
    },
    .run = runRoot,
};

fn runRoot(ctx: *Ctx, args: *const cli.Args) !u8 {
    if (args.has("mode")) return ctx.fail("put --mode before the command", .{});
    if (args.has("version")) {
        try ctx.out.print("smith {s}\n", .{version});
        return 0;
    }
    try cli.writeHelp(ctx.out, &.{&root});
    return 0;
}

/// Runs one invocation (`argv` without the program name) and returns the exit code.
pub fn run(ctx: *Ctx, argv: []const []const u8) u8 {
    return finish(ctx, dispatch(ctx, argv), 1, 4);
}

/// Reports what went wrong, ends paging, and turns the result into an exit code.
pub fn finish(ctx: *Ctx, result: anyerror!u8, usage: u8, auth: u8) u8 {
    const code: u8 = result catch |e| switch (e) {
        error.Reported => 1,
        error.AuthRequired => auth,
        error.Usage => usage,
        error.Canceled => 3,
        error.WriteFailed => blk: {
            if (ctx.paged != null) break :blk 0;
            const closed = if (ctx.stdout_file) |f| (if (f.err) |why| why == error.BrokenPipe else false) else false;
            if (!closed) ctx.err.print("smith: cannot write the output\n", .{}) catch {};
            break :blk 1;
        },
        else => blk: {
            ctx.err.print("smith: {t}\n", .{e}) catch {};
            break :blk 1;
        },
    };
    const paged_ok = ctx.stopPager();
    ctx.out.flush() catch {};
    ctx.err.flush() catch {};
    return if (!paged_ok and code == 0) 1 else code;
}

fn selectMode(ctx: *Ctx, argv: []const []const u8, default: settings.Mode) ![]const []const u8 {
    ctx.mode = default;
    if (argv.len == 0) return argv;
    const separate = std.mem.eql(u8, argv[0], "--mode");
    if (!separate and !std.mem.startsWith(u8, argv[0], "--mode=")) return argv;
    if (separate and argv.len == 1) return ctx.fail("--mode requires gh or glab", .{});
    const value = if (separate) argv[1] else argv[0]["--mode=".len..];
    ctx.mode = std.meta.stringToEnum(settings.Mode, value) orelse return ctx.fail("invalid --mode \"{s}\", expected gh or glab", .{value});
    const rest = if (separate) argv[2..] else argv[1..];
    if (rest.len > 0 and (std.mem.eql(u8, rest[0], "--mode") or std.mem.startsWith(u8, rest[0], "--mode=")))
        return ctx.fail("pass --mode only once", .{});
    return rest;
}

fn dispatch(ctx: *Ctx, argv_in: []const []const u8) !u8 {
    const prefs = try settings.loadLenient(ctx);
    ctx.editor = prefs.editor;
    ctx.browser = prefs.browser;
    ctx.pager = prefs.pager;
    ctx.prompts = prefs.prompt != .disabled and ctx.getenv("SMITH_PROMPT_DISABLED") == null;
    const input = try selectMode(ctx, argv_in, prefs.mode orelse .gh);
    var argv = input;
    if (argv.len > 0 and argv[0].len > 0 and argv[0][0] != '-' and !isCommand(ctx.mode, argv[0])) {
        if (prefs.aliasFor(ctx.mode, argv[0])) |a| {
            if (std.mem.startsWith(u8, a.expansion, "!")) return shellAlias(ctx, a.expansion[1..], argv[1..]);
            argv = settings.expand(ctx.alloc, a.expansion, argv[1..]) catch |e| switch (e) {
                error.NotEnoughArguments => return ctx.fail("not enough arguments for alias {s}: {s}", .{ argv[0], a.expansion }),
                error.UnterminatedQuote => return ctx.fail("alias {s} has an unterminated quote: {s}", .{ argv[0], a.expansion }),
                else => |x| return x,
            };
            if (argv.len == 0) return ctx.fail("alias {s} expands to nothing", .{input[0]});
        }
    }
    if (ctx.mode == .glab and !glab.shared(argv)) return glab.tool.execute(ctx, argv);
    return execute(ctx, &root, argv);
}

pub fn execute(ctx: *Ctx, tree: *const cli.Command, argv: []const []const u8) !u8 {
    const r = try cli.resolve(ctx.alloc, tree, argv);
    const cmd = r.path[r.path.len - 1];
    const help_path = try helpPath(ctx, r.path);

    if (cmd.subs.len > 0 and r.rest.len > 0 and r.rest[0].len > 0 and r.rest[0][0] != '-') {
        try ctx.err.print("unknown command \"{s}\" for \"{s}\"\n\n", .{ r.rest[0], help_path });
        try cli.writeHelp(ctx.err, r.path);
        return 1;
    }
    if (cmd.run == null) {
        const asked = r.rest.len == 0 or std.mem.eql(u8, r.rest[0], "-h") or std.mem.eql(u8, r.rest[0], "--help");
        try cli.writeHelp(if (asked) ctx.out else ctx.err, r.path);
        return if (asked) 0 else 1;
    }

    var args = cli.parse(ctx.alloc, cmd, r.rest, ctx.err) catch |e| switch (e) {
        error.Help => {
            try cli.writeHelp(ctx.out, r.path);
            return 0;
        },
        error.Usage => {
            try ctx.err.print("\nRun '{s} --help' for usage.\n", .{help_path});
            return 1;
        },
        else => |x| return x,
    };
    if (cmd.pages) try ctx.startPager();
    ctx.jq = args.get("jq");
    ctx.template = args.get("template");
    if ((ctx.jq != null or ctx.template != null) and !args.has("json")) args = try args.with(ctx.alloc, "json", "");
    return cmd.run.?(ctx, &args) catch |e| switch (e) {
        error.Usage => {
            try ctx.err.print("Run '{s} --help' for usage.\n", .{help_path});
            return 1;
        },
        else => |x| return x,
    };
}

fn helpPath(ctx: *Ctx, path: []const *const cli.Command) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (path) |c| try names.append(ctx.alloc, c.name);
    return std.mem.join(ctx.alloc, " ", names.items);
}

fn isCommand(mode: settings.Mode, name: []const u8) bool {
    if (mode == .glab) return glab.isCommand(name);
    for (root.subs) |c| if (std.mem.eql(u8, c.name, name)) return true;
    return false;
}

/// Runs a `!` alias with sh, its arguments as $1, $2…
fn shellAlias(ctx: *Ctx, script: []const u8, args: []const []const u8) !u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(ctx.alloc, &.{ "sh", "-c", script, "smith-alias" });
    try argv.appendSlice(ctx.alloc, args);
    try ctx.out.flush();
    try ctx.err.flush();
    var child = ctx.spawn(.{ .argv = argv.items, .environ_map = ctx.env }) catch |e|
        return ctx.fail("cannot run sh: {t}", .{e});
    const term = try child.wait(ctx.io);
    return switch (term) {
        .exited => |code| code,
        else => 1,
    };
}
