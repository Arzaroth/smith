//! Enough YAML to read a workflow file: block and flow collections, every
//! scalar style, anchors and aliases. Scalars stay the text they are written
//! as, so `true` is "true" and `on` is a key like any other; an empty one is
//! null. Merge keys are not applied.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;

pub const Error = error{InvalidYaml} || Allocator.Error;

/// The first document of `text`. Allocates from an arena and frees nothing.
pub fn parse(alloc: Allocator, text: []const u8) Error!json.Value {
    var p: Parser = .{ .alloc = alloc };
    var it = std.mem.splitScalar(u8, if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) text[3..] else text, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        const body = std.mem.trimStart(u8, line, " ");
        try p.lines.append(alloc, .{ .indent = line.len - body.len, .text = body });
    }
    if (p.peek()) |first| if (first.text[0] == '%') while (p.at < p.lines.items.len and !std.mem.startsWith(u8, p.lines.items[p.at].text, "---")) {
        p.at += 1;
    };
    if (p.at < p.lines.items.len and std.mem.startsWith(u8, p.lines.items[p.at].text, "---")) {
        const rest = std.mem.trimStart(u8, p.lines.items[p.at].text[3..], " ");
        if (rest.len == 0 or rest[0] == '#') p.at += 1 else p.lines.items[p.at] = .{ .indent = p.lines.items[p.at].indent + 4, .text = rest };
    }
    const value = try p.node(0);
    if (p.peek()) |left| if (!std.mem.startsWith(u8, left.text, "---") and !std.mem.startsWith(u8, left.text, "...")) return error.InvalidYaml;
    return value;
}

fn separator(text: []const u8, at: usize) bool {
    return at + 1 == text.len or std.mem.indexOfScalar(u8, " \t\n,]}", text[at + 1]) != null;
}

pub const FlowEnd = struct {
    depth: usize = 0,
    quote: ?u8 = null,
    plain: bool = false,

    pub fn scan(s: *FlowEnd, line: []const u8) ?usize {
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            const c = line[i];
            if (s.quote) |q| {
                if (q == '"' and c == '\\') {
                    i += 1;
                } else if (c == q) {
                    if (q == '\'' and i + 1 < line.len and line[i + 1] == q) {
                        i += 1;
                    } else {
                        s.quote = null;
                        if (s.depth == 0) return i;
                    }
                }
                continue;
            }
            if (c == '#' and (i == 0 or std.ascii.isWhitespace(line[i - 1]))) return null;
            switch (c) {
                '"', '\'' => if (!s.plain) {
                    s.quote = c;
                },
                '{', '[' => {
                    s.depth += 1;
                    s.plain = false;
                },
                '}', ']' => {
                    if (s.depth <= 1) return i;
                    s.depth -= 1;
                },
                ',' => s.plain = false,
                ':' => if (separator(line, i)) {
                    s.plain = false;
                },
                ' ', '\t' => {},
                '&' => if (!s.plain) {
                    while (i + 1 < line.len and !std.ascii.isWhitespace(line[i + 1]) and std.mem.indexOfScalar(u8, ",[]{}", line[i + 1]) == null) i += 1;
                },
                else => s.plain = true,
            }
        }
        return null;
    }
};

const Line = struct { indent: usize, text: []const u8 };

