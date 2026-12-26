//! Unified diffs narrowed to files or summarized, as `gt pr diff` offers:
//! Forgejo's API only serves whole ones.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const common = @import("gt_common.zig");
const surface = @import("surface.zig");
const term = @import("../term.zig");
const Invocation = surface.Invocation;
const startsWith = std.mem.startsWith;
const eql = std.mem.eql;

pub const flags = [_][]const u8{ "color", "exclude", "name-only", "name-status", "path", "stat" };

pub const File = struct {
    /// Where the file is after the change, or was before it was deleted.
    path: []const u8 = "",
    old: []const u8 = "",
    status: u8 = 'M',
    added: usize = 0,
    removed: usize = 0,
    binary: bool = false,
    text: []const u8 = "",
};

pub const Options = struct {
    paths: []const []const u8,
    excludes: []const []const u8,
    name_only: bool,
    name_status: bool,
    stat: bool,
    color: []const u8,

    pub fn read(ctx: *Ctx, inv: *const Invocation) !Options {
        const o: Options = .{
            .paths = try each(ctx, inv, "path"),
            .excludes = try each(ctx, inv, "exclude"),
            .name_only = inv.on("name-only"),
            .name_status = inv.on("name-status"),
            .stat = inv.on("stat"),
            .color = try common.choice(ctx, inv, "color", &.{ "auto", "always", "never" }),
        };
        if (@as(u8, @intFromBool(o.name_only)) + @intFromBool(o.name_status) + @intFromBool(o.stat) > 1) return common.usage(ctx, "--name-only, --name-status and --stat cannot be combined", .{});
        for ([_][]const []const u8{ o.paths, o.excludes }) |list| for (list) |pattern| {
            if (std.mem.trim(u8, pattern, " \t").len == 0) return common.usage(ctx, "--path and --exclude require a pattern", .{});
        };
        return o;
    }

    pub fn narrowed(o: Options) bool {
        return o.paths.len + o.excludes.len > 0;
    }

    pub fn summary(o: Options) bool {
        return o.name_only or o.name_status or o.stat;
    }

    fn keeps(o: Options, file: File) bool {
        return (o.paths.len == 0 or matchesAny(o.paths, file)) and !matchesAny(o.excludes, file);
    }

    /// Writes the diff, or the part or summary of it that was asked for.
    pub fn write(o: Options, ctx: *Ctx, diff: []const u8) !u8 {
        var text = diff;
        if (o.narrowed() or o.summary()) {
            var kept: std.ArrayList(File) = .empty;
            for (try parse(ctx.alloc, diff)) |file| if (o.keeps(file)) try kept.append(ctx.alloc, file);
            if (kept.items.len == 0 and o.narrowed()) try common.warn(ctx, "no changed file matches --path and --exclude", .{});
            if (o.summary()) return o.summarize(ctx, kept.items);
            var parts: std.ArrayList(u8) = .empty;
            for (kept.items) |file| try parts.appendSlice(ctx.alloc, file.text);
            text = parts.items;
        }
        const colored = eql(u8, o.color, "always") or (eql(u8, o.color, "auto") and ctx.color);
        if (!ctx.stdout_tty and !colored) {
            try ctx.out.writeAll(text);
            return 0;
        }
        try ctx.startPager();
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            if (raw.len == 0 and lines.peek() == null) break;
            const line = try term.clean(ctx.alloc, std.mem.trimEnd(u8, raw, "\r"), false);
            const style: ?[]const u8 = if (colored) styleOf(line) else null;
            if (style) |s| try ctx.out.print("\x1b[{s}m{s}\x1b[0m\n", .{ s, line }) else try ctx.out.print("{s}\n", .{line});
        }
        return 0;
    }

    pub fn summarize(o: Options, ctx: *Ctx, files: []const File) !u8 {
        if (o.stat) return writeStat(ctx, files);
        for (files) |file| {
            const path = try shown(ctx, file.path);
            if (o.name_only) {
                try ctx.out.print("{s}\n", .{path});
            } else if (file.status == 'R') {
                try ctx.out.print("R\t{s}\t{s}\n", .{ try shown(ctx, file.old), path });
            } else try ctx.out.print("{c}\t{s}\n", .{ file.status, path });
        }
        return 0;
    }
};

