//! Whether a text matches a regular expression in the syntax of Rust's regex
//! crate, which fj checks form fields with. Unicode classes are an error.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ InvalidRegex, OutOfMemory };

const Range = struct { low: u21, high: u21 };
const Set = struct { ranges: []const Range, not: bool = false };

const Op = union(enum) {
    set: Set,
    jump: usize,
    split: [2]usize,
    assert: Assertion,
    match,
};

const Assertion = enum { text_start, text_end, line_start, line_end, word_edge, word_inside };

const max_ops = 20_000;

const Flags = struct { ignore_case: bool = false, dot_newline: bool = false, multi_line: bool = false };

pub fn matches(alloc: Allocator, pattern: []const u8, text: []const u8) Error!bool {
    if (!std.unicode.utf8ValidateSlice(pattern) or !std.unicode.utf8ValidateSlice(text)) return error.InvalidRegex;
    const ascii = for (text) |ch| {
        if (!std.ascii.isAscii(ch)) break false;
    } else true;
    var c: Compiler = .{ .alloc = alloc, .pattern = pattern, .ascii = ascii };
    try c.alternatives();
    if (c.i < pattern.len) return error.InvalidRegex;
    try c.ops.append(alloc, .match);
    return run(alloc, c.ops.items, text);
}

const Compiler = struct {
    ascii: bool,
    remaining: usize = max_ops * 16,
    depth: usize = 0,
    alloc: Allocator,
    pattern: []const u8,
    i: usize = 0,
    ops: std.ArrayList(Op) = .empty,
    flags: Flags = .{},

    fn emit(c: *Compiler, op: Op) Error!void {
        if (c.ops.items.len >= max_ops) return error.InvalidRegex;
        try c.ops.append(c.alloc, op);
    }

    fn peek(c: *const Compiler) u8 {
        return if (c.i < c.pattern.len) c.pattern[c.i] else 0;
    }

    fn eat(c: *Compiler, s: []const u8) bool {
        if (!std.mem.startsWith(u8, c.pattern[c.i..], s)) return false;
        c.i += s.len;
        return true;
    }

    fn next(c: *Compiler) Error!u21 {
        if (c.i >= c.pattern.len) return error.InvalidRegex;
        const n = std.unicode.utf8ByteSequenceLength(c.pattern[c.i]) catch return error.InvalidRegex;
        defer c.i += n;
        return std.unicode.utf8Decode(c.pattern[c.i..][0..n]) catch error.InvalidRegex;
    }

    fn alternatives(c: *Compiler) Error!void {
        const flags = c.flags;
        defer c.flags = flags;
        var ends: std.ArrayList(usize) = .empty;
        var start = c.ops.items.len;
        while (true) {
            while (c.i < c.pattern.len and c.peek() != '|' and c.peek() != ')') try c.repeated();
            if (!c.eat("|")) break;
            try c.insert(start, .{ .split = .{ start + 1, c.ops.items.len + 2 } });
            try ends.append(c.alloc, c.ops.items.len);
            try c.emit(.{ .jump = 0 });
            start = c.ops.items.len;
        }
        for (ends.items) |e| c.ops.items[e] = .{ .jump = c.ops.items.len };
    }

    /// Puts `op` before the operations from `at` on, whose targets all lie
    /// among themselves or right after them.
    fn insert(c: *Compiler, at: usize, op: Op) Error!void {
        for (c.ops.items[at..]) |*o| switch (o.*) {
            .jump => |*t| t.* += 1,
            .split => |*t| for (t) |*x| {
                x.* += 1;
            },
            else => {},
        };
        if (c.ops.items.len >= max_ops) return error.InvalidRegex;
        try c.ops.insert(c.alloc, at, op);
    }

    fn repeated(c: *Compiler) Error!void {
        const from = c.i;
        const flags = c.flags;
        const start = c.ops.items.len;
        if (!try c.atom()) return;
        while (true) {
            var low: usize = 0;
            var high: ?usize = null;
            const to = c.i;
            if (c.eat("*")) {} else if (c.eat("+")) {
                low = 1;
            } else if (c.eat("?")) {
                high = 1;
            } else if (c.eat("{")) {
                low = try c.number();
                high = if (!c.eat(",")) low else if (c.peek() == '}') null else try c.number();
                if (!c.eat("}") or (high != null and high.? < low)) return error.InvalidRegex;
            } else return;
            _ = c.eat("?");
            const after = c.i;
            if ((low == 1 and high == 1) or c.ops.items.len == start) continue;
            if (low == 0) {
                try c.insert(start, .{ .split = .{ start + 1, c.ops.items.len + if (high == null) @as(usize, 2) else 1 } });
                if (high == null) {
                    try c.emit(.{ .jump = start });
                    continue;
                }
            }
            if (high == 0) {
                c.ops.shrinkRetainingCapacity(start);
                continue;
            }
            var done: usize = 1;
            while (done < @max(low, 1) or (high != null and done < high.?)) : (done += 1) {
                const again = c.ops.items.len;
                try c.copy(from, to, flags);
                if (done >= low) try c.insert(again, .{ .split = .{ again + 1, c.ops.items.len + 1 } });
            }
            if (high == null) {
                const again = c.ops.items.len;
                try c.copy(from, to, flags);
                try c.insert(again, .{ .split = .{ again + 1, c.ops.items.len + 2 } });
                try c.emit(.{ .jump = again });
            }
            c.i = after;
        }
    }

    /// Compiles `pattern[from..to]` once more, repetition of it included.
    fn copy(c: *Compiler, from: usize, to: usize, flags: Flags) Error!void {
        if (to - from > c.remaining or c.depth >= 64) return error.InvalidRegex;
        var again = c.*;
        again.pattern = c.pattern[0..to];
        again.i = from;
        again.flags = flags;
        again.remaining -= to - from;
        again.depth += 1;
        defer {
            c.ops = again.ops;
            c.remaining = again.remaining;
        }
        while (again.i < to) try again.repeated();
    }

    fn number(c: *Compiler) Error!usize {
        const start = c.i;
        while (std.ascii.isDigit(c.peek())) c.i += 1;
        const n = std.fmt.parseInt(usize, c.pattern[start..c.i], 10) catch return error.InvalidRegex;
        return if (n > 1000) error.InvalidRegex else n;
    }

    /// False when what it read was only flags for what follows.
    fn atom(c: *Compiler) Error!bool {
        switch (c.peek()) {
            '(' => return c.group(),
            '[' => {
                c.i += 1;
                try c.set(try c.class());
            },
            '.' => {
                c.i += 1;
                try c.emit(.{ .set = if (c.flags.dot_newline) .{ .ranges = &.{}, .not = true } else .{ .ranges = &.{.{ .low = '\n', .high = '\n' }}, .not = true } });
            },
            '^' => {
                c.i += 1;
                try c.emit(.{ .assert = if (c.flags.multi_line) .line_start else .text_start });
            },
            '$' => {
                c.i += 1;
                try c.emit(.{ .assert = if (c.flags.multi_line) .line_end else .text_end });
            },
            '*', '+', '?', '{' => return error.InvalidRegex,
            '\\' => {
                c.i += 1;
                const assertion: ?Assertion = switch (c.peek()) {
                    'b' => .word_edge,
                    'B' => .word_inside,
                    'A' => .text_start,
                    'z' => .text_end,
                    else => null,
                };
                if (assertion) |a| {
                    if (!c.ascii and (a == .word_edge or a == .word_inside)) return error.InvalidRegex;
                    c.i += 1;
                    try c.emit(.{ .assert = a });
                } else try c.set(try c.escaped());
            },
            else => {
                const cp = try c.next();
                try c.set(.{ .ranges = try c.alloc.dupe(Range, &.{.{ .low = cp, .high = cp }}) });
            },
        }
        return true;
    }

    fn group(c: *Compiler) Error!bool {
        if (c.depth >= 64) return error.InvalidRegex;
        c.depth += 1;
        defer c.depth -= 1;
        c.i += 1;
        const flags = c.flags;
        if (c.eat("?")) {
            if (c.eat("P<") or c.eat("<")) {
                if (c.peek() == '=' or c.peek() == '!') return error.InvalidRegex;
                c.i = (std.mem.indexOfScalarPos(u8, c.pattern, c.i, '>') orelse return error.InvalidRegex) + 1;
            } else {
                var on = true;
                while (true) switch (try c.next()) {
                    '-' => on = false,
                    'i' => c.flags.ignore_case = on,
                    's' => c.flags.dot_newline = on,
                    'm' => c.flags.multi_line = on,
                    'u' => {},
                    ':' => break,
                    ')' => return false,
                    else => return error.InvalidRegex,
                };
            }
        }
        try c.alternatives();
        c.flags = flags;
        if (!c.eat(")")) return error.InvalidRegex;
        return true;
    }

    fn set(c: *Compiler, s: Set) Error!void {
        if (!c.flags.ignore_case) return c.emit(.{ .set = s });
        var ranges: std.ArrayList(Range) = .empty;
        try ranges.appendSlice(c.alloc, s.ranges);
        for (s.ranges) |r| {
            const upper: Range = .{ .low = @max(r.low, 'A'), .high = @min(r.high, 'Z') };
            if (upper.low <= upper.high) try ranges.append(c.alloc, .{ .low = upper.low + 32, .high = upper.high + 32 });
            const lower: Range = .{ .low = @max(r.low, 'a'), .high = @min(r.high, 'z') };
            if (lower.low <= lower.high) try ranges.append(c.alloc, .{ .low = lower.low - 32, .high = lower.high - 32 });
        }
        return c.emit(.{ .set = .{ .ranges = ranges.items, .not = s.not } });
    }

    const digit = [_]Range{.{ .low = '0', .high = '9' }};
    const word = [_]Range{ .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'Z' }, .{ .low = '_', .high = '_' }, .{ .low = 'a', .high = 'z' } };
    const blank = [_]Range{ .{ .low = '\t', .high = '\r' }, .{ .low = ' ', .high = ' ' }, .{ .low = 0x85, .high = 0x85 }, .{ .low = 0xa0, .high = 0xa0 }, .{ .low = 0x2000, .high = 0x200a }, .{ .low = 0x2028, .high = 0x2029 }, .{ .low = 0x3000, .high = 0x3000 } };

    /// What follows a backslash.
    fn escaped(c: *Compiler) Error!Set {
        const cp = try c.next();
        if (!c.ascii and (cp == 'w' or cp == 'W')) return error.InvalidRegex;
        const one: u21 = switch (cp) {
            'd' => return .{ .ranges = &digit },
            'D' => return .{ .ranges = &digit, .not = true },
            'w' => return .{ .ranges = &word },
            'W' => return .{ .ranges = &word, .not = true },
            's' => return .{ .ranges = &blank },
            'S' => return .{ .ranges = &blank, .not = true },
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            'x', 'u' => hex: {
                const digits = if (c.eat("{")) braces: {
                    const end = std.mem.indexOfScalarPos(u8, c.pattern, c.i, '}') orelse return error.InvalidRegex;
                    defer c.i = end + 1;
                    break :braces c.pattern[c.i..end];
                } else plain: {
                    const n: usize = if (cp == 'x') 2 else 4;
                    if (c.i + n > c.pattern.len) return error.InvalidRegex;
                    defer c.i += n;
                    break :plain c.pattern[c.i..][0..n];
                };
                break :hex std.fmt.parseInt(u21, digits, 16) catch return error.InvalidRegex;
            },
            else => if (cp < 0x80 and !std.ascii.isAlphanumeric(@intCast(cp))) cp else return error.InvalidRegex,
        };
        return .{ .ranges = try c.alloc.dupe(Range, &.{.{ .low = one, .high = one }}) };
    }

    const named = [_]struct { []const u8, []const Range }{
        .{ "alpha", &.{ .{ .low = 'A', .high = 'Z' }, .{ .low = 'a', .high = 'z' } } },
        .{ "digit", &digit },
        .{ "alnum", &.{ .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'Z' }, .{ .low = 'a', .high = 'z' } } },
        .{ "upper", &.{.{ .low = 'A', .high = 'Z' }} },
        .{ "lower", &.{.{ .low = 'a', .high = 'z' }} },
        .{ "xdigit", &.{ .{ .low = '0', .high = '9' }, .{ .low = 'A', .high = 'F' }, .{ .low = 'a', .high = 'f' } } },
        .{ "space", &.{ .{ .low = '\t', .high = '\r' }, .{ .low = ' ', .high = ' ' } } },
        .{ "punct", &.{ .{ .low = '!', .high = '/' }, .{ .low = ':', .high = '@' }, .{ .low = '[', .high = '`' }, .{ .low = '{', .high = '~' } } },
    };

    fn class(c: *Compiler) Error!Set {
        const not = c.eat("^");
        var ranges: std.ArrayList(Range) = .empty;
        var first = true;
        while (first or c.peek() != ']') : (first = false) {
            if (c.i >= c.pattern.len) return error.InvalidRegex;
            if (c.eat("[:")) {
                const known = for (named) |n| {
                    if (c.eat(n[0])) break n[1];
                } else return error.InvalidRegex;
                if (!c.eat(":]")) return error.InvalidRegex;
                try ranges.appendSlice(c.alloc, known);
                continue;
            }
            const rest = c.pattern[c.i..];
            if (rest[0] == '[' or std.mem.startsWith(u8, rest, "&&") or std.mem.startsWith(u8, rest, "--") or std.mem.startsWith(u8, rest, "~~")) return error.InvalidRegex;
            const low = try c.member();
            if (low.not) {
                try c.complement(low.ranges, &ranges);
                continue;
            }
            if (low.ranges.len == 1 and low.ranges[0].low == low.ranges[0].high and c.peek() == '-' and c.i + 1 < c.pattern.len and c.pattern[c.i + 1] != ']') {
                c.i += 1;
                const high = try c.member();
                if (high.not or high.ranges.len != 1 or high.ranges[0].low != high.ranges[0].high or high.ranges[0].low < low.ranges[0].low) return error.InvalidRegex;
                try ranges.append(c.alloc, .{ .low = low.ranges[0].low, .high = high.ranges[0].low });
            } else try ranges.appendSlice(c.alloc, low.ranges);
        }
        c.i += 1;
        return .{ .ranges = ranges.items, .not = not };
    }

    fn member(c: *Compiler) Error!Set {
        if (c.eat("\\")) return c.escaped();
        const cp = try c.next();
        return .{ .ranges = try c.alloc.dupe(Range, &.{.{ .low = cp, .high = cp }}) };
    }

    fn complement(c: *Compiler, ranges: []const Range, out: *std.ArrayList(Range)) Error!void {
        var low: u21 = 0;
        for (ranges) |r| {
            if (r.low > low) try out.append(c.alloc, .{ .low = low, .high = r.low - 1 });
            if (r.high == 0x10ffff) return;
            low = r.high + 1;
        }
        try out.append(c.alloc, .{ .low = low, .high = 0x10ffff });
    }
};

