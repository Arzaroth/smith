//! Installs smith under the name of another CLI, for tools that only know
//! that one.
const builtin = @import("builtin");
const std = @import("std");
const Dir = std.Io.Dir;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const platform = @import("../platform.zig");
const Tool = @import("../shim/Tool.zig");
const launcher = @import("../shim/launcher.zig");

/// A copy of smith where links take a privilege. Tests set it.
pub var form: enum { link, copy } = if (platform.windows) .copy else .link;

const dir_flag: cli.Flag = .{ .long = "dir", .value = "path", .help = "Where it goes (default: next to smith, or ~/.local/bin when that is not writable)" };

pub const command: cli.Command = .{
    .name = "shim",
    .summary = "Stand in for gt (Gitea's CLI) or fj (forgejo-cli) with smith's logins.",
    .subs = &.{
        .{
            .name = "install",
            .summary = "Install gt or fj as a link to smith (on Windows, a small launcher for it).",
            .usage = "<gt|fj>",
            .flags = &.{ dir_flag, .{ .long = "force", .help = "Install even when the real one is already on PATH" } },
            .min_args = 1,
            .max_args = 1,
            .run = install,
        },
        .{
            .name = "uninstall",
            .summary = "Remove it.",
            .usage = "<gt|fj>",
            .flags = &.{dir_flag},
            .min_args = 1,
            .max_args = 1,
            .run = uninstall,
        },
        .{
            .name = "run",
            .summary = "Answer one command as gt or fj, without installing anything.",
            .usage = "<gt|fj> -- <args>",
            .min_args = 1,
            .max_args = 1,
            .passthrough = true,
            .run = runOnce,
        },
    },
};

const State = enum { absent, ours, foreign };

fn chosenTool(ctx: *Ctx, args: *const cli.Args) !*const Tool {
    const name = args.positionals[0];
    return Tool.byName(name) orelse {
        try ctx.err.print("smith stands in for gt and fj, not {s}\n", .{name});
        return error.Usage;
    };
}

fn runOnce(ctx: *Ctx, args: *const cli.Args) !u8 {
    return (try chosenTool(ctx, args)).run(ctx, args.passthrough);
}

fn install(ctx: *Ctx, args: *const cli.Args) !u8 {
    const name = (try chosenTool(ctx, args)).name;
    if (std.mem.eql(u8, name, "fj")) if (try fjLogins(ctx)) |path|
        return ctx.fail("{s} still holds fj's own logins, and tools that find an fj read them from there; move it away first", .{path});
    const smith = try ctx.ownPath();
    const dir = try chosenDir(ctx, args, smith);
    const link = try std.fs.path.join(ctx.alloc, &.{ dir, try fileName(ctx, name) });
    const before = try state(ctx, link);
    if (before == .foreign) return ctx.fail("{s} already exists and is not smith's; move it away first", .{link});
    if (!args.has("force")) if (try onPath(ctx, name, .foreign)) |other|
        return ctx.fail("another {s} is installed: {s}; pass --force to install smith's as well", .{ name, other });

    Dir.cwd().createDirPath(ctx.io, dir) catch |e| return ctx.fail("cannot create {s}: {t}", .{ dir, e });
    if (before == .ours) remove(ctx, link) catch |e| return ctx.fail("cannot replace {s}: {t}", .{ link, e });
    create(ctx, smith, link) catch |e| return ctx.fail("cannot create {s}: {t}", .{ link, e });
    try ctx.out.print("✓ Installed {s} -> {s}\n", .{ link, smith });

    const found = try platform.findOnPath(ctx.alloc, ctx.io, ctx.env, if (platform.windows) name else try fileName(ctx, name));
    if (found == null) {
        try ctx.err.print("! {s} is not on your PATH; add it for other tools to find {s}\n", .{ dir, name });
    } else if (try state(ctx, found.?) != .ours) {
        try ctx.err.print("! {s} comes first on your PATH, so that is the {s} tools will run\n", .{ found.?, name });
    }
    return 0;
}