/// Piped names stay exact, so that they can be passed on.
fn shown(ctx: *Ctx, path: []const u8) ![]const u8 {
    return if (ctx.stdout_tty) term.clean(ctx.alloc, path, false) else path;
}

fn styleOf(line: []const u8) ?[]const u8 {
    for ([_][]const u8{ "diff --git", "index ", "--- ", "+++ ", "new file mode", "deleted file mode" }) |p| if (startsWith(u8, line, p)) return "1";
    if (startsWith(u8, line, "@@")) return "36";
    if (startsWith(u8, line, "+")) return "32";
    if (startsWith(u8, line, "-")) return "31";
    return null;
}

fn each(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (eql(u8, n, name)) try all.append(ctx.alloc, v);
    return all.items;
}

pub fn parse(alloc: Allocator, diff: []const u8) ![]const File {
    var files: std.ArrayList(File) = .empty;
    var hunk = false;
    var start: usize = 0;
    var i: usize = 0;
    while (i < diff.len) {
        const end = if (std.mem.indexOfScalarPos(u8, diff, i, '\n')) |n| n + 1 else diff.len;
        const line = std.mem.trimEnd(u8, diff[i..end], "\r\n");
        if (startsWith(u8, line, "diff --git ")) {
            const names = try splitHeader(alloc, line["diff --git ".len..]);
            try files.append(alloc, .{ .old = names[0], .path = names[1] });
            hunk = false;
            start = i;
        }
        i = end;
        if (files.items.len == 0) continue;
        const f = &files.items[files.items.len - 1];
        f.text = diff[start..end];
        if (hunk and startsWith(u8, line, "+")) {
            f.added += 1;
        } else if (hunk and startsWith(u8, line, "-")) {
            f.removed += 1;
        } else if (startsWith(u8, line, "@@")) {
            hunk = true;
        } else if (hunk) {
            continue;
        } else if (startsWith(u8, line, "new file mode")) {
            f.status = 'A';
        } else if (startsWith(u8, line, "deleted file mode")) {
            f.status = 'D';
        } else if (startsWith(u8, line, "rename from ")) {
            f.status = 'R';
            f.old = try unquote(alloc, line["rename from ".len..]);
        } else if (startsWith(u8, line, "rename to ")) {
            f.status = 'R';
            f.path = try unquote(alloc, line["rename to ".len..]);
        } else if (startsWith(u8, line, "--- ")) {
            if (try headerPath(alloc, line, "a/")) |p| f.old = p;
        } else if (startsWith(u8, line, "+++ ")) {
            f.path = try headerPath(alloc, line, "b/") orelse f.old;
        } else if (startsWith(u8, line, "Binary files ") or startsWith(u8, line, "GIT binary patch")) {
            f.binary = true;
        }
    }
    return files.items;
}

/// The path of a `---` or `+++` line, null for `/dev/null`. Git ends one that
/// has spaces with a tab.
pub fn headerPath(alloc: Allocator, line: []const u8, prefix: []const u8) !?[]const u8 {
    const path = try unquote(alloc, std.mem.trimEnd(u8, line[4..], "\t"));
    if (eql(u8, path, "/dev/null")) return null;
    return strip(path, prefix);
}

fn strip(s: []const u8, prefix: []const u8) []const u8 {
    return if (startsWith(u8, s, prefix)) s[prefix.len..] else s;
}

