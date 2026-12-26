//! The templates new issues and pull requests start from. A form is filled in
//! as text, read back, and written the way fj writes its answers.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const issue = @import("fj_issue.zig");
const regex = @import("regex.zig");
const shape = @import("shape.zig");
const yaml = @import("yaml.zig");

pub const File = struct { text: []const u8, form: bool };

pub const Filled = struct {
    body: []const u8,
    labels: ?[]const []const u8 = null,
    ref: ?[]const u8 = null,
};

/// The body the template makes of `given`, or of what the editor leaves.
pub fn fill(ctx: *Ctx, file: File, given: ?[]const u8) !Filled {
    if (!file.form) {
        const matter, const rest = frontMatter(file.text);
        const v = if (matter) |m| try readYaml(ctx, m) else .null;
        return .{ .body = given orelse try issue.edit(ctx, "fj.md", rest), .labels = try labels(ctx, v), .ref = optional(v, "ref") };
    }
    const v = try readYaml(ctx, file.text);
    const items = try readItems(ctx, v);
    const answered = given orelse try issue.edit(ctx, "fj.md", try blankForm(ctx.alloc, items));
    return .{ .body = try content(ctx.alloc, items, try readForm(ctx, items, answered)), .labels = try labels(ctx, v), .ref = optional(v, "ref") };
}

fn frontMatter(text: []const u8) struct { ?[]const u8, []const u8 } {
    const start: usize = if (std.mem.startsWith(u8, text, "---\n")) 4 else if (std.mem.startsWith(u8, text, "---\r\n")) 5 else return .{ null, text };
    for ([_][]const u8{ "\n---\n", "\r\n---\r\n" }) |end|
        if (std.mem.indexOf(u8, text[start..], end)) |at| return .{ text[start..][0..at], text[start + at + end.len ..] };
    return .{ null, text };
}

fn readYaml(ctx: *Ctx, text: []const u8) !json.Value {
    var line: usize = 0;
    return yaml.parse(ctx.alloc, text, &line) catch |e| switch (e) {
        error.InvalidYaml => ctx.fail("cannot read the template: unexpected YAML on line {d}", .{line}),
        else => |x| x,
    };
}

fn labels(ctx: *Ctx, template: json.Value) !?[]const []const u8 {
    const v = shape.at(template, "labels");
    if (v == .null) return null;
    if (v != .array) return ctx.fail("cannot read the template: labels is not a list", .{});
    const out = try ctx.alloc.alloc([]const u8, v.array.items.len);
    for (v.array.items, out) |l, *o| o.* = if (l == .string) l.string else return ctx.fail("cannot read the template: labels is not a list of names", .{});
    return out;
}

fn optional(v: json.Value, path: []const u8) ?[]const u8 {
    const found = shape.at(v, path);
    return if (found == .string) found.string else null;
}

const Kind = enum { markdown, textarea, input, dropdown, checkboxes };

const Item = struct {
    kind: Kind,
    label: []const u8 = "",
    /// The text of a markdown item, which has no label.
    description: ?[]const u8 = null,
    value: []const u8 = "",
    render: ?[]const u8 = null,
    required: bool = false,
    number: bool = false,
    pattern: ?[]const u8 = null,
    multiple: bool = false,
    options: []const Option = &.{},
    in_form: bool = true,
    in_content: bool = true,

    fn requirement(item: Item) ?[]const u8 {
        if (item.required) return if (item.multiple) "Must select at least one option." else "Must select exactly one option.";
        return if (item.multiple) null else "Must select at most one option.";
    }
};

const Option = struct {
    label: []const u8,
    required: bool = false,
    in_form: bool = true,
    in_content: bool = true,

    fn shown(o: Option, alloc: Allocator) ![]const u8 {
        return if (o.required) std.mem.concat(alloc, u8, &.{ "(required) ", o.label }) else o.label;
    }
};

