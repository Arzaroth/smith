//! What another CLI's command line accepts, as recorded from one of its
//! releases by `mise run upstream-pin`, and the parser that reads arguments
//! by it. Only the grammar lives here; what a command does is its tool's table.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const Surface = struct {
    version: []const u8,
    commands: []const Command,

    pub fn find(s: *const Surface, path: []const u8) ?*const Command {
        for (s.commands) |*c| if (std.mem.eql(u8, c.path, path)) return c;
        return null;
    }

    /// The command `word` names below `parent` ("" for the top).
    pub fn child(s: *const Surface, parent: []const u8, word: []const u8) ?*const Command {
        for (s.commands) |*c| {
            const name = c.below(parent) orelse continue;
            if (std.mem.eql(u8, name, word)) return c;
            for (c.aliases) |a| if (std.mem.eql(u8, a, word)) return c;
        }
        return null;
    }

    pub fn isGroup(s: *const Surface, path: []const u8) bool {
        for (s.commands) |c| if (c.below(path) != null) return true;
        return false;
    }
};

pub const FieldType = struct {
    type: ?[]const u8 = null,
    items: ?[]const u8 = null,
    format: ?[]const u8 = null,
    nullable: bool = false,
};

pub const Command = struct {
    path: []const u8,
    aliases: []const []const u8 = &.{},
    /// Does something itself; a command with subcommands may not.
    runs: bool = false,
    /// Arguments of its own. fj's `pr edit [PR] title` counts PR here, on
    /// `pr edit`. No maximum when null.
    min: u16 = 0,
    max: ?u16 = 0,
    flags: []const Flag = &.{},
    /// The tool's global flags this command takes, beside those all take.
    inherits: []const []const u8 = &.{},
    json: []const []const u8 = &.{},
    types: []const FieldType = &.{},
    required: []const []const u8 = &.{},
    /// Takes `-- <args>` for git.
    gitflags: bool = false,

    /// Its name when it sits directly below `parent`.
    pub fn below(c: *const Command, parent: []const u8) ?[]const u8 {
        const name = if (parent.len == 0) c.path else blk: {
            if (c.path.len <= parent.len or !std.mem.startsWith(u8, c.path, parent) or c.path[parent.len] != ' ') return null;
            break :blk c.path[parent.len + 1 ..];
        };
        return if (std.mem.indexOfScalar(u8, name, ' ') == null) name else null;
    }
};

pub const Flag = struct {
    long: []const u8,
    short: ?u8 = null,
    kind: Kind,

    pub const Kind = enum { none, value, optional };
};

/// How the tool's argument library reads flags. Cobra (gt): a value may
/// start with `-`, booleans take `=false`, an optional value only follows
/// `=`. Clap (fj): the opposite of each, and arguments may come before a
/// subcommand.
pub const Dialect = enum { cobra, clap };

pub const Grammar = struct {
    surface: *const Surface,
    dialect: Dialect,
    globals: []const Flag,
    /// Global flags every command takes; the others need `inherits`.
    everywhere: []const []const u8,
};

pub const Invocation = struct {
    /// Null at the top, without a command.
    command: ?*const Command,
    /// Arguments given before the subcommand.
    leads: []const []const u8,
    positionals: []const []const u8,
    gitflags: []const []const u8,
    names: []const []const u8,
    values: []const []const u8,
    omitted: []const usize = &.{},
    help: bool,
    local_start: usize = 0,
    native: ?*const @import("../cli.zig").Args = null,

    pub fn path(inv: *const Invocation) []const u8 {
        return if (inv.command) |c| c.path else "";
    }

    pub fn given(inv: *const Invocation, long: []const u8) bool {
        for (inv.names) |n| if (std.mem.eql(u8, n, long)) return true;
        return false;
    }

    /// The last value given.
    pub fn get(inv: *const Invocation, long: []const u8) ?[]const u8 {
        var i = inv.names.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, inv.names[i], long)) return inv.values[i];
        }
        return null;
    }

    /// Whether a flag was last given without its optional value.
    pub fn bare(inv: *const Invocation, long: []const u8) bool {
        var i = inv.names.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, inv.names[i], long)) return std.mem.indexOfScalar(usize, inv.omitted, i) != null;
        }
        return false;
    }

    /// Whether a flag without a value is on (`--x`, not `--x=false`).
    pub fn on(inv: *const Invocation, long: []const u8) bool {
        return std.mem.eql(u8, inv.get(long) orelse return false, "true");
    }

    pub fn arg(inv: *const Invocation, i: usize) ?[]const u8 {
        return if (i < inv.positionals.len) inv.positionals[i] else null;
    }
};

pub const Error = error{ Usage, OutOfMemory };

