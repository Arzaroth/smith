//! The part of YAML that issue and pull request templates are written in,
//! read into JSON values. Scalars stay the text they are; only an absent one
//! is null. Anchors, aliases, tags and explicit keys are errors, not guesses.
const std = @import("std");
const json = std.json;
const FlowEnd = @import("../yaml.zig").FlowEnd;
const Allocator = std.mem.Allocator;

pub const Error = error{ InvalidYaml, OutOfMemory };

/// `line` is where reading stopped when it fails.
pub fn parse(alloc: Allocator, text: []const u8, line: *usize) Error!json.Value {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| try lines.append(alloc, std.mem.trimEnd(u8, l, "\r"));
    var p: Parser = .{ .alloc = alloc, .lines = lines.items };
    defer line.* = @min(p.i + 1, p.lines.len);
    p.skip();
    if (p.i < p.lines.len and isMarker(p.lines[p.i], "---")) p.i += 1;
    const v = try p.node(-1);
    p.skip();
    if (p.i < p.lines.len and !isMarker(p.lines[p.i], "...") and !isMarker(p.lines[p.i], "---")) return error.InvalidYaml;
    return v;
}

fn isMarker(line: []const u8, marker: []const u8) bool {
    return std.mem.startsWith(u8, line, marker) and std.mem.trim(u8, line[marker.len..], " \t").len == 0;
}

fn indentOf(line: []const u8) isize {
    return @intCast(line.len - std.mem.trimStart(u8, line, " ").len);
}

fn isBlank(line: []const u8) bool {
    return std.mem.trim(u8, line, " \t").len == 0;
}

fn isItem(text: []const u8) bool {
    return std.mem.eql(u8, text, "-") or std.mem.startsWith(u8, text, "- ");
}

/// Text up to a comment, which needs a space before its `#`.
fn uncommented(text: []const u8) []const u8 {
    var from: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, from, '#')) |at| : (from = at + 1) {
        if (at == 0 or text[at - 1] == ' ' or text[at - 1] == '\t') return std.mem.trimEnd(u8, text[0..at], " \t");
    }
    return std.mem.trimEnd(u8, text, " \t");
}