fn readItems(ctx: *Ctx, template: json.Value) ![]const Item {
    const body = shape.at(template, "body");
    if (body != .array) return ctx.fail("cannot read the template: it has no body", .{});
    const out = try ctx.alloc.alloc(Item, body.array.items.len);
    for (body.array.items, out) |v, *item| {
        const kind = std.meta.stringToEnum(Kind, shape.text(v, "type")) orelse return ctx.fail("cannot read the template: unknown field type \"{s}\"", .{shape.text(v, "type")});
        item.* = .{ .kind = kind };
        item.in_form, item.in_content = visibility(v, kind != .markdown);
        if (kind == .markdown) {
            item.description = optional(v, "attributes.value") orelse return ctx.fail("cannot read the template: a markdown field has no value", .{});
            continue;
        }
        item.label = optional(v, "attributes.label") orelse return ctx.fail("cannot read the template: a field has no label", .{});
        item.description = optional(v, "attributes.description");
        item.value = shape.text(v, "attributes.value");
        item.render = optional(v, "attributes.render");
        item.multiple = truth(v, "attributes.multiple");
        item.required = kind != .checkboxes and truth(v, "validations.required");
        item.number = truth(v, "validations.is_number");
        item.pattern = optional(v, "validations.regex");
        if (kind != .dropdown and kind != .checkboxes) continue;
        const options = try ctx.alloc.alloc(Option, shape.elements(v, "attributes.options").len);
        for (shape.elements(v, "attributes.options"), options) |o, *option| {
            option.* = .{ .label = (if (kind == .checkboxes) optional(o, "label") else if (o == .string) o.string else null) orelse return ctx.fail("cannot read the template: an option of {s} has no label", .{item.label}) };
            if (kind == .dropdown) continue;
            option.required = truth(o, "required");
            option.in_form, option.in_content = visibility(o, true);
        }
        item.options = options;
    }
    return out;
}

fn truth(v: json.Value, path: []const u8) bool {
    return std.mem.eql(u8, shape.text(v, path), "true");
}

fn visibility(v: json.Value, content_too: bool) struct { bool, bool } {
    if (shape.at(v, "visible") == .null) return .{ true, content_too };
    var seen = [2]bool{ false, false };
    for (shape.elements(v, "visible")) |place| if (place == .string) {
        if (std.mem.eql(u8, place.string, "form")) seen[0] = true;
        if (std.mem.eql(u8, place.string, "content")) seen[1] = true;
    };
    return .{ seen[0], seen[1] };
}

/// Markdown put together from blocks, with the line endings between them that
/// fj's own writer (comrak's) leaves.
const Markdown = struct {
    alloc: Allocator,
    out: std.ArrayList(u8) = .empty,
    prefix: []const u8 = "",
    /// Line endings owed before the next text.
    due: u8 = 0,
    line_start: bool = true,
    /// Inside a list item, where blocks are not set apart by an empty line.
    tight: bool = false,

    fn write(m: *Markdown, text: []const u8) !void {
        if (m.tight) m.due = @min(m.due, 1);
        const written = m.out.items;
        var there: usize = if (std.mem.endsWith(u8, written, "\n\n")) 2 else if (std.mem.endsWith(u8, written, "\n")) 1 else 0;
        while (m.due > 0) : (m.due -= 1) {
            if (m.out.items.len == 0) continue;
            if (there > 0) {
                there -= 1;
                continue;
            }
            try m.out.append(m.alloc, '\n');
            m.line_start = true;
            if (m.due > 1) try m.out.appendSlice(m.alloc, m.prefix);
        }
        for (text) |c| {
            if (m.line_start) try m.out.appendSlice(m.alloc, m.prefix);
            try m.out.append(m.alloc, c);
            m.line_start = c == '\n';
        }
    }

    fn endBlock(m: *Markdown) void {
        m.due = 2;
    }

    fn heading(m: *Markdown, label: []const u8) !void {
        try m.write("### ");
        try m.write(label);
        m.endBlock();
    }

    fn paragraph(m: *Markdown, text: []const u8) !void {
        try m.write(text);
        try m.write(if (std.mem.endsWith(u8, text, "\n")) "\n" else "\n\n");
    }

    fn option(m: *Markdown, ticked: bool, label: []const u8) !void {
        try m.write(if (ticked) "- [x] " else "- [ ] ");
        m.prefix = "  ";
        m.tight = true;
        try m.write(label);
        m.prefix = "";
        m.tight = false;
        m.due = @max(m.due, 1);
    }

    fn done(m: *Markdown) ![]const u8 {
        if (m.out.items.len > 0 and !std.mem.endsWith(u8, m.out.items, "\n")) try m.out.append(m.alloc, '\n');
        return m.out.items;
    }
};

fn blankForm(alloc: Allocator, items: []const Item) ![]const u8 {
    var m: Markdown = .{ .alloc = alloc };
    for (items) |item| {
        if (!item.in_form) continue;
        if (item.kind != .markdown) try m.heading(item.label);
        if (item.description) |d| try m.paragraph(d);
        for (try rules(alloc, item)) |r| try m.paragraph(r);
        switch (item.kind) {
            .markdown => {},
            .textarea => try m.write(try std.fmt.allocPrint(alloc, "~~~~~ {s}\n{s}\n~~~~~\n\n", .{ item.render orelse "markdown", item.value })),
            .input => {
                try m.write("> ");
                m.prefix = "> ";
                try m.write(item.value);
                m.prefix = "";
                m.endBlock();
            },
            .dropdown, .checkboxes => {
                for (item.options) |o| if (o.in_form) try m.option(false, try o.shown(alloc));
                try m.write("\n");
            },
        }
    }
    return m.done();
}