fn usage(err: *Writer, comptime fmt: []const u8, args: anytype) Error {
    err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

pub fn parse(alloc: Allocator, g: Grammar, argv: []const []const u8, err: *Writer) Error!Invocation {
    var p: Parser = .{ .alloc = alloc, .g = g, .argv = argv, .err = err };
    while (p.i < argv.len) {
        const a = argv[p.i];
        p.i += 1;
        if (std.mem.eql(u8, a, "--")) {
            if (p.command != null and p.command.?.gitflags) p.gitflags = argv[p.i..] else try p.positionals.appendSlice(alloc, argv[p.i..]);
            break;
        }
        if (std.mem.startsWith(u8, a, "--")) {
            try p.long(a[2..]);
        } else if (a.len > 1 and a[0] == '-') {
            try p.shorts(a);
        } else try p.word(a);
        if (p.help) break;
    }
    return p.finish();
}

const Parser = struct {
    alloc: Allocator,
    g: Grammar,
    argv: []const []const u8,
    err: *Writer,
    i: usize = 0,
    command: ?*const Command = null,
    leads: []const []const u8 = &.{},
    positionals: std.ArrayList([]const u8) = .empty,
    gitflags: []const []const u8 = &.{},
    names: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList([]const u8) = .empty,
    globals: std.ArrayList([]const u8) = .empty,
    omitted: std.ArrayList(usize) = .empty,
    help: bool = false,
    local_start: usize = 0,

    fn path(p: *const Parser) []const u8 {
        return if (p.command) |c| c.path else "";
    }

    const Found = struct { flag: Flag, global: bool };

    fn find(p: *const Parser, name: []const u8, short: ?u8) ?Found {
        if (p.command) |c| if (match(c.flags, name, short)) |f| return .{ .flag = f, .global = false };
        return .{ .flag = match(p.g.globals, name, short) orelse return null, .global = true };
    }

    fn match(flags: []const Flag, name: []const u8, short: ?u8) ?Flag {
        for (flags) |f| if (if (short) |s| f.short == s else std.mem.eql(u8, f.long, name)) return f;
        return null;
    }

    fn record(p: *Parser, f: Found, value: []const u8) !void {
        if (p.g.dialect == .clap) {
            const name = f.flag.long;
            if (std.mem.eql(u8, name, "style") and (p.command != null or !contains(&.{ "fancy", "minimal" }, value)))
                return usage(p.err, "use --style fancy or --style minimal before the command", .{});
            const previous = if (f.global) p.globals.items else p.names.items[p.local_start..];
            if (contains(previous, name) and !contains(&.{ "add", "rm", "attach", "inputs", "team" }, name))
                return usage(p.err, "--{s} cannot be used more than once", .{name});
        }
        try p.names.append(p.alloc, f.flag.long);
        try p.values.append(p.alloc, value);
        if (f.global) try p.globals.append(p.alloc, f.flag.long);
    }

    fn long(p: *Parser, body: []const u8) Error!void {
        const eq = std.mem.indexOfScalar(u8, body, '=');
        const name = if (eq) |e| body[0..e] else body;
        const f = p.find(name, null) orelse {
            if (std.mem.eql(u8, body, "help")) {
                p.help = true;
                return;
            }
            return usage(p.err, "unknown flag: --{s}", .{name});
        };
        const attached = if (eq) |e| body[e + 1 ..] else null;
        return p.take(f, attached);
    }

    fn shorts(p: *Parser, a: []const u8) Error!void {
        var j: usize = 1;
        while (j < a.len) : (j += 1) {
            const f = p.find("", a[j]) orelse {
                if (a[j] == 'h') {
                    p.help = true;
                    return;
                }
                return usage(p.err, "unknown flag: -{c} in {s}", .{ a[j], a });
            };
            const rest = a[j + 1 ..];
            const eq = rest.len > 0 and rest[0] == '=';
            if (f.flag.kind != .none or eq)
                return p.take(f, if (eq) rest[1..] else if (rest.len > 0) rest else null);
            try p.record(f, "true");
        }
    }

    fn take(p: *Parser, f: Found, attached: ?[]const u8) Error!void {
        const name = f.flag.long;
        switch (f.flag.kind) {
            .none => {
                const v = attached orelse return p.record(f, "true");
                if (p.g.dialect == .clap) return usage(p.err, "--{s} takes no value", .{name});
                return p.record(f, if (boolean(v) orelse return usage(p.err, "--{s} takes true or false, not \"{s}\"", .{ name, v })) "true" else "false");
            },
            .value => {
                if (attached) |v| return p.record(f, v);
                if (p.i >= p.argv.len or (p.g.dialect == .clap and looksLikeFlag(p.argv[p.i])))
                    return usage(p.err, "flag needs an argument: --{s}", .{name});
                p.i += 1;
                return p.record(f, p.argv[p.i - 1]);
            },
            .optional => {
                if (attached) |v| return p.record(f, v);
                if (p.g.dialect == .cobra or p.i >= p.argv.len or looksLikeFlag(p.argv[p.i])) {
                    try p.omitted.append(p.alloc, p.names.items.len);
                    return p.record(f, "");
                }
                p.i += 1;
                return p.record(f, p.argv[p.i - 1]);
            },
        }
    }

    fn word(p: *Parser, a: []const u8) Error!void {
        const s = p.g.surface;
        if (p.positionals.items.len == 0 or p.g.dialect == .clap) {
            if (s.child(p.path(), a)) |next| {
                if (p.positionals.items.len > 0) p.leads = try p.positionals.toOwnedSlice(p.alloc);
                if (p.command) |c| if (p.g.dialect == .clap and p.leads.len < c.min)
                    return usage(p.err, "{s} needs an argument before {s}", .{ c.path, a });
                p.local_start = p.names.items.len;
                p.command = next;
                return;
            }
        }
        const group = s.isGroup(p.path());
        const room = if (p.command) |c| c.max == null or p.positionals.items.len < c.max.? else false;
        if (group and !room) return usage(p.err, "unknown command \"{s}\"{s}{s}", .{ a, if (p.command != null) " for " else "", p.path() });
        try p.positionals.append(p.alloc, a);
    }

    fn finish(p: *Parser) Error!Invocation {
        const inv: Invocation = .{
            .command = p.command,
            .leads = p.leads,
            .positionals = p.positionals.items,
            .gitflags = p.gitflags,
            .names = p.names.items,
            .values = p.values.items,
            .omitted = p.omitted.items,
            .help = p.help,
            .local_start = p.local_start,
        };
        const c = p.command orelse return inv;
        if (p.help or !c.runs) return inv;
        for (p.globals.items) |name| if (!contains(p.g.everywhere, name) and !contains(c.inherits, name))
            return usage(p.err, "{s} does not take --{s}", .{ c.path, name });
        for (c.required) |name| if (!inv.given(name))
            return usage(p.err, "{s} needs --{s}", .{ c.path, name });
        const n = inv.positionals.len;
        if (n < c.min) return usage(p.err, "{s} needs {s}{d} argument{s}, got {d}", .{ c.path, if (c.max == c.min) "" else "at least ", c.min, if (c.min == 1) "" else "s", n });
        if (c.max) |max| if (n > max) return usage(p.err, "unexpected argument: {s}", .{inv.positionals[max]});
        return inv;
    }
};

pub fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn looksLikeFlag(s: []const u8) bool {
    return s.len > 1 and s[0] == '-';
}

/// pflag's spellings of a boolean.
pub fn boolean(v: []const u8) ?bool {
    if (contains(&.{ "1", "t", "T", "true", "TRUE", "True" }, v)) return true;
    if (contains(&.{ "0", "f", "F", "false", "FALSE", "False" }, v)) return false;
    return null;
}

pub fn writeHelp(w: *Writer, tool: []const u8, g: Grammar, command: ?*const Command) !void {
    const path = if (command) |c| c.path else "";
    try w.print("USAGE\n  {s}{s}{s}", .{ tool, if (path.len > 0) " " else "", path });
    if (command) |c| {
        for (0..c.min) |_| try w.writeAll(" <arg>");
        if (c.max) |max| {
            for (c.min..max) |_| try w.writeAll(" [<arg>]");
        } else try w.writeAll(" [<arg>...]");
    }
    const group = g.surface.isGroup(path);
    try w.writeAll(if (group) " <command> [flags]\n\nCOMMANDS\n" else " [flags]\n");
    if (group) for (g.surface.commands) |c| if (c.below(path)) |name| try w.print("  {s}\n", .{name});
    try w.writeAll("\nFLAGS\n");
    if (command) |c| for (c.flags) |f| try writeFlag(w, f);
    for (g.globals) |f| if (contains(g.everywhere, f.long) or (command != null and contains(command.?.inherits, f.long))) try writeFlag(w, f);
    try w.writeAll("      --help\n");
    if (command) |c| if (c.json.len > 0) {
        try w.writeAll("\nJSON FIELDS\n ");
        for (c.json) |name| try w.print(" {s}", .{name});
        try w.writeByte('\n');
    };
}

fn writeFlag(w: *Writer, f: Flag) !void {
    if (f.short) |s| try w.print("  -{c}, ", .{s}) else try w.writeAll("      ");
    try w.print("--{s}{s}\n", .{ f.long, switch (f.kind) {
        .none => "",
        .value => " <value>",
        .optional => " [<value>]",
    } });
}

const testing = std.testing;

const sample: Surface = .{ .version = "1", .commands = &.{
    .{ .path = "issue" },
    .{ .path = "issue close", .runs = true, .min = 1, .max = null, .flags = &.{.{ .long = "comment", .short = 'c', .kind = .optional }}, .inherits = &.{"repo"} },
    .{ .path = "issue comment", .runs = true, .min = 1, .max = 1, .flags = &.{.{ .long = "body", .short = 'b', .kind = .value }} },
    .{ .path = "issue comment create", .aliases = &.{"add"}, .runs = true, .min = 1, .max = 1 },
    .{ .path = "pr" },
    .{ .path = "pr edit", .max = 1 },
    .{ .path = "pr edit title", .runs = true, .max = 1, .flags = &.{.{ .long = "draft", .short = 'd', .kind = .none }} },
} };

fn parseAs(arena: Allocator, dialect: Dialect, argv: []const []const u8) Error!Invocation {
    var discard: Writer.Discarding = .init(&.{});
    return parse(arena, .{
        .surface = &sample,
        .dialect = dialect,
        .globals = &.{ .{ .long = "repo", .short = 'R', .kind = .value }, .{ .long = "host", .kind = .value } },
        .everywhere = &.{"host"},
    }, argv, &discard.writer);
}

test "cobra: global flags anywhere, aliases, and a group that runs itself" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const close = try parseAs(a, .cobra, &.{ "-R", "o/r", "issue", "close", "1", "--host=x", "2" });
    try testing.expectEqualStrings("issue close", close.path());
    try testing.expectEqualStrings("o/r", close.get("repo").?);
    try testing.expectEqual(2, close.positionals.len);
    try testing.expectEqualStrings("issue comment", (try parseAs(a, .cobra, &.{ "issue", "comment", "5", "-b=x" })).path());
    try testing.expectEqualStrings("issue comment create", (try parseAs(a, .cobra, &.{ "issue", "comment", "add", "5" })).path());
    for ([_][]const []const u8{
        &.{"nope"},
        &.{ "issue", "nope" },
        &.{ "issue", "close" },
        &.{ "issue", "comment", "5", "6" },
        &.{ "issue", "comment", "5", "-R", "o/r" },
        &.{ "issue", "comment", "5", "--nope" },
        &.{ "issue", "comment", "5", "-b" },
        &.{ "pr", "edit", "title", "--draft=maybe" },
    }) |argv| try testing.expectError(error.Usage, parseAs(a, .cobra, argv));
}