/// Both paths of `diff --git a/X b/Y`. A name that holds ` b/` is ambiguous,
/// so equal names are tried first.
fn splitHeader(alloc: Allocator, rest: []const u8) ![2][]const u8 {
    if (startsWith(u8, rest, "\"")) if (quotedEnd(rest)) |end|
        return .{ strip(try unquote(alloc, rest[0..end]), "a/"), strip(try unquote(alloc, std.mem.trimStart(u8, rest[end..], " ")), "b/") };
    if (std.mem.indexOf(u8, rest, " \"")) |i| return .{ strip(rest[0..i], "a/"), strip(try unquote(alloc, rest[i + 1 ..]), "b/") };
    if (rest.len % 2 == 1) {
        const left = rest[0 .. rest.len / 2];
        const right = rest[rest.len / 2 + 1 ..];
        if (startsWith(u8, left, "a/") and startsWith(u8, right, "b/") and eql(u8, left[2..], right[2..])) return .{ left[2..], right[2..] };
    }
    const i = std.mem.indexOf(u8, rest, " b/") orelse return .{ strip(rest, "a/"), "" };
    return .{ strip(rest[0..i], "a/"), rest[i + 3 ..] };
}

fn quotedEnd(s: []const u8) ?usize {
    var i: usize = 1;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '\\' => i += 1,
        '"' => return i + 1,
        else => {},
    };
    return null;
}

/// A path as git's C-style quoting wrote it.
fn unquote(alloc: Allocator, s: []const u8) ![]const u8 {
    if (s.len < 2 or s[0] != '"' or s[s.len - 1] != '"') return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 1;
    while (i < s.len - 1) : (i += 1) {
        if (s[i] != '\\') {
            try out.append(alloc, s[i]);
            continue;
        }
        i += 1;
        const c = s[i];
        if (c >= '0' and c <= '3' and i + 3 < s.len) {
            try out.append(alloc, std.fmt.parseInt(u8, s[i .. i + 3], 8) catch return s);
            i += 2;
            continue;
        }
        try out.append(alloc, switch (c) {
            'a' => 7,
            'b' => 8,
            't' => '\t',
            'n' => '\n',
            'v' => 11,
            'f' => 12,
            'r' => '\r',
            else => c,
        });
    }
    return out.items;
}

fn matchesAny(patterns: []const []const u8, file: File) bool {
    for (patterns) |p| if (matches(p, file.path) or (file.old.len > 0 and !eql(u8, file.old, file.path) and matches(p, file.old))) return true;
    return false;
}

/// A file, a directory, or a glob where `*` stays within a directory and
/// `**` crosses them. Without a slash it names a file in any directory.
pub fn matches(given: []const u8, path: []const u8) bool {
    const pattern = strip(given, "./");
    if (pattern.len == 0 or eql(u8, pattern, ".")) return true;
    if (std.mem.endsWith(u8, pattern, "/")) return startsWith(u8, path, pattern);
    const bare = std.mem.indexOfScalar(u8, pattern, '/') == null;
    if (std.mem.indexOfAny(u8, pattern, "*?") == null) {
        if (startsWith(u8, path, pattern) and (path.len == pattern.len or path[pattern.len] == '/')) return true;
        return bare and path.len > pattern.len and std.mem.endsWith(u8, path, pattern) and path[path.len - pattern.len - 1] == '/';
    }
    if (glob(pattern, path)) return true;
    if (bare) for (path, 0..) |c, i| if (c == '/' and glob(pattern, path[i + 1 ..])) return true;
    return false;
}

fn glob(pattern: []const u8, path: []const u8) bool {
    if (pattern.len == 0) return path.len == 0;
    if (startsWith(u8, pattern, "**/")) {
        if (glob(pattern[3..], path)) return true;
        for (path, 0..) |c, i| if (c == '/' and glob(pattern[3..], path[i + 1 ..])) return true;
        return false;
    }
    if (pattern[0] == '*') {
        const crosses = startsWith(u8, pattern, "**");
        const rest = pattern[if (crosses) 2 else 1..];
        for (0..path.len + 1) |i| {
            if (glob(rest, path[i..])) return true;
            if (i < path.len and path[i] == '/' and !crosses) return false;
        }
        return false;
    }
    if (path.len == 0) return false;
    if (pattern[0] != path[0] and (pattern[0] != '?' or path[0] == '/')) return false;
    return glob(pattern[1..], path[1..]);
}