const Parser = struct {
    alloc: Allocator,
    lines: std.ArrayList(Line) = .empty,
    at: usize = 0,
    anchors: std.StringHashMapUnmanaged(json.Value) = .empty,
    depth: usize = 0,

    fn peek(p: *Parser) ?Line {
        while (p.at < p.lines.items.len) : (p.at += 1) {
            const line = p.lines.items[p.at];
            if (std.mem.trim(u8, line.text, " \t").len > 0 and line.text[0] != '#') return line;
        }
        return null;
    }

    fn within(p: *Parser, indent: usize) ?Line {
        const line = p.peek() orelse return null;
        if (line.indent < indent or line.text[0] == '\t') return null;
        if (line.indent == 0 and (std.mem.startsWith(u8, line.text, "---") or std.mem.startsWith(u8, line.text, "..."))) return null;
        return line;
    }

    fn node(p: *Parser, indent: usize) Error!json.Value {
        if (p.depth > 100) return error.InvalidYaml;
        p.depth += 1;
        defer p.depth -= 1;
        const line = p.within(indent) orelse return .null;
        if (dash(line.text)) return p.sequence(line.indent);
        if (try p.key(line.text) != null) return p.mapping(line.indent);
        // The scalar's own line counts as deeper than whatever holds it.
        return p.value(line.text, line.indent -| 1, false);
    }

    fn sequence(p: *Parser, indent: usize) Error!json.Value {
        var list: json.Array = .init(p.alloc);
        while (p.within(indent)) |line| {
            if (line.indent != indent or !dash(line.text)) break;
            const rest = std.mem.trimStart(u8, line.text[1..], " ");
            if (rest.len > 0 and rest[0] != '#' and (dash(rest) or try p.key(rest) != null)) {
                const inner = indent + (line.text.len - rest.len);
                p.lines.items[p.at] = .{ .indent = inner, .text = rest };
                try list.append(try p.node(inner));
            } else try list.append(try p.value(rest, indent, false));
        }
        return .{ .array = list };
    }

    fn mapping(p: *Parser, indent: usize) Error!json.Value {
        var map: json.ObjectMap = .empty;
        while (p.within(indent)) |line| {
            if (line.indent != indent) return error.InvalidYaml;
            const k = try p.key(line.text) orelse break;
            const v = try p.value(k.rest, indent, true);
            const slot = try map.getOrPut(p.alloc, k.name);
            if (slot.found_existing) return error.InvalidYaml;
            slot.value_ptr.* = v;
        }
        return .{ .object = map };
    }

    const Key = struct { name: []const u8, rest: []const u8 };

    fn key(p: *Parser, text: []const u8) Error!?Key {
        if (text.len == 0 or std.mem.indexOfScalar(u8, "[{&*!|>%@`", text[0]) != null) return null;
        if (text[0] == '"' or text[0] == '\'') {
            var flow: Flow = .{ .p = p, .text = text };
            const name = flow.quoted() catch |e| switch (e) {
                error.Incomplete => return null,
                else => |x| return x,
            };
            const after = std.mem.trimStart(u8, text[flow.at..], " ");
            if (after.len == 0 or after[0] != ':' or (after.len > 1 and after[1] != ' ')) return null;
            return .{ .name = name, .rest = std.mem.trimStart(u8, after[1..], " ") };
        }
        for (text, 0..) |c, i| {
            if (c == '#' and i > 0 and text[i - 1] == ' ') return null;
            if (c == ':' and (i + 1 == text.len or text[i + 1] == ' ' or text[i + 1] == '\t'))
                return .{ .name = std.mem.trimEnd(u8, text[0..i], " \t"), .rest = std.mem.trimStart(u8, text[i + 1 ..], " \t") };
        }
        return null;
    }

    /// The value that starts at `rest` on the current line, whose own
    /// indentation is `indent`; takes every line it covers.
    fn value(p: *Parser, rest_in: []const u8, indent: usize, in_mapping: bool) Error!json.Value {
        var rest = rest_in;
        var anchor: ?[]const u8 = null;
        while (rest.len > 0 and (rest[0] == '&' or rest[0] == '!')) {
            const end = std.mem.indexOfAny(u8, rest, " \t") orelse rest.len;
            if (rest[0] == '&') anchor = rest[1..end];
            rest = std.mem.trimStart(u8, rest[end..], " \t");
        }
        const v = try p.bare(rest, indent, in_mapping);
        if (anchor) |name| try p.anchors.put(p.alloc, name, v);
        return v;
    }

    fn bare(p: *Parser, rest: []const u8, indent: usize, in_mapping: bool) Error!json.Value {
        if (rest.len == 0 or rest[0] == '#') {
            p.at += 1;
            const next = p.within(indent) orelse return .null;
            if (next.indent > indent) return p.node(indent + 1);
            return if (in_mapping and dash(next.text)) p.sequence(indent) else .null;
        }
        switch (rest[0]) {
            '|', '>' => return p.block(rest, indent),
            '*' => {
                p.at += 1;
                const end = std.mem.indexOfAny(u8, rest, " \t") orelse rest.len;
                return p.anchors.get(rest[1..end]) orelse error.InvalidYaml;
            },
            '"', '\'', '{', '[' => return p.spanning(rest),
            else => {},
        }
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(p.alloc, uncommented(rest));
        p.at += 1;
        if (uncommented(rest).len == std.mem.trimEnd(u8, rest, " \t").len) while (p.within(indent + 1)) |line| {
            if (in_mapping and try p.key(line.text) != null) return error.InvalidYaml;
            try text.append(p.alloc, ' ');
            try text.appendSlice(p.alloc, uncommented(line.text));
            p.at += 1;
        };
        const plain = text.items;
        return if (std.mem.eql(u8, plain, "~") or std.mem.eql(u8, plain, "null")) .null else .{ .string = plain };
    }

    /// Flow collections and quoted scalars run over as many lines as it takes
    /// to close them.
    fn spanning(p: *Parser, first: []const u8) Error!json.Value {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(p.alloc, first);
        p.at += 1;
        var end: FlowEnd = .{};
        var chunk = first;
        while (end.scan(chunk) == null) {
            if (p.at >= p.lines.items.len) return error.InvalidYaml;
            const line = p.lines.items[p.at];
            chunk = line.text;
            p.at += 1;
            if (first[0] == '"' or first[0] == '\'') {
                if (line.text.len == 0) try text.append(p.alloc, '\n') else {
                    if (text.items[text.items.len - 1] != '\n') try text.append(p.alloc, ' ');
                    try text.appendSlice(p.alloc, line.text);
                }
            } else {
                try text.append(p.alloc, '\n');
                try text.appendSlice(p.alloc, line.text);
            }
        }
        var flow: Flow = .{ .p = p, .text = text.items };
        const v = flow.item() catch |e| switch (e) {
            error.Incomplete => return error.InvalidYaml,
            else => |err| return err,
        };
        const after = std.mem.trimStart(u8, text.items[flow.at..], " \t");
        if (after.len > 0 and after[0] != '#') return error.InvalidYaml;
        return v;
    }

    fn block(p: *Parser, header: []const u8, indent: usize) Error!json.Value {
        var chomp: u8 = 0;
        var wanted: ?usize = null;
        for (uncommented(header)[1..]) |c| switch (c) {
            '-', '+' => chomp = c,
            '1'...'9' => wanted = indent + (c - '0'),
            else => return error.InvalidYaml,
        };
        p.at += 1;
        var text: std.ArrayList(u8) = .empty;
        var column = wanted;
        while (p.at < p.lines.items.len) : (p.at += 1) {
            const line = p.lines.items[p.at];
            if (line.text.len == 0) {
                try text.append(p.alloc, '\n');
                continue;
            }
            const start = column orelse line.indent;
            if (line.indent < start or (line.indent <= indent and !(indent == 0 and p.depth <= 1 and column != null and column.? == 0))) break;
            column = start;
            try text.appendNTimes(p.alloc, ' ', line.indent - start);
            try text.appendSlice(p.alloc, line.text);
            try text.append(p.alloc, '\n');
        }
        const body = std.mem.trimEnd(u8, text.items, "\n");
        const all = switch (chomp) {
            '-' => body,
            '+' => text.items,
            else => if (body.len == 0) body else text.items[0 .. body.len + 1],
        };
        if (header[0] == '|') return .{ .string = all };
        return .{ .string = try folded(p.alloc, all) };
    }
};

