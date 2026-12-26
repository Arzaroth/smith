//! Another CLI smith answers as: its recorded grammar, what smith does for
//! each of its commands, and its exit codes. Its aliases, preferences and
//! help are not smith's. A command without an answer, and a flag an answer
//! does not list, are refused: acting without one would be acting wrongly.
const Tool = @This();

const std = @import("std");
const api = @import("../api.zig");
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
/// Turns the arguments of an alias the user made into what they stand for.
expand: ?*const fn (*Ctx, []const []const u8) anyerror![]const []const u8 = null,
/// Set to `json` in this variable, failures print as one JSON object.
error_format: ?[]const u8 = null,
help: ?*const fn (*Ctx, *std.Io.Writer, *const Invocation) anyerror!void = null,

pub const Answer = struct {
    path: []const u8,
    /// Every flag `run` honours, beside the ones handled here.
    takes: []const []const u8 = &.{},
    run: *const fn (*Ctx, *const Invocation) anyerror!u8,
    local_dry_run: bool = false,
};

/// Commands below `path` (or `path` itself) that will never have an answer.
pub const Refusal = struct { path: []const u8, why: []const u8 };

pub const Exit = struct { usage: u8, auth: u8, no_command: u8 };

/// Flags honoured here for every command.
const handled = [_][]const u8{ "cwd", "no-input", "style", "sudo", "debug", "interactive", "dry-run" };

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
    ctx.prompt_err = err;
    defer ctx.prompt_err = null;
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

pub fn execute(tool: *const Tool, ctx: *Ctx, given: []const []const u8) !u8 {
    const argv = if (tool.expand) |expand| try expand(ctx, given) else given;
    if (tool.grammar.dialect == .cobra and argv.len == 1 and std.mem.eql(u8, argv[0], "--version")) return tool.execute(ctx, &.{"version"});
    const inv = surface.parse(ctx.alloc, tool.grammar, argv, ctx.err) catch |e| {
        if (e == error.Usage) try ctx.err.flush();
        return e;
    };
    const runs = if (inv.command) |c| c.runs else false;
    if (inv.help or !runs) {
        const code = if (inv.help) 0 else tool.exit.no_command;
        const w = if (code == 0) ctx.out else ctx.err;
        if (tool.help) |help| {
            try help(ctx, w, &inv);
        } else {
            try w.print("smith answering as {s}, {s} {s}.\n\n", .{ tool.name, tool.title, tool.grammar.surface.version });
            try surface.writeHelp(w, tool.name, tool.grammar, inv.command);
        }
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
    if (inv.get("style")) |style| ctx.color = std.mem.eql(u8, style, "fancy");
    if (inv.get("cwd")) |dir| {
        const path_name = if (ctx.cwd != null and !std.fs.path.isAbsolute(dir)) try std.fs.path.join(ctx.alloc, &.{ ctx.cwd.?, dir }) else dir;
        var opened = std.Io.Dir.cwd().openDir(ctx.io, path_name, .{}) catch |e| return ctx.fail("cannot enter {s}: {t}", .{ dir, e });
        opened.close(ctx.io);
        ctx.started_in = ctx.cwd orelse ".";
        ctx.cwd = path_name;
    }
    if (inv.on("no-input")) ctx.prompts = false;
    if (inv.on("interactive") and !ctx.interactive()) {
        try ctx.err.writeAll("--interactive needs a terminal\n");
        return error.Usage;
    }
    if (inv.get("sudo")) |user| {
        if (user.len == 0 or std.mem.indexOfScalar(u8, user, ' ') != null) {
            try ctx.err.writeAll("invalid --sudo user\n");
            return error.Usage;
        }
    }
    if (inv.get("sudo")) |user| for (user) |ch| {
        if (std.ascii.isControl(ch)) {
            try ctx.err.writeAll("invalid --sudo user\n");
            return error.Usage;
        }
    };
    ctx.sudo = inv.get("sudo");
    ctx.debug = inv.on("debug");
    return if (inv.on("dry-run") and !answer.local_dry_run) rehearse(ctx, answer, &inv) else answer.run(ctx, &inv);
}

/// Runs the command with its writes withheld and prints those instead.
fn rehearse(ctx: *Ctx, answer: *const Answer, inv: *const Invocation) !u8 {
    var rehearsal: api.DryRun = .{};
    var discard: std.Io.Writer.Discarding = .init(&.{});
    const out = ctx.out;
    ctx.out = &discard.writer;
    ctx.dry_run = &rehearsal;
    defer ctx.dry_run = null;
    const result = answer.run(ctx, inv);
    ctx.out = out;
    const code = try result;
    if (code != 0) return code;
    if (inv.given("json") or inv.given("jq")) {
        ctx.template = null;
        var requests: std.json.Array = .init(ctx.alloc);
        for (rehearsal.requests.items) |r| {
            var item: std.json.ObjectMap = .empty;
            if (r.body) |b| try item.put(ctx.alloc, "body", try sortKeys(ctx.alloc, b));
            try item.put(ctx.alloc, "method", .{ .string = @tagName(r.method) });
            try item.put(ctx.alloc, "url", .{ .string = r.url });
            try requests.append(.{ .object = item });
        }
        var report: std.json.ObjectMap = .empty;
        try report.put(ctx.alloc, "dry_run", .{ .bool = true });
        try report.put(ctx.alloc, "requests", .{ .array = requests });
        ctx.jq = inv.get("jq");
        if (ctx.jq != null) {
            try api.printJson(ctx, std.json.Value{ .object = report });
        } else {
            try std.json.Stringify.value(std.json.Value{ .object = report }, .{}, ctx.out);
            try ctx.out.writeByte('\n');
        }
        return 0;
    }
    for (rehearsal.requests.items) |r| {
        try ctx.out.print("Dry run: would send {t} {s}", .{ r.method, r.url });
        if (r.body) |b| try ctx.out.print(" {s}", .{try std.json.Stringify.valueAlloc(ctx.alloc, b, .{})});
        try ctx.out.writeByte('\n');
    }
    return 0;
}

pub fn sortKeys(alloc: std.mem.Allocator, v: std.json.Value) !std.json.Value {
    switch (v) {
        .object => |o| {
            const keys = try alloc.dupe([]const u8, o.keys());
            std.mem.sort([]const u8, keys, {}, struct {
                fn before(_: void, a: []const u8, b: []const u8) bool {
                    return std.mem.lessThan(u8, a, b);
                }
            }.before);
            var out: std.json.ObjectMap = .empty;
            for (keys) |k| try out.put(alloc, k, try sortKeys(alloc, o.get(k).?));
            return .{ .object = out };
        },
        .array => |a| {
            var out: std.json.Array = .init(alloc);
            for (a.items) |item| try out.append(try sortKeys(alloc, item));
            return .{ .array = out };
        },
        else => return v,
    }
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
            if (surface.contains(c.inherits, name) or surface.contains(g.everywhere, name)) continue;
            for (c.flags) |f| if (std.mem.eql(u8, f.long, name)) continue :flags;
            // A group's own flags (`fj org --remote`) reach the commands below it.
            for (g.surface.commands) |group| if (covers(group.path, a.path)) {
                for (group.flags) |f| if (std.mem.eql(u8, f.long, name)) continue :flags;
            };
            @compileError(tool.name ++ " " ++ a.path ++ " has no flag --" ++ name);
        }
    }
    for (tool.refusals) |r| if (g.surface.find(r.path) == null) @compileError(tool.name ++ " has no command " ++ r.path);
    return tool;
}