/// What a form says about a field between its description and its value.
fn rules(alloc: Allocator, item: Item) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    switch (item.kind) {
        .markdown, .checkboxes => {},
        .dropdown => if (item.requirement()) |r| try out.append(alloc, r),
        .textarea, .input => {
            if (item.required) try out.append(alloc, "Required.");
            if (item.kind == .input and item.number) try out.append(alloc, "Must be a number.");
            if (item.kind == .input) if (item.pattern) |p| try out.append(alloc, try std.fmt.allocPrint(alloc, "Must match the following regex: `{s}`.", .{p}));
        },
    }
    return out.items;
}

const Answer = union(enum) { text: []const u8, ticks: []const bool, nothing };

const Reader = struct {
    ctx: *Ctx,
    lines: std.mem.SplitIterator(u8, .scalar),
    number: usize = 0,

    fn next(r: *Reader) ?[]const u8 {
        const line = r.lines.next() orelse return null;
        r.number += 1;
        return std.mem.trimEnd(u8, line, "\r");
    }

    fn peek(r: *Reader) ?[]const u8 {
        return std.mem.trimEnd(u8, r.lines.peek() orelse return null, "\r");
    }

    /// The next line that is not empty.
    fn filled(r: *Reader) ![]const u8 {
        while (r.next()) |line| if (std.mem.trim(u8, line, " \t").len > 0) return line;
        return r.ctx.fail("the form ends too early", .{});
    }

    fn wrong(r: *Reader, why: []const u8) Ctx.Error {
        return r.ctx.fail("unexpected content on line {d}: {s}", .{ r.number, why });
    }

    /// Reads past `text`, which must still be there.
    fn expect(r: *Reader, text: []const u8) !void {
        var wanted = std.mem.tokenizeAny(u8, text, "\r\n");
        while (wanted.next()) |w| {
            const line = std.mem.trim(u8, w, " \t");
            if (line.len > 0 and !std.mem.eql(u8, line, std.mem.trim(u8, try r.filled(), " \t"))) return r.wrong("modified content");
        }
    }

    fn heading(r: *Reader, label: []const u8) !void {
        const line = std.mem.trim(u8, try r.filled(), " \t");
        if (!std.mem.startsWith(u8, line, "### ") or !std.mem.eql(u8, std.mem.trim(u8, line[4..], " \t"), std.mem.trim(u8, label, " \t\r\n"))) return r.wrong("expected header");
    }

    fn fenced(r: *Reader, item: Item) ![]const u8 {
        const info = item.render orelse "markdown";
        const open = std.mem.trimStart(u8, try r.filled(), " ");
        const fence = open.len - std.mem.trimStart(u8, open, "~").len;
        if (fence < 3 or !std.mem.eql(u8, std.mem.trim(u8, open[fence..], " \t"), info))
            return r.wrong(try std.fmt.allocPrint(r.ctx.alloc, "expected `{s}` codeblock", .{info}));
        var out: std.ArrayList(u8) = .empty;
        while (r.next()) |line| {
            const bare = std.mem.trim(u8, line, " \t");
            if (bare.len >= fence and std.mem.trimStart(u8, bare, "~").len == 0) break;
            try out.print(r.ctx.alloc, "{s}\n", .{line});
        }
        if (item.required and std.mem.trim(u8, out.items, " \t\r\n").len == 0) return r.wrong("missing required field");
        return out.items;
    }

    fn quoted(r: *Reader, item: Item) ![]const u8 {
        var line = std.mem.trimStart(u8, try r.filled(), " ");
        if (line[0] != '>') return r.wrong("expected block quote");
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            try out.print(r.ctx.alloc, "{s}\n", .{std.mem.trim(u8, line[1..], " \t")});
            line = std.mem.trimStart(u8, r.peek() orelse break, " ");
            if (line.len == 0 or line[0] != '>') break;
            _ = r.next();
        }
        const text = std.mem.trim(u8, out.items, "\n");
        if (item.required and text.len == 0) return r.wrong("missing required field");
        if (std.mem.indexOf(u8, text, "\n\n") != null) return r.wrong("cannot submit multiline value");
        if (item.number and !isNumber(text)) return r.wrong("submitted value must be a number");
        if (item.pattern) |p| if (!(regex.matches(r.ctx.alloc, p, text) catch |e| switch (e) {
            error.InvalidRegex => return r.ctx.fail("cannot check {s}: invalid or unsupported regex {s}", .{ item.label, p }),
            else => |x| return x,
        })) return r.wrong(try std.fmt.allocPrint(r.ctx.alloc, "must match regex \"{s}\"", .{p}));
        return text;
    }

    fn ticks(r: *Reader, item: Item) ![]const bool {
        const out = try r.ctx.alloc.alloc(bool, item.options.len);
        var count: usize = 0;
        for (item.options, out) |o, *ticked| {
            ticked.* = false;
            if (!o.in_form) continue;
            const line = std.mem.trim(u8, try r.filled(), " \t");
            if (line.len < 5 or !std.mem.startsWith(u8, line, "- [") or line[4] != ']') return r.wrong("expected task list");
            if (!std.mem.eql(u8, std.mem.trim(u8, line[5..], " \t"), std.mem.trim(u8, try o.shown(r.ctx.alloc), " \t\r\n"))) return r.wrong("modified content");
            ticked.* = line[3] != ' ';
            count += @intFromBool(ticked.*);
            if (o.required and !ticked.*) return r.wrong("option is required");
        }
        if (r.peek()) |line| if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "- [")) return r.wrong("unexpected extra item");
        if (item.kind == .checkboxes) return out;
        if (count > 1 and !item.multiple) return r.wrong("only one item can be selected");
        if (count == 0 and item.required) return r.wrong("at least one item must be checked");
        return out;
    }
};