fn writeStat(ctx: *Ctx, files: []const File) !u8 {
    if (files.len == 0) return 0;
    var width: usize = 0;
    var most: usize = 1;
    var added: usize = 0;
    var removed: usize = 0;
    for (files) |f| {
        width = @max(width, term.displayWidth(try shown(ctx, f.path)));
        most = @max(most, f.added + f.removed);
        added += f.added;
        removed += f.removed;
    }
    const digits = std.fmt.count("{d}", .{most});
    const bar = 40;
    for (files) |f| {
        const path = try shown(ctx, f.path);
        var line: std.ArrayList(u8) = .empty;
        try line.print(ctx.alloc, " {s}", .{path});
        try line.appendNTimes(ctx.alloc, ' ', width - term.displayWidth(path));
        try line.appendSlice(ctx.alloc, " | ");
        if (f.binary) {
            try line.appendSlice(ctx.alloc, "Bin");
        } else {
            const total = try std.fmt.allocPrint(ctx.alloc, "{d}", .{f.added + f.removed});
            try line.appendNTimes(ctx.alloc, ' ', @intCast(digits - total.len));
            try line.print(ctx.alloc, "{s} ", .{total});
            for ([_]usize{ f.added, f.removed }, "+-") |n, sign| try line.appendNTimes(ctx.alloc, sign, if (most <= bar or n == 0) n else @max(1, n * bar / most));
        }
        try ctx.out.print("{s}\n", .{std.mem.trimEnd(u8, line.items, " ")});
    }
    try ctx.out.print(" {d} file{s} changed, {d} insertion{s}(+), {d} deletion{s}(-)\n", .{ files.len, plural(files.len), added, plural(added), removed, plural(removed) });
    return 0;
}

fn plural(n: usize) []const u8 {
    return if (n == 1) "" else "s";
}

test matches {
    const yes = [_][2][]const u8{ .{ "*.go", "a/b.go" }, .{ "src/", "src/a/b" }, .{ "src/**/*.zig", "src/a.zig" }, .{ "src/**/*.zig", "src/x/y/a.zig" }, .{ "b.go", "a/b.go" }, .{ "./a", "a/b.go" }, .{ "a/?.go", "a/b.go" }, .{ "a/**", "a/b/c" } };
    for (yes) |c| try std.testing.expect(matches(c[0], c[1]));
    const no = [_][2][]const u8{ .{ "src/*.zig", "src/a/b.zig" }, .{ "a/b", "x/a/b" }, .{ "a/?.go", "a//.go" }, .{ "*.go", "b.gox" } };
    for (no) |c| try std.testing.expect(!matches(c[0], c[1]));
}

test parse {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const files = try parse(arena.allocator(),
        \\diff --git a/x b/y b/x b/y
        \\--- a/x b/y
        \\+++ b/x b/y
        \\@@ -1 +1,2 @@
        \\--- not a header
        \\+one
        \\+two
        \\diff --git "a/\303\251" b/e
        \\similarity index 100%
        \\rename from "\303\251"
        \\rename to e
        \\diff --git a/gone b/gone
        \\deleted file mode 100644
        \\--- a/gone
        \\+++ /dev/null
        \\@@ -1 +0,0 @@
        \\-x
        \\
    );
    try std.testing.expectEqual(3, files.len);
    try std.testing.expectEqualStrings("x b/y", files[0].path);
    try std.testing.expectEqual(2, files[0].added);
    try std.testing.expectEqual(1, files[0].removed);
    try std.testing.expectEqualStrings("é", files[1].old);
    try std.testing.expectEqual('R', files[1].status);
    try std.testing.expectEqualStrings("gone", files[2].path);
    try std.testing.expectEqual('D', files[2].status);
}