fn folded(alloc: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    const body = std.mem.trimEnd(u8, text, "\n");
    var i: usize = 0;
    while (i < body.len) {
        const c = body[i];
        if (c != '\n') {
            try out.append(alloc, c);
            i += 1;
            continue;
        }
        const start = i;
        while (body[i] == '\n') i += 1;
        const previous = if (std.mem.lastIndexOfScalar(u8, body[0..start], '\n')) |at| at + 1 else 0;
        const indented = body[i] == ' ' or (previous < start and body[previous] == ' ');
        if (indented) try out.appendNTimes(alloc, '\n', i - start) else if (i - start == 1) try out.append(alloc, ' ') else try out.appendNTimes(alloc, '\n', i - start - 1);
    }
    try out.appendSlice(alloc, text[body.len..]);
    return out.items;
}

fn dash(text: []const u8) bool {
    return text[0] == '-' and (text.len == 1 or text[1] == ' ');
}

fn uncommented(text: []const u8) []const u8 {
    var i: usize = 1;
    while (i < text.len) : (i += 1) if (text[i] == '#' and (text[i - 1] == ' ' or text[i - 1] == '\t')) return std.mem.trimEnd(u8, text[0..i], " \t");
    return std.mem.trimEnd(u8, text, " \t");
}

const Flow = struct {
    p: *Parser,
    text: []const u8,
    at: usize = 0,

    const FlowError = error{Incomplete} || Error;

    fn skip(f: *Flow) FlowError!u8 {
        while (f.at < f.text.len) : (f.at += 1) switch (f.text[f.at]) {
            ' ', '\t', '\n' => {},
            '#' => f.at = (std.mem.indexOfScalarPos(u8, f.text, f.at, '\n') orelse return error.Incomplete),
            else => |c| return c,
        };
        return error.Incomplete;
    }

    fn item(f: *Flow) FlowError!json.Value {
        if (f.p.depth > 100) return error.InvalidYaml;
        f.p.depth += 1;
        defer f.p.depth -= 1;
        switch (try f.skip()) {
            '"', '\'' => return .{ .string = try f.quoted() },
            '*' => {
                f.at += 1;
                return f.p.anchors.get(try f.anchor()) orelse error.InvalidYaml;
            },
            '&' => {
                f.at += 1;
                const name = try f.anchor();
                const v = try f.item();
                try f.p.anchors.put(f.p.alloc, name, v);
                return v;
            },
            '[' => {
                f.at += 1;
                var list: json.Array = .init(f.p.alloc);
                while (try f.skip() != ']') {
                    try list.append(try f.item());
                    if (try f.skip() == ',') f.at += 1 else if (f.text[f.at] != ']') return error.InvalidYaml;
                }
                f.at += 1;
                return .{ .array = list };
            },
            '{' => {
                f.at += 1;
                var map: json.ObjectMap = .empty;
                while (try f.skip() != '}') {
                    const name = try f.item();
                    var v: json.Value = .null;
                    if (try f.skip() == ':') {
                        f.at += 1;
                        const c = try f.skip();
                        if (c != ',' and c != '}') v = try f.item();
                    }
                    if (name != .string or map.contains(name.string)) return error.InvalidYaml;
                    try map.put(f.p.alloc, name.string, v);
                    if (try f.skip() == ',') f.at += 1 else if (f.text[f.at] != '}') return error.InvalidYaml;
                }
                f.at += 1;
                return .{ .object = map };
            },
            ',', ']', '}', ':' => return error.InvalidYaml,
            else => {
                const plain = f.word();
                return if (std.mem.eql(u8, plain, "~") or std.mem.eql(u8, plain, "null")) .null else .{ .string = plain };
            },
        }
    }

    fn anchor(f: *Flow) Error![]const u8 {
        const start = f.at;
        while (f.at < f.text.len and std.mem.indexOfScalar(u8, " \t\n,[]{}", f.text[f.at]) == null) f.at += 1;
        if (start == f.at) return error.InvalidYaml;
        return f.text[start..f.at];
    }

    fn word(f: *Flow) []const u8 {
        const start = f.at;
        while (f.at < f.text.len) : (f.at += 1) switch (f.text[f.at]) {
            ',', ']', '}', '[', '{', '\n' => break,
            ':' => if (separator(f.text, f.at)) break,
            '#' => if (f.at > start and f.text[f.at - 1] == ' ') break,
            else => {},
        };
        return std.mem.trim(u8, f.text[start..f.at], " \t");
    }

    fn quoted(f: *Flow) FlowError![]const u8 {
        const quote = f.text[f.at];
        const alloc = f.p.alloc;
        f.at += 1;
        var out: std.ArrayList(u8) = .empty;
        while (f.at < f.text.len) : (f.at += 1) {
            const c = f.text[f.at];
            if (c == quote) {
                if (quote == '\'' and f.at + 1 < f.text.len and f.text[f.at + 1] == '\'') f.at += 1 else {
                    f.at += 1;
                    return out.items;
                }
            }
            if (c != '\\' or quote == '\'') {
                try out.append(alloc, c);
                continue;
            }
            f.at += 1;
            if (f.at >= f.text.len) return error.Incomplete;
            const digits: usize = switch (f.text[f.at]) {
                'x' => 2,
                'u' => 4,
                'U' => 8,
                else => |e| {
                    const plain = "0abtnvfre\"/\\ N_";
                    const meant = [_][]const u8{ "\x00", "\x07", "\x08", "\t", "\n", "\x0b", "\x0c", "\r", "\x1b", "\"", "/", "\\", " ", "\u{85}", "\u{a0}" };
                    try out.appendSlice(alloc, meant[std.mem.indexOfScalar(u8, plain, e) orelse return error.InvalidYaml]);
                    continue;
                },
            };
            if (f.at + digits >= f.text.len) return error.Incomplete;
            const code = std.fmt.parseInt(u21, f.text[f.at + 1 ..][0..digits], 16) catch return error.InvalidYaml;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(code, &buf) catch return error.InvalidYaml;
            try out.appendSlice(alloc, buf[0..n]);
            f.at += digits;
        }
        return error.Incomplete;
    }
};