fn isNumber(text: []const u8) bool {
    var rest = if (std.mem.startsWith(u8, text, "-")) text[1..] else text;
    if (!digits(&rest)) return false;
    if (rest.len > 0 and rest[0] == '.') {
        rest = rest[1..];
        if (!digits(&rest)) return false;
    }
    if (rest.len > 0 and (rest[0] == 'e' or rest[0] == 'E')) {
        rest = rest[1..];
        if (rest.len > 0 and (rest[0] == '-' or rest[0] == '+')) rest = rest[1..];
        if (!digits(&rest)) return false;
    }
    return rest.len == 0;
}

fn digits(rest: *[]const u8) bool {
    var n: usize = 0;
    while (n < rest.len and std.ascii.isDigit(rest.*[n])) n += 1;
    rest.* = rest.*[n..];
    return n > 0;
}

fn readForm(ctx: *Ctx, items: []const Item, form: []const u8) ![]const Answer {
    var r: Reader = .{ .ctx = ctx, .lines = std.mem.splitScalar(u8, form, '\n') };
    const out = try ctx.alloc.alloc(Answer, items.len);
    for (items, out) |item, *answer| {
        answer.* = .nothing;
        if (!item.in_form) continue;
        if (item.kind != .markdown) try r.heading(item.label);
        if (item.description) |d| try r.expect(d);
        for (try rules(ctx.alloc, item)) |rule| try r.expect(rule);
        answer.* = switch (item.kind) {
            .markdown => .nothing,
            .textarea => .{ .text = try r.fenced(item) },
            .input => .{ .text = try r.quoted(item) },
            .dropdown, .checkboxes => .{ .ticks = try r.ticks(item) },
        };
    }
    return out;
}

fn content(alloc: Allocator, items: []const Item, answers: []const Answer) ![]const u8 {
    const none = "_No response_\n\n";
    var m: Markdown = .{ .alloc = alloc };
    for (items, answers) |item, answer| {
        if (!item.in_content) continue;
        if (item.kind == .markdown) {
            try m.paragraph(item.description.?);
            continue;
        }
        try m.heading(item.label);
        const text = if (answer == .text) answer.text else "";
        const ticked: []const bool = if (answer == .ticks) answer.ticks else &.{};
        switch (item.kind) {
            .markdown => unreachable,
            .textarea => if (std.mem.trim(u8, text, " \t\r\n").len == 0) {
                try m.write(none);
            } else if (item.render) |render| {
                try codeBlock(&m, render, text);
            } else {
                try m.write(text);
                try m.write("\n");
            },
            .input => if (text.len == 0) try m.write(none) else {
                try m.write(text);
                try m.write("\n\n");
            },
            .dropdown => {
                var first = true;
                for (item.options, 0..) |o, i| {
                    if (i >= ticked.len or !ticked[i]) continue;
                    if (!first) try m.write(", ");
                    try m.write(o.label);
                    first = false;
                }
                m.endBlock();
                if (first) try m.write(none);
            },
            .checkboxes => for (item.options, 0..) |o, i| {
                if (o.in_content) try m.option(i < ticked.len and ticked[i], o.label);
            },
        }
    }
    return m.done();
}

fn codeBlock(m: *Markdown, info: []const u8, text: []const u8) !void {
    const mark: u8 = if (std.mem.indexOfScalar(u8, info, '`') != null) '~' else '`';
    var longest: usize = 0;
    var run: usize = 0;
    for (text) |c| {
        run = if (c == mark) run + 1 else 0;
        longest = @max(longest, run);
    }
    const marks = try m.alloc.alloc(u8, @max(3, longest + 1));
    @memset(marks, mark);
    m.endBlock();
    try m.write(marks);
    try m.write(info);
    m.due = 1;
    try m.write(text);
    m.due = 1;
    try m.write(marks);
    m.endBlock();
}