const Parser = struct {
    depth: usize = 0,
    alloc: Allocator,
    lines: [][]const u8,
    i: usize = 0,

    fn skip(p: *Parser) void {
        while (p.i < p.lines.len) : (p.i += 1) {
            const t = std.mem.trim(u8, p.lines[p.i], " \t");
            if (t.len > 0 and t[0] != '#') return;
        }
    }

    /// The value that starts on the next line indented deeper than `parent`.
    fn node(p: *Parser, parent: isize) Error!json.Value {
        if (p.depth >= 64) return error.InvalidYaml;
        p.depth += 1;
        defer p.depth -= 1;
        p.skip();
        if (p.i >= p.lines.len) return .null;
        const line = p.lines[p.i];
        const indent = indentOf(line);
        if (indent <= parent) return .null;
        const text = line[@intCast(indent)..];
        if (text[0] == '\t') return error.InvalidYaml;
        if (parent < 0 and (isMarker(line, "---") or isMarker(line, "..."))) return .null;
        if (isItem(text)) return p.sequence(indent);
        if (try p.key(text) != null) return p.mapping(indent);
        return p.scalar(text, parent);
    }

    fn sequence(p: *Parser, indent: isize) Error!json.Value {
        var out: json.Array = .init(p.alloc);
        while (true) {
            p.skip();
            if (p.i >= p.lines.len) break;
            const line = p.lines[p.i];
            if (indentOf(line) != indent or !isItem(line[@intCast(indent)..])) break;
            const rest = std.mem.trimStart(u8, line[@intCast(indent + 1)..], " ");
            if (rest.len == 0 or rest[0] == '#') {
                p.i += 1;
                try out.append(try p.node(indent));
                continue;
            }
            // The item stands where its text does, as if the dash were a space.
            const moved = try p.alloc.alloc(u8, line.len);
            @memset(moved[0 .. line.len - rest.len], ' ');
            @memcpy(moved[line.len - rest.len ..], rest);
            p.lines[p.i] = moved;
            try out.append(try p.node(indent));
        }
        return .{ .array = out };
    }

    const Key = struct { name: []const u8, rest: []const u8 };

    fn key(p: *Parser, text: []const u8) Error!?Key {
        if (text.len == 0) return null;
        if (std.mem.startsWith(u8, text, "? ")) return error.InvalidYaml;
        if (text[0] == '"' or text[0] == '\'') {
            const end = closing(text) orelse return null;
            const rest = std.mem.trimStart(u8, text[end + 1 ..], " ");
            if (rest.len == 0 or rest[0] != ':' or (rest.len > 1 and rest[1] != ' ')) return null;
            return .{ .name = try p.quoted(text[0 .. end + 1]), .rest = std.mem.trim(u8, rest[1..], " \t") };
        }
        if (std.mem.indexOfScalar(u8, "[{|>", text[0]) != null) return null;
        const plain = uncommented(text);
        var from: usize = 0;
        while (std.mem.indexOfScalarPos(u8, plain, from, ':')) |at| : (from = at + 1) {
            if (at + 1 < plain.len and plain[at + 1] != ' ' and plain[at + 1] != '\t') continue;
            if (at == 0) return error.InvalidYaml;
            return .{ .name = std.mem.trimEnd(u8, plain[0..at], " "), .rest = std.mem.trim(u8, text[at + 1 ..], " \t") };
        }
        return null;
    }

    fn mapping(p: *Parser, indent: isize) Error!json.Value {
        var out: json.ObjectMap = .empty;
        while (true) {
            p.skip();
            if (p.i >= p.lines.len) break;
            const line = p.lines[p.i];
            if (indentOf(line) > indent) return error.InvalidYaml;
            if (indentOf(line) < indent or isMarker(line, "---") or isMarker(line, "...")) break;
            const text = line[@intCast(indent)..];
            if (isItem(text)) break;
            const k = try p.key(text) orelse return error.InvalidYaml;
            if (out.contains(k.name)) return error.InvalidYaml;
            const v: json.Value = if (k.rest.len > 0 and k.rest[0] != '#') try p.scalar(k.rest, indent) else after: {
                p.i += 1;
                p.skip();
                // A list may sit at its key's own depth.
                if (p.i < p.lines.len and indentOf(p.lines[p.i]) == indent and isItem(p.lines[p.i][@intCast(indent)..])) break :after try p.sequence(indent);
                break :after try p.node(indent);
            };
            try out.put(p.alloc, k.name, v);
        }
        return .{ .object = out };
    }

    /// A value whose first line is `first`, on the current line.
    fn scalar(p: *Parser, first: []const u8, parent: isize) Error!json.Value {
        switch (first[0]) {
            '|', '>' => return p.block(first, parent),
            '&', '*', '!', '%', '@', '`' => return error.InvalidYaml,
            '"', '\'', '[', '{' => {
                var text: std.ArrayList(u8) = .empty;
                try text.appendSlice(p.alloc, first);
                var scan: FlowEnd = .{};
                var start: usize = 0;
                while (true) {
                    p.i += 1;
                    if (scan.scan(text.items[start..])) |last| {
                        const end = start + last;
                        const tail = std.mem.trim(u8, text.items[end + 1 ..], " \t");
                        if (tail.len > 0 and tail[0] != '#') return error.InvalidYaml;
                        const whole = text.items[0 .. end + 1];
                        if (first[0] == '"' or first[0] == '\'') return .{ .string = try p.quoted(whole) };
                        var flow: Flow = .{ .p = p, .text = whole };
                        return flow.value();
                    }
                    if (p.i >= p.lines.len) return error.InvalidYaml;
                    try text.append(p.alloc, '\n');
                    start = text.items.len;
                    try text.appendSlice(p.alloc, p.lines[p.i]);
                }
            },
            else => {},
        }
        var out: std.ArrayList(u8) = .empty;
        const head = uncommented(first);
        try out.appendSlice(p.alloc, head);
        p.i += 1;
        if (head.len == std.mem.trimEnd(u8, first, " \t").len) {
            var breaks: usize = 0;
            var at = p.i;
            while (at < p.lines.len) : (at += 1) {
                const line = p.lines[at];
                if (isBlank(line)) {
                    breaks += 1;
                    continue;
                }
                const text = std.mem.trimStart(u8, line, " \t");
                if (indentOf(line) <= parent or text[0] == '#') break;
                if (try p.key(text) != null) return error.InvalidYaml;
                if (breaks == 0) try out.append(p.alloc, ' ') else try out.appendNTimes(p.alloc, '\n', breaks);
                breaks = 0;
                const plain = uncommented(text);
                try out.appendSlice(p.alloc, plain);
                p.i = at + 1;
                if (plain.len != std.mem.trimEnd(u8, text, " \t").len) break;
            }
        }
        return plainValue(out.items);
    }

    fn block(p: *Parser, header: []const u8, parent: isize) Error!json.Value {
        var chomp: u8 = 0;
        var indent: ?usize = null;
        for (uncommented(header)[1..]) |c| switch (c) {
            '+', '-' => chomp = c,
            '1'...'9' => indent = @as(usize, @intCast(@max(parent, 0))) + (c - '0'),
            else => return error.InvalidYaml,
        };
        p.i += 1;
        const start = p.i;
        while (p.i < p.lines.len) : (p.i += 1) {
            const line = p.lines[p.i];
            if (isBlank(line)) continue;
            if (indentOf(line) <= parent) break;
            if (indent == null) indent = @intCast(indentOf(line));
            if (indentOf(line) < indent.?) break;
        }
        var body: std.ArrayList([]const u8) = .empty;
        for (p.lines[start..p.i]) |line| try body.append(p.alloc, if (line.len > (indent orelse 0)) line[indent orelse 0 ..] else "");
        var blanks: usize = 0;
        while (body.items.len > 0 and body.items[body.items.len - 1].len == 0) : (blanks += 1) _ = body.pop();

        var out: std.ArrayList(u8) = .empty;
        if (header[0] == '|') {
            for (body.items, 0..) |line, n| {
                if (n > 0) try out.append(p.alloc, '\n');
                try out.appendSlice(p.alloc, line);
            }
        } else {
            var breaks: usize = 0;
            var before: ?[]const u8 = null;
            for (body.items) |line| {
                if (line.len == 0) {
                    breaks += 1;
                    continue;
                }
                const deep = line[0] == ' ' or line[0] == '\t';
                if (before) |b| {
                    const kept = deep or b[0] == ' ' or b[0] == '\t';
                    if (kept) breaks += 1;
                    if (breaks == 0) try out.append(p.alloc, ' ');
                }
                try out.appendNTimes(p.alloc, '\n', breaks);
                breaks = 0;
                try out.appendSlice(p.alloc, line);
                before = line;
            }
        }
        if (chomp != '-' and body.items.len > 0) try out.append(p.alloc, '\n');
        if (chomp == '+') try out.appendNTimes(p.alloc, '\n', blanks);
        return .{ .string = out.items };
    }

    fn quoted(p: *Parser, text: []const u8) Error![]const u8 {
        const double = text[0] == '"';
        const s = text[1 .. text.len - 1];
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < s.len) : (i += 1) {
            const c = s[i];
            if (c == '\n') {
                out.shrinkRetainingCapacity(std.mem.trimEnd(u8, out.items, " \t").len);
                i = try p.fold(s, i, &out);
            } else if (!double and c == '\'') {
                i += 1;
                try out.append(p.alloc, '\'');
            } else if (double and c == '\\') {
                i += 1;
                const digits: usize = switch (s[i]) {
                    'x' => 2,
                    'u' => 4,
                    'U' => 8,
                    else => 0,
                };
                if (digits > 0) {
                    if (i + digits >= s.len) return error.InvalidYaml;
                    const cp = std.fmt.parseInt(u21, s[i + 1 ..][0..digits], 16) catch return error.InvalidYaml;
                    var buf: [4]u8 = undefined;
                    try out.appendSlice(p.alloc, buf[0 .. std.unicode.utf8Encode(cp, &buf) catch return error.InvalidYaml]);
                    i += digits;
                } else if (s[i] == '\n') {
                    while (i + 1 < s.len and (s[i + 1] == ' ' or s[i + 1] == '\t')) i += 1;
                } else try out.append(p.alloc, switch (s[i]) {
                    'n' => '\n',
                    't' => '\t',
                    'r' => '\r',
                    '0' => 0,
                    'e' => 0x1b,
                    '"', '\\', '/', ' ' => s[i],
                    else => return error.InvalidYaml,
                });
            } else try out.append(p.alloc, c);
        }
        return out.items;
    }

    /// Writes what a line break in a quoted text stands for: a space, or a
    /// newline for each empty line. Returns the last byte of the break.
    fn fold(p: *Parser, s: []const u8, at: usize, out: *std.ArrayList(u8)) Error!usize {
        var breaks: usize = 0;
        var i = at;
        while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n')) : (i += 1) breaks += @intFromBool(s[i] == '\n');
        if (breaks == 1) try out.append(p.alloc, ' ') else try out.appendNTimes(p.alloc, '\n', breaks - 1);
        return i - 1;
    }
};

