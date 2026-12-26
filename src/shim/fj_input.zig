//! What fj's commands read beside plain flags: typed values, files and
//! answers from standard input.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const common = @import("fj_common.zig");
const surface = @import("surface.zig");
const Invocation = surface.Invocation;

/// Every flag but `names`, for a command whose `--remote` is not the one
/// `common.place` looks for.
pub fn without(ctx: *Ctx, inv: *const Invocation, dropped: []const u8) !Invocation {
    var names: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (!std.mem.eql(u8, n, dropped)) {
        try names.append(ctx.alloc, n);
        try values.append(ctx.alloc, v);
    };
    var out = inv.*;
    out.names = names.items;
    out.values = values.items;
    return out;
}

pub fn every(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, flag)) try out.append(ctx.alloc, v);
    return out.items;
}

pub fn truth(ctx: *Ctx, what: []const u8, value: []const u8) !bool {
    if (std.mem.eql(u8, value, "true")) return true;
    if (std.mem.eql(u8, value, "false")) return false;
    return common.usage(ctx, "invalid value '{s}' for {s}: use true or false", .{ value, what });
}

pub fn boolean(ctx: *Ctx, inv: *const Invocation, flag: []const u8) !?bool {
    const value = inv.get(flag) orelse return null;
    return try truth(ctx, try std.fmt.allocPrint(ctx.alloc, "--{s}", .{flag}), value);
}

pub fn choice(ctx: *Ctx, inv: *const Invocation, flag: []const u8, allowed: []const []const u8) !?[]const u8 {
    const value = inv.get(flag) orelse return null;
    if (surface.contains(allowed, value)) return value;
    return common.usage(ctx, "invalid value '{s}' for --{s}: use one of {s}", .{ value, flag, try std.mem.join(ctx.alloc, ", ", allowed) });
}

pub fn number(ctx: *Ctx, inv: *const Invocation, flag: []const u8, default: u32) !u32 {
    const value = inv.get(flag) orelse return default;
    return std.fmt.parseInt(u32, value, 10) catch common.usage(ctx, "invalid value '{s}' for --{s}: use a number", .{ value, flag });
}

/// An absolute URL, with a path even when it was given none.
pub fn url(ctx: *Ctx, inv: *const Invocation, flag: []const u8) !?[]const u8 {
    const value = inv.get(flag) orelse return null;
    const uri = std.Uri.parse(value) catch return common.usage(ctx, "invalid value '{s}' for --{s}: not a URL", .{ value, flag });
    const bare = uri.host != null and uri.path.isEmpty() and uri.query == null and uri.fragment == null;
    return if (bare) try std.fmt.allocPrint(ctx.alloc, "{s}/", .{value}) else value;
}

/// A path the user gave, from the directory `--cwd` names.
pub fn path(ctx: *Ctx, given: []const u8) ![]const u8 {
    const dir = ctx.cwd orelse return given;
    return std.fs.path.resolve(ctx.alloc, &.{ dir, given });
}

pub fn read(ctx: *Ctx, given: []const u8) ![]const u8 {
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, try path(ctx, given), ctx.alloc, .limited(64 * 1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => ctx.fail("{s} does not exist", .{given}),
        else => ctx.fail("cannot read {s}: {t}", .{ given, e }),
    };
}

/// fj asks on standard output and reads whatever standard input is.
pub fn ask(ctx: *Ctx, question: []const u8, secret: bool) ![]const u8 {
    try ctx.out.writeAll(question);
    try ctx.out.flush();
    var discard: std.Io.Writer.Discarding = .init(&.{});
    const err = ctx.err;
    ctx.err = &discard.writer;
    defer ctx.err = err;
    const answer = if (secret) try ctx.promptSecret("") else try ctx.prompt("");
    if (secret and ctx.stdin_tty) try ctx.out.writeByte('\n');
    return answer;
}