test "the dialects read optional values, booleans and dashes their own way" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const spaced = &.{ "issue", "close", "1", "-c", "bye" };
    try testing.expectEqual(2, (try parseAs(a, .cobra, spaced)).positionals.len);
    try testing.expectEqualStrings("bye", (try parseAs(a, .clap, spaced)).get("comment").?);
    const bare = try parseAs(a, .clap, &.{ "issue", "close", "1", "-c" });
    try testing.expect(bare.bare("comment"));
    try testing.expectEqualStrings("", bare.get("comment").?);
    try testing.expect(!(try parseAs(a, .clap, &.{ "issue", "close", "1", "-c", "" })).bare("comment"));

    const empty_last = try parseAs(a, .cobra, &.{ "issue", "close", "1", "-c", "--comment=" });
    try testing.expect(!empty_last.bare("comment"));
    const bare_last = try parseAs(a, .cobra, &.{ "issue", "close", "1", "--comment=", "-c" });
    try testing.expect(bare_last.bare("comment"));

    const dashed = &.{ "issue", "comment", "5", "--body", "-x" };
    try testing.expectEqualStrings("-x", (try parseAs(a, .cobra, dashed)).get("body").?);
    try testing.expectError(error.Usage, parseAs(a, .clap, dashed));

    const off = &.{ "pr", "edit", "title", "--draft=false" };
    const draft = try parseAs(a, .cobra, off);
    try testing.expect(draft.given("draft") and !draft.on("draft"));
    try testing.expectError(error.Usage, parseAs(a, .clap, off));
}

test "clap: an argument may come before the subcommand" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try parseAs(a, .clap, &.{ "pr", "edit", "5", "title", "New" });
    try testing.expectEqualStrings("pr edit title", inv.path());
    try testing.expectEqualStrings("5", inv.leads[0]);
    try testing.expectEqualStrings("New", inv.arg(0).?);
    try testing.expectEqual(0, (try parseAs(a, .clap, &.{ "pr", "edit", "title" })).leads.len);
    try testing.expectError(error.Usage, parseAs(a, .clap, &.{ "pr", "edit", "5", "6" }));
}