fn plainValue(text: []const u8) json.Value {
    for ([_][]const u8{ "", "~", "null", "Null", "NULL" }) |n| if (std.mem.eql(u8, text, n)) return .null;
    return .{ .string = text };
}

/// Where the quote or bracket that opens `text` is closed.
fn closing(text: []const u8) ?usize {
    var scan: FlowEnd = .{};
    return scan.scan(text);
}

const Flow = struct {
    depth: usize = 0,
    p: *Parser,
    text: []const u8,
    i: usize = 0,

    fn space(f: *Flow) void {
        while (f.i < f.text.len) {
            if (std.ascii.isWhitespace(f.text[f.i])) {
                f.i += 1;
            } else if (f.text[f.i] == '#' and f.i > 0 and std.ascii.isWhitespace(f.text[f.i - 1])) {
                f.i = std.mem.indexOfScalarPos(u8, f.text, f.i, '\n') orelse f.text.len;
            } else break;
        }
    }

    fn eat(f: *Flow, c: u8) bool {
        f.space();
        if (f.i >= f.text.len or f.text[f.i] != c) return false;
        f.i += 1;
        return true;
    }

    fn value(f: *Flow) Error!json.Value {
        if (f.depth >= 64) return error.InvalidYaml;
        f.depth += 1;
        defer f.depth -= 1;
        f.space();
        if (f.eat('[')) {
            var out: json.Array = .init(f.p.alloc);
            while (!f.eat(']')) {
                try out.append(try f.value());
                if (!f.eat(',')) {
                    if (f.eat(']')) break;
                    return error.InvalidYaml;
                }
            }
            return .{ .array = out };
        }
        if (f.eat('{')) {
            var out: json.ObjectMap = .empty;
            while (!f.eat('}')) {
                const k = try f.value();
                if (k != .string or out.contains(k.string)) return error.InvalidYaml;
                try out.put(f.p.alloc, k.string, if (f.eat(':')) try f.value() else .null);
                if (!f.eat(',')) {
                    if (f.eat('}')) break;
                    return error.InvalidYaml;
                }
            }
            return .{ .object = out };
        }
        if (f.i >= f.text.len) return error.InvalidYaml;
        const rest = f.text[f.i..];
        if (rest[0] == '"' or rest[0] == '\'') {
            const end = closing(rest) orelse return error.InvalidYaml;
            f.i += end + 1;
            return .{ .string = try f.p.quoted(rest[0 .. end + 1]) };
        }
        if (std.mem.indexOfScalar(u8, "&*!|>%@`", rest[0]) != null) return error.InvalidYaml;
        var n: usize = 0;
        while (n < rest.len) : (n += 1) {
            if (std.mem.indexOfScalar(u8, ",[]{}", rest[n]) != null) break;
            if (rest[n] == '#' and n > 0 and std.ascii.isWhitespace(rest[n - 1])) break;
            if (rest[n] == ':' and (n + 1 == rest.len or std.mem.indexOfScalar(u8, " \n,]}", rest[n + 1]) != null)) break;
        }
        f.i += n;
        return plainValue(std.mem.trim(u8, rest[0..n], " \t\n"));
    }
};

