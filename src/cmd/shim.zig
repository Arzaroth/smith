//! Installs smith under the name `gt`, for tools that only know Gitea's CLI.
const std = @import("std");
const Dir = std.Io.Dir;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const platform = @import("../platform.zig");

const dir_flag: cli.Flag = .{ .long = "dir", .value = "path", .help = "Where gt goes (default: next to smith, or ~/.local/bin when that is not writable)" };

pub const command: cli.Command = .{
    .name = "shim",
    .summary = "Let tools that run gt, Gitea's CLI, use smith's logins (T3 Code does).",
    .subs = &.{
        .{
            .name = "install",
            .summary = "Install gt as a link to smith.",
            .flags = &.{ dir_flag, .{ .long = "force", .help = "Install even when another gt is already on PATH" } },
            .run = install,
        },
        .{
            .name = "uninstall",
            .summary = "Remove the gt link.",
            .flags = &.{dir_flag},
            .run = uninstall,
        },
    },
};

const State = enum { absent, ours, foreign };

fn install(ctx: *Ctx, args: *const cli.Args) !u8 {
    if (platform.windows) return ctx.fail("smith shim is not supported on Windows yet", .{});
    const smith = try ctx.ownPath();
    const dir = try chosenDir(ctx, args, smith);
    const link = try std.fs.path.join(ctx.alloc, &.{ dir, "gt" });
    if (try state(ctx, link) == .foreign) return ctx.fail("{s} already exists and is not smith's; move it away first", .{link});
    if (!args.has("force")) if (try onPath(ctx, .foreign)) |other|
        return ctx.fail("another gt is installed: {s}; pass --force to install smith's as well", .{other});

    Dir.cwd().createDirPath(ctx.io, dir) catch |e| return ctx.fail("cannot create {s}: {t}", .{ dir, e });
    if (try state(ctx, link) == .ours) Dir.cwd().deleteFile(ctx.io, link) catch |e| return ctx.fail("cannot replace {s}: {t}", .{ link, e });
    Dir.cwd().symLink(ctx.io, smith, link, .{}) catch |e| return ctx.fail("cannot create {s}: {t}", .{ link, e });
    try ctx.out.print("✓ Installed {s} -> {s}\n", .{ link, smith });

    const found = try platform.findOnPath(ctx.alloc, ctx.io, ctx.env, "gt");
    if (found == null) {
        try ctx.err.print("! {s} is not on your PATH; add it for other tools to find gt\n", .{dir});
    } else if (try state(ctx, found.?) != .ours) {
        try ctx.err.print("! {s} comes first on your PATH, so that is the gt tools will run\n", .{found.?});
    }
    return 0;
}

fn uninstall(ctx: *Ctx, args: *const cli.Args) !u8 {
    const found = if (args.get("dir") == null) try onPath(ctx, .ours) else null;
    const path = found orelse try std.fs.path.join(ctx.alloc, &.{ try chosenDir(ctx, args, try ctx.ownPath()), "gt" });
    switch (try state(ctx, path)) {
        .absent => return ctx.fail("no gt shim at {s}", .{path}),
        .foreign => return ctx.fail("{s} is not smith's; leaving it alone", .{path}),
        .ours => {},
    }
    Dir.cwd().deleteFile(ctx.io, path) catch |e| return ctx.fail("cannot remove {s}: {t}", .{ path, e });
    try ctx.out.print("✓ Removed {s}\n", .{path});
    return 0;
}

fn chosenDir(ctx: *Ctx, args: *const cli.Args, smith: []const u8) ![]const u8 {
    if (args.get("dir")) |d| return d;
    const beside = std.fs.path.dirname(smith) orelse ".";
    if (Dir.cwd().access(ctx.io, beside, .{ .write = true })) |_| return beside else |_| {}
    const home = platform.home(ctx.env) orelse return ctx.fail("HOME is not set; pass --dir", .{});
    return std.fs.path.join(ctx.alloc, &.{ home, ".local", "bin" });
}

/// A link to this binary, or to any file named smith, is ours; a dangling
/// one too, as smith may have moved since.
fn state(ctx: *Ctx, path: []const u8) !State {
    var buf: [Dir.max_path_bytes]u8 = undefined;
    const len = Dir.cwd().readLink(ctx.io, path, &buf) catch |e| return switch (e) {
        error.FileNotFound, error.NotDir, error.AccessDenied => .absent,
        else => .foreign,
    };
    if (std.mem.eql(u8, std.fs.path.basename(buf[0..len]), "smith")) return .ours;
    const target = Dir.cwd().realPathFileAlloc(ctx.io, path, ctx.alloc) catch return .foreign;
    const exe = try std.process.executablePathAlloc(ctx.io, ctx.alloc);
    return if (std.mem.eql(u8, target, exe)) .ours else .foreign;
}

/// The first gt on `PATH` in the given state.
fn onPath(ctx: *Ctx, wanted: State) !?[]const u8 {
    var dirs = std.mem.tokenizeScalar(u8, ctx.getenv("PATH") orelse "", std.fs.path.delimiter);
    while (dirs.next()) |dir| {
        const path = try std.fs.path.join(ctx.alloc, &.{ dir, "gt" });
        if (try state(ctx, path) == wanted) return path;
    }
    return null;
}
