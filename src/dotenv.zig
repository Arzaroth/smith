//! `NAME=value` files: comments, an optional `export`, and quoted values,
//! which may span lines.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Entry = struct { name: []const u8, value: []const u8 };

const blank = " \t\r\x0b\x0c";

/// `problem` says what is wrong with the file on `error.InvalidDotenv`.
pub fn parse(alloc: Allocator, text: []const u8, problem: *[]const u8) error{ InvalidDotenv, OutOfMemory }![]const Entry {
    var entries: std.ArrayList(Entry) = .empty;
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        const line = std.mem.trimStart(u8, raw, blank);
        if (line.len == 0 or line[0] == '#') continue;
        const pair = if (std.mem.startsWith(u8, line, "export ")) line["export ".len..] else line;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse 0;
        const name = std.mem.trim(u8, pair[0..eq], blank);
        if (name.len == 0) return invalid(alloc, problem, "line {d}: use NAME=value", .{number});
        if ((try names.getOrPut(alloc, try std.ascii.allocUpperString(alloc, name))).found_existing)
            return invalid(alloc, problem, "line {d}: {s} is given more than once", .{ number, name });
        const value = std.mem.trimStart(u8, pair[eq + 1 ..], blank);
        if (value.len > 0 and (value[0] == '"' or value[0] == '\'')) {
            const start = number;
            var quoted: std.ArrayList(u8) = .empty;
            var part = withoutReturn(value[1..]);
            const end = while (true) {
                if (closing(part, value[0])) |i| break i;
                try quoted.appendSlice(alloc, part);
                try quoted.append(alloc, '\n');
                part = withoutReturn(lines.next() orelse return invalid(alloc, problem, "line {d}: unterminated quoted value", .{start}));
                number += 1;
            };
            const rest = std.mem.trim(u8, part[end + 1 ..], blank);
            if (rest.len == 0 or rest[0] == '#') {
                try quoted.appendSlice(alloc, part[0..end]);
                try entries.append(alloc, .{ .name = name, .value = if (value[0] == '"') try unescape(alloc, quoted.items) else quoted.items });
                continue;
            }
            if (number != start) return invalid(alloc, problem, "line {d}: unexpected text after quoted value", .{number});
        }
        try entries.append(alloc, .{ .name = name, .value = std.mem.trim(u8, uncommented(pair[eq + 1 ..]), blank) });
    }
    if (entries.items.len == 0) return invalid(alloc, problem, "no NAME=value lines", .{});
    return entries.items;
}

fn invalid(alloc: Allocator, problem: *[]const u8, comptime fmt: []const u8, args: anytype) error{ InvalidDotenv, OutOfMemory } {
    problem.* = try std.fmt.allocPrint(alloc, fmt, args);
    return error.InvalidDotenv;
}

fn withoutReturn(line: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
}

fn closing(s: []const u8, quote: u8) ?usize {
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (quote == '"' and s[i] == '\\') i += 1 else if (s[i] == quote) return i;
    }
    return null;
}

fn uncommented(value: []const u8) []const u8 {
    for (value, 0..) |c, i| if (c == '#' and i > 0 and (value[i - 1] == ' ' or value[i - 1] == '\t')) return value[0..i];
    return value;
}

fn unescape(alloc: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const next: u8 = if (s[i] == '\\' and i + 1 < s.len) s[i + 1] else 0;
        switch (next) {
            'n' => try out.append(alloc, '\n'),
            '"', '\\' => try out.append(alloc, next),
            else => {
                try out.append(alloc, s[i]);
                continue;
            },
        }
        i += 1;
    }
    return out.items;
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var problem: []const u8 = "";
    const got = try parse(a,
        \\# settings
        \\
        \\  export REGION = eu # the default
        \\URL=http://x/#top
        \\EMPTY= # replace me
        \\HASH=#literal
        \\SAID="a \"b\"\nc\t" # why
        \\RAW='x\n'
        \\KEY="one
        \\two"
        \\ODD="a" b
    , &problem);
    const expected = [_]Entry{
        .{ .name = "REGION", .value = "eu" },
        .{ .name = "URL", .value = "http://x/#top" },
        .{ .name = "EMPTY", .value = "" },
        .{ .name = "HASH", .value = "#literal" },
        .{ .name = "SAID", .value = "a \"b\"\nc\\t" },
        .{ .name = "RAW", .value = "x\\n" },
        .{ .name = "KEY", .value = "one\ntwo" },
        .{ .name = "ODD", .value = "\"a\" b" },
    };
    try std.testing.expectEqual(expected.len, got.len);
    for (expected, got) |e, g| {
        try std.testing.expectEqualStrings(e.name, g.name);
        try std.testing.expectEqualStrings(e.value, g.value);
    }
    for ([_][2][]const u8{
        .{ "A=1\nnonsense", "line 2: use NAME=value" },
        .{ "=1", "line 1: use NAME=value" },
        .{ "A=first\na=second", "line 2: a is given more than once" },
        .{ "A='b\nc", "line 1: unterminated quoted value" },
        .{ "A='b\nc' d", "line 2: unexpected text after quoted value" },
        .{ "# only this\r\n", "no NAME=value lines" },
    }) |bad| {
        try std.testing.expectError(error.InvalidDotenv, parse(a, bad[0], &problem));
        try std.testing.expectEqualStrings(bad[1], problem);
    }
}