fn contains(ranges: []const Range, cp: u21) bool {
    for (ranges) |r| if (cp >= r.low and cp <= r.high) return true;
    return false;
}

fn run(alloc: Allocator, ops: []const Op, text: []const u8) Error!bool {
    const seen = try alloc.alloc(usize, ops.len);
    @memset(seen, std.math.maxInt(usize));
    var now: std.ArrayList(usize) = .empty;
    var then: std.ArrayList(usize) = .empty;
    var pending: std.ArrayList(usize) = .empty;
    var before: ?u21 = null;
    var i: usize = 0;
    while (true) {
        const n = if (i < text.len) std.unicode.utf8ByteSequenceLength(text[i]) catch unreachable else 0;
        const cp: ?u21 = if (n > 0) std.unicode.utf8Decode(text[i..][0..n]) catch unreachable else null;
        try now.append(alloc, 0);
        for (now.items) |start| {
            try pending.append(alloc, start);
            while (pending.pop()) |at| {
                if (seen[at] == i) continue;
                seen[at] = i;
                switch (ops[at]) {
                    .match => return true,
                    .jump => |t| try pending.append(alloc, t),
                    .split => |t| try pending.appendSlice(alloc, &t),
                    .assert => |a| if (holds(a, before, cp)) try pending.append(alloc, at + 1),
                    .set => |s| if (cp != null and contains(s.ranges, cp.?) != s.not) try then.append(alloc, at + 1),
                }
            }
        }
        if (cp == null) return false;
        before = cp;
        i += n;
        std.mem.swap(std.ArrayList(usize), &now, &then);
        then.clearRetainingCapacity();
    }
}