fn expectYaml(expected: []const u8, text: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const got = try json.Stringify.valueAlloc(arena.allocator(), try parse(arena.allocator(), text), .{});
    try std.testing.expectEqualStrings(expected, got);
}

test parse {
    try expectYaml(
        \\{"name":"CI: all","on":{"workflow_dispatch":{"inputs":{"target":{"description":"Where to","type":"choice","required":"true","options":["dev","prod"]},"count":{"type":"number","default":"3"}}},"push":null},"jobs":{"a":{"runs-on":"x","steps":[{"run":"echo '#1'\n  two\n"},{"uses":"x@v1","with":{"a":"b: c"}}]}}}
    ,
        \\# a workflow
        \\name: "CI: all" # its name
        \\on:
        \\  workflow_dispatch:
        \\    inputs:
        \\      target:
        \\        description: Where
        \\          to
        \\        type: choice
        \\        required: true
        \\        options:
        \\        - dev
        \\        - 'prod'
        \\      count: {type: number, default: 3}
        \\  push:
        \\
        \\jobs:
        \\  a:
        \\    runs-on: x
        \\    steps:
        \\      - run: |
        \\          echo '#1'
        \\            two
        \\
        \\      - uses: x@v1
        \\        with:
        \\          a: "b: c"
    );
    try expectYaml("[\"push\",\"workflow_dispatch\"]", "[push,\n  workflow_dispatch] # both\n");
    try expectYaml("{\"a\":[\"x\",[\"y\"]],\"b\":[\"x\",[\"y\"]],\"c\":\"one two\\nthree\"}", "a: &list\n  - x\n  - - y\nb: *list\nc: >-\n  one\n  two\n\n  three\n");
    try expectYaml("\"it's\"", "--- 'it''s'\n");
    try expectYaml("{\"a\":\"\u{e9}\\t\",\"b\":\"x:y\"}", "a: \"\\xe9\\t\"\nb: x:y\n...\n");
    try expectYaml("null", "# nothing\n");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "a: [1", "a: 1\n b: 2", "a: *none", "a: 1\na: 2", "a: \"x\" y", "a: |x\n  b", "\ta: 1" }) |bad|
        try std.testing.expectError(error.InvalidYaml, parse(arena.allocator(), bad));
}

test "yaml plain scalars can contain a colon followed by an apostrophe" {
    try expectYaml("{\"args\":[\"filter:'open\"]}", "args: [filter:'open]");
}

test "yaml flow aliases, duplicate keys and first line folding" {
    try expectYaml("{\"options\":[\"dev\",\"dev\"]}", "options: [&primary dev, *primary]");
    try expectYaml("{\"name\":\"A build job\"}", "name: >-\n  A build\n  job\n");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.InvalidYaml, parse(arena.allocator(), "{default: staging, default: production}"));
}

test "yaml long multiline lists consume bounded space" {
    const memory = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(memory);
    var buffer = std.heap.FixedBufferAllocator.init(memory);
    const text = "[\n" ++ @import("tests/fixtures.zig").repeat("  item,\n", 512) ++ "]";
    const value = try parse(buffer.allocator(), text);
    try std.testing.expectEqual(512, value.array.items.len);
}