const testing = std.testing;

fn expectJson(expected: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var line: usize = 0;
    const v = try parse(arena.allocator(), text, &line);
    try testing.expectEqualStrings(expected, try json.Stringify.valueAlloc(arena.allocator(), v, .{}));
}

fn expectBadLine(expected: usize, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var line: usize = 0;
    try testing.expectError(error.InvalidYaml, parse(arena.allocator(), text, &line));
    try testing.expectEqual(expected, line);
}

test "a template's nested lists and mappings" {
    try expectJson(
        \\{"name":"Bug: report","labels":["bug","kind/ui"],"body":[{"type":"input","attributes":{"label":"What # now","value":null},"validations":{"required":"true"}},{"type":"markdown"}],"last":"x"}
    ,
        \\---
        \\# comment
        \\name: "Bug: report"
        \\labels: [bug, 'kind/ui']
        \\body:
        \\- type: input   # trailing
        \\  attributes:
        \\    label: 'What # now'
        \\    value:
        \\  validations: { required: true }
        \\
        \\- type: markdown
        \\last: x
    );
    try expectJson("[[\"a\",\"b\"],\"c d\",\"http://x:1/#y\"]", "- - a\n  - b\n- c\n  d\n-\n  http://x:1/#y\n");
}

test "block, folded and quoted text" {
    try expectJson("{\"a\":\"x\\n  y\\n\\nz\\n\",\"b\":\"one two\\nthree\",\"c\":\"k\\n\\n\",\"d\":\"\"}", "a: |\n  x\n    y\n\n  z\n\nb: >-\n  one\n  two\n\n  three\nc: |+\n  k\n\nd: \"\"\n");
    try expectJson("[\"a\\tb\u{e9} c\",\"it's\",\"l1 l2\\nl3\"]", "- \"a\\tb\\u00e9 \\\n   c\"\n- 'it''s'\n- 'l1\n  l2\n\n  l3'\n");
}

test "what it does not read is an error on its line" {
    try expectBadLine(2, "a: 1\nb: *x\n");
    try expectBadLine(2, "a: 1\n  b: 2\n");
    try expectBadLine(3, "a: 1\nb: 2\na: 3\n");
    try expectBadLine(2, "a: 1\n\tb");
}

test "yaml template flow comments and ambiguous mappings" {
    try expectJson("{\"labels\":[\"bug\",\"ui\"]}", "labels: [bug, # triage ]\n  ui # review ]\n]");
    try expectJson("[\"# one\",\"tag#2\"]", "['# one', tag#2]");
    try expectBadLine(1, "{ref: main, ref: release}");
}