fn uninstall(ctx: *Ctx, args: *const cli.Args) !u8 {
    const name = (try chosenTool(ctx, args)).name;
    const found = if (args.get("dir") == null) try onPath(ctx, name, .ours) else null;
    const path = found orelse try std.fs.path.join(ctx.alloc, &.{ try chosenDir(ctx, args, try ctx.ownPath()), try fileName(ctx, name) });
    switch (try state(ctx, path)) {
        .absent => return ctx.fail("no {s} shim at {s}", .{ name, path }),
        .foreign => return ctx.fail("{s} is not smith's; leaving it alone", .{path}),
        .ours => {},
    }
    remove(ctx, path) catch |e| return ctx.fail("cannot remove {s}: {t}", .{ path, e });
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

fn fileName(ctx: *Ctx, name: []const u8) ![]const u8 {
    return if (form == .copy) std.mem.concat(ctx.alloc, u8, &.{ name, ".exe" }) else name;
}

/// The sidecar goes first: a copy without one would pass for another's program.
fn create(ctx: *Ctx, smith: []const u8, path: []const u8) !void {
    if (form == .link) return Dir.cwd().symLink(ctx.io, smith, path, .{});
    const absolute = try std.fs.path.resolve(ctx.alloc, &.{smith});
    const sidecar: launcher.Sidecar = .{ .smith = absolute, .copy = try launcher.digest(ctx, smith) };
    try Dir.cwd().writeFile(ctx.io, .{ .sub_path = try launcher.sidecarPath(ctx.alloc, path), .data = try sidecar.text(ctx.alloc) });
    try Dir.cwd().copyFile(smith, Dir.cwd(), path, ctx.io, .{});
}

/// The copy goes first: one that is running cannot be deleted, and keeps its
/// sidecar then.
fn remove(ctx: *Ctx, path: []const u8) !void {
    if (form == .link) return Dir.cwd().deleteFile(ctx.io, path);
    Dir.cwd().deleteFile(ctx.io, path) catch |e| if (e != error.FileNotFound) return e;
    try Dir.cwd().deleteFile(ctx.io, try launcher.sidecarPath(ctx.alloc, path));
}

/// A copy is ours while it is the one its sidecar was written with. The
/// sidecar alone is what an interrupted install leaves.
fn copyState(ctx: *Ctx, path: []const u8) !State {
    const there = if (Dir.cwd().access(ctx.io, path, .{})) |_| true else |err| if (err == error.FileNotFound) false else return .foreign;
    if (!std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".exe")) return if (there) .foreign else .absent;
    const sidecar = try launcher.read(ctx, path) orelse {
        const other = if (Dir.cwd().access(ctx.io, try launcher.sidecarPath(ctx.alloc, path), .{})) |_| true else |err| if (err == error.FileNotFound) false else return .foreign;
        return if (there or other) .foreign else .absent;
    };
    if (!there) return .ours;
    const copy = launcher.digest(ctx, path) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else .foreign;
    return if (std.mem.eql(u8, copy, sidecar.copy)) .ours else .foreign;
}

/// A link to this binary, or to any file named smith, is ours; a dangling
/// one too, as smith may have moved since.
fn state(ctx: *Ctx, path: []const u8) !State {
    if (form == .copy) return copyState(ctx, path);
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

/// The first program called `name` on `PATH` in the given state.
fn onPath(ctx: *Ctx, name: []const u8, wanted: State) !?[]const u8 {
    var dirs = std.mem.tokenizeScalar(u8, ctx.getenv("PATH") orelse "", std.fs.path.delimiter);
    const extensions: []const []const u8 = if (form == .copy) &.{ ".com", ".exe", ".bat", ".cmd" } else &.{""};
    while (dirs.next()) |dir| for (extensions) |extension| {
        const path = try std.fmt.allocPrint(ctx.alloc, "{s}{c}{s}{s}", .{ dir, std.fs.path.sep, name, extension });
        if (try state(ctx, path) == wanted) return path;
    };
    return null;
}

/// The file fj keeps its logins in, when it lists any or cannot be read.
fn fjLogins(ctx: *Ctx) !?[]const u8 {
    for (try fjKeyFiles(ctx)) |path| {
        const text = Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(1 << 20)) catch |e| switch (e) {
            error.FileNotFound, error.NotDir => continue,
            else => return path,
        };
        const keys = std.json.parseFromSliceLeaky(struct { hosts: std.json.ArrayHashMap(std.json.Value) }, ctx.alloc, text, .{ .ignore_unknown_fields = true }) catch return path;
        if (keys.hosts.map.count() > 0) return path;
    }
    return null;
}

fn fjKeyFiles(ctx: *Ctx) ![]const []const u8 {
    var files: std.ArrayList([]const u8) = .empty;
    if (platform.windows) {
        const roaming = ctx.getenv("APPDATA") orelse return files.items;
        for ([_][]const u8{ "forgejo-cli", "Cyborus" }) |maker|
            try files.append(ctx.alloc, try std.fs.path.join(ctx.alloc, &.{ roaming, maker, "forgejo-cli", "data", "keys.json" }));
        return files.items;
    }
    const home = platform.home(ctx.env) orelse return files.items;
    if (builtin.os.tag == .macos) {
        for ([_][]const u8{ "forgejo-cli.forgejo-cli", "Cyborus.forgejo-cli" }) |project|
            try files.append(ctx.alloc, try std.fs.path.join(ctx.alloc, &.{ home, "Library", "Application Support", project, "keys.json" }));
        return files.items;
    }
    const xdg = ctx.getenv("XDG_DATA_HOME") orelse "";
    const data = if (std.fs.path.isAbsolute(xdg)) xdg else try std.fs.path.join(ctx.alloc, &.{ home, ".local", "share" });
    try files.append(ctx.alloc, try std.fs.path.join(ctx.alloc, &.{ data, "forgejo-cli", "keys.json" }));
    return files.items;
}