fn holds(a: Assertion, before: ?u21, after: ?u21) bool {
    const edge = (before != null and contains(&Compiler.word, before.?)) != (after != null and contains(&Compiler.word, after.?));
    return switch (a) {
        .text_start => before == null,
        .text_end => after == null,
        .line_start => before == null or before.? == '\n',
        .line_end => after == null or after.? == '\n',
        .word_edge => edge,
        .word_inside => !edge,
    };
}

test "matches as Rust's regex does" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Case = struct { []const u8, []const u8, bool };
    for ([_]Case{
        .{ "^v\\d+\\.\\d+$", "v1.20", true },
        .{ "^v\\d+\\.\\d+$", "v1.20x", false },
        .{ "b", "abc", true },
        .{ "^(?:foo|ba[rz])+$", "foobarbaz", true },
        .{ "^(?:foo|ba[rz])+$", "foobax", false },
        .{ "^a{2,3}$", "a", false },
        .{ "^a{2,3}$", "aaa", true },
        .{ "^a{2,3}$", "aaaa", false },
        .{ "^a{2,}$", "aaaaa", true },
        .{ "^a{0}b?$", "", true },
        .{ "^(a|b){2}c*$", "bacc", true },
        .{ "^(a{2}){2}$", "aaaa", true },
        .{ "^(a{2}){2}$", "aaa", false },
        .{ "^(a*)*$", "aab", false },
        .{ "(?i)^hello$", "HeLLo", true },
        .{ "^(?i:h)ello$", "Hello", true },
        .{ "^(?i:h)ello$", "HELLO", false },
        .{ "^[^\\s@]+@[^\\s@]+\\.[a-z]{2,}$", "a.b@example.org", true },
        .{ "^[^\\s@]+@[^\\s@]+\\.[a-z]{2,}$", "a b@example.org", false },
        .{ "\\bcat\\b", "a cat!", true },
        .{ "\\bcat\\b", "concat", false },
        .{ "^.\u{e9}$", "\u{e8}\u{e9}", true },
        .{ "^[[:alpha:]-]+$", "ab-c", true },
        .{ "^[\\D]$", "x", true },
        .{ "", "", true },
        .{ "x|", "y", true },
    }) |case| {
        std.testing.expectEqual(case[2], try matches(arena.allocator(), case[0], case[1])) catch |e| {
            std.debug.print("{s} on {s}\n", .{ case[0], case[1] });
            return e;
        };
    }
    for ([_][]const u8{ "(", "a)", "[a", "*", "(?=x)", "\\p{L}", "\\1", "a{3,2}" }) |bad|
        try std.testing.expectError(error.InvalidRegex, matches(arena.allocator(), bad, "a"));
}

test "regex handles nested empty repeats and fails closed on unsupported word properties" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    try std.testing.expect(try matches(alloc, "^(((){1000}){1000}){1000}$", ""));
    try std.testing.expectError(error.InvalidRegex, matches(alloc, "^\\w+$", "\u{1f60a}"));
    try std.testing.expectError(error.InvalidRegex, matches(alloc, "a\\b", "a\u{2014}"));
    try std.testing.expect(try matches(alloc, "^\\w+$", "a_b1"));
}
