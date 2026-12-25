//! Another CLI smith answers as: its recorded grammar, what smith does for
//! each of its commands, and its exit codes. Its aliases, preferences and
//! help are not smith's. A command without an answer, and a flag an answer
//! does not list, are refused: acting without one would be acting wrongly.
const Tool = @This();

const std = @import("std");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const surface = @import("surface.zig");
pub const Invocation = surface.Invocation;

name: []const u8,
/// Its full name, for people.
title: []const u8,
grammar: surface.Grammar,
answers: []const Answer,
refusals: []const Refusal = &.{},
exit: Exit,
/// Set to `json` in this variable, failures print as one JSON object.
error_format: ?[]const u8 = null,

pub const Answer = struct {
    path: []const u8,
    /// Every flag `run` honours, beside the ones handled here.
    takes: []const []const u8 = &.{},
    run: *const fn (*Ctx, *const Invocation) anyerror!u8,
};

/// Commands below `path` (or `path` itself) that will never have an answer.
pub const Refusal = struct { path: []const u8, why: []const u8 };

pub const Exit = struct { usage: u8, auth: u8, no_command: u8 };

/// Flags honoured here for every command.
const handled = [_][]const u8{ "cwd", "no-input", "style" };

pub const all = [_]*const Tool{ &@import("gt.zig").tool, &@import("fj.zig").tool };

pub fn byName(name: []const u8) ?*const Tool {
    for (all) |t| if (std.mem.eql(u8, t.name, name)) return t;
    return null;
}

/// The tool whose name smith was started under, if any.
pub fn called(program: []const u8) ?*const Tool {
    for (all) |t| if (std.ascii.eqlIgnoreCase(std.fs.path.stem(program), t.name)) return t;
    return null;
}

pub fn run(tool: *const Tool, ctx: *Ctx, argv: []const []const u8) u8 {
    const variable = tool.error_format orelse return app.finish(ctx, tool.execute(ctx, argv), tool.exit.usage, tool.exit.auth);
    if (!std.mem.eql(u8, ctx.getenv(variable) orelse "", "json")) return app.finish(ctx, tool.execute(ctx, argv), tool.exit.usage, tool.exit.auth);

    var said: std.Io.Writer.Allocating = .init(ctx.alloc);
    const err = ctx.err;
    ctx.err = &said.writer;
    const code = app.finish(ctx, tool.execute(ctx, argv), tool.exit.usage, tool.exit.auth);
    ctx.err = err;
    writeFailure(err, code, said.written()) catch {};
    err.flush() catch {};
    return code;
}

/// The last line said is the failure; anything before it (the head `gt api
/// --include` prints) stays as it is.
fn writeFailure(err: *std.Io.Writer, code: u8, said: []const u8) !void {
    if (code == 0) return err.writeAll(said);
    const text = std.mem.trimEnd(u8, said, "\r\n");
    const start = if (std.mem.lastIndexOfScalar(u8, text, '\n')) |i| i + 1 else 0;
    try err.writeAll(said[0..start]);
    const kind = switch (code) {
        2 => "usage",
        3 => "canceled",
        4 => "authentication",
        5 => "unsuccessful",
        6 => "head_mismatch",
        8 => "pending",
        else => "failure",
    };
    try std.json.Stringify.value(.{ .@"error" = .{ .code = code, .kind = kind, .message = text[start..] } }, .{}, err);
    try err.writeByte('\n');
}

fn execute(tool: *const Tool, ctx: *Ctx, argv: []const []const u8) !u8 {
    if (argv.len == 1 and std.mem.eql(u8, argv[0], "--version")) return tool.execute(ctx, &.{"version"});
    const inv = surface.parse(ctx.alloc, tool.grammar, argv, ctx.err) catch |e| {
        if (e == error.Usage) try ctx.err.flush();
        return e;
    };
    const runs = if (inv.command) |c| c.runs else false;
    if (inv.help or !runs) {
        const code = if (inv.help) 0 else tool.exit.no_command;
        const w = if (code == 0) ctx.out else ctx.err;
        try w.print("smith answering as {s}, {s} {s}.\n\n", .{ tool.name, tool.title, tool.grammar.surface.version });
        try surface.writeHelp(w, tool.name, tool.grammar, inv.command);
        return code;
    }

    const path = inv.path();
    const answer = for (tool.answers) |*a| {
        if (std.mem.eql(u8, a.path, path)) break a;
    } else {
        for (tool.refusals) |r| if (covers(r.path, path)) {
            try ctx.err.print("{s} {s} is not available: {s}\n", .{ tool.name, path, r.why });
            return error.Usage;
        };
        try ctx.err.print("smith does not answer `{s} {s}` yet; see `smith --help` for its own commands\n", .{ tool.name, path });
        return error.Usage;
    };
    for (inv.names) |name| if (!surface.contains(answer.takes, name) and !surface.contains(&handled, name)) {
        try ctx.err.print("smith does not support --{s} of `{s} {s}` yet\n", .{ name, tool.name, path });
        return error.Usage;
    };
    if (inv.get("cwd")) |dir| ctx.cwd = dir;
    if (inv.on("no-input")) ctx.prompts = false;
    return answer.run(ctx, &inv);
}

fn covers(prefix: []const u8, path: []const u8) bool {
    return std.mem.startsWith(u8, path, prefix) and (path.len == prefix.len or path[prefix.len] == ' ');
}

/// How many of the tool's commands have no answer and no refusal yet.
pub fn pending(tool: *const Tool) usize {
    var n: usize = 0;
    commands: for (tool.grammar.surface.commands) |c| {
        if (!c.runs) continue;
        for (tool.answers) |a| if (std.mem.eql(u8, a.path, c.path)) continue :commands;
        for (tool.refusals) |r| if (covers(r.path, c.path)) continue :commands;
        n += 1;
    }
    return n;
}

/// Compile-time check that the table only names what the grammar has.
pub fn validate(comptime tool: Tool) Tool {
    @setEvalBranchQuota(1_000_000);
    const g = tool.grammar;
    for (tool.answers, 0..) |a, i| {
        const c = g.surface.find(a.path) orelse @compileError(tool.name ++ " has no command " ++ a.path);
        if (!c.runs) @compileError(tool.name ++ " " ++ a.path ++ " only groups commands");
        for (tool.answers[0..i]) |b| if (std.mem.eql(u8, a.path, b.path)) @compileError(a.path ++ " is answered twice");
        flags: for (a.takes) |name| {
            for (c.flags) |f| if (std.mem.eql(u8, f.long, name)) continue :flags;
            if (surface.contains(c.inherits, name) or surface.contains(g.everywhere, name)) continue;
            @compileError(tool.name ++ " " ++ a.path ++ " has no flag --" ++ name);
        }
    }
    for (tool.refusals) |r| if (g.surface.find(r.path) == null) @compileError(tool.name ++ " has no command " ++ r.path);
    return tool;
}
