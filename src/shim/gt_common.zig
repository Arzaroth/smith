//! What gt's commands share: flags, output, references to issues.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const output = @import("output.zig");
const repo = @import("../repo.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

pub const page_flags = output.flags ++ [_][]const u8{ "limit", "page", "host", "user" };
pub const repo_flags = [_][]const u8{ "repo", "remote" };
pub const in_repo = page_flags ++ repo_flags;
pub const write_flags = output.flags ++ repo_flags ++ [_][]const u8{ "host", "user" };
pub const view_flags = output.flags ++ repo_flags ++ [_][]const u8{ "host", "user", "web" };

pub fn waitForPoll(io: std.Io, start: std.Io.Timestamp, interval_ns: i96, timeout_ns: i96) std.Io.Cancelable!bool {
    if (timeout_ns == 0) {
        try io.sleep(.fromNanoseconds(interval_ns), .awake);
        return true;
    }
    const remaining = timeout_ns - start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds;
    if (remaining <= 0) return false;
    try io.sleep(.fromNanoseconds(@min(remaining, interval_ns)), .awake);
    return remaining > interval_ns and start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds < timeout_ns;
}

pub fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

/// The flag's value when it is one of `allowed`; the first of them when absent.
pub fn choice(ctx: *Ctx, inv: *const Invocation, name: []const u8, allowed: []const []const u8) ![]const u8 {
    const v = inv.get(name) orelse return allowed[0];
    if (surface.contains(allowed, v)) return v;
    return usage(ctx, "--{s} takes {s}, not \"{s}\"", .{ name, try std.mem.join(ctx.alloc, ", ", allowed), v });
}

/// Every value of a flag that repeats or lists with commas.
pub fn listed(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, name)) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const one = std.mem.trim(u8, part, " ");
            if (one.len > 0) try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

pub const Query = struct {
    ctx: *Ctx,
    path: std.ArrayList(u8) = .empty,

    pub fn init(ctx: *Ctx, comptime fmt: []const u8, args: anytype) !Query {
        var q: Query = .{ .ctx = ctx };
        try q.path.print(ctx.alloc, fmt, args);
        return q;
    }

    pub fn add(q: *Query, name: []const u8, value: ?[]const u8) !void {
        const v = value orelse return;
        const sep: u8 = if (std.mem.indexOfScalar(u8, q.path.items, '?') == null) '?' else '&';
        try q.path.print(q.ctx.alloc, "{c}{s}={s}", .{ sep, name, try api.escape(q.ctx.alloc, v) });
    }
};

/// What a command prints; made before any request, so a bad field or page
/// number costs none.
pub const Printer = struct {
    ctx: *Ctx,
    out: ?output.Output,
    limit: u32,
    page: u32,

    pub fn init(ctx: *Ctx, inv: *const Invocation) !Printer {
        return .{
            .ctx = ctx,
            .out = try output.wanted(ctx, inv),
            .limit = try number(ctx, inv, "limit", 30, 1000),
            .page = try number(ctx, inv, "page", 1, 1_000_000),
        };
    }

    fn number(ctx: *Ctx, inv: *const Invocation, name: []const u8, default: u32, max: u32) !u32 {
        const text = inv.get(name) orelse return default;
        const n = std.fmt.parseInt(u32, text, 10) catch 0;
        if (n < 1 or n > max) return usage(ctx, "--{s} takes a number from 1 to {d}, not \"{s}\"", .{ name, max, text });
        return n;
    }

    pub fn wants(p: *const Printer, field: []const u8) bool {
        return if (p.out) |*o| o.wants(field) else false;
    }

    pub fn wantsReviews(p: *const Printer) bool {
        return p.wants("reviews") or p.wants("reviewers") or p.wants("reviewer_teams") or p.wants("review_decision");
    }

    /// The page asked for of the items `keep` accepts, or of all without it.
    pub fn fetch(p: *const Printer, client: *api.Client, path: []const u8, keep: anytype) ![]const json.Value {
        const upto = (std.math.mul(u32, p.limit, p.page) catch return &.{}) + 1;
        const found = if (@TypeOf(keep) == @TypeOf(null)) try client.listValues(path, upto, null) else try client.listMatching(path, upto, null, keep);
        try p.hint(found.len);
        return p.window(found);
    }

    /// Says that more than this page was found, so that a script can tell.
    pub fn hint(p: *const Printer, found: usize) !void {
        if (found > @as(usize, p.limit) * p.page) try p.ctx.err.print("more results available; use --page {d}\n", .{p.page + 1});
    }

    pub fn window(p: *const Printer, all: []const json.Value) []const json.Value {
        const start = @min(all.len, @as(usize, p.limit) * (p.page - 1));
        return all[start..@min(all.len, start + p.limit)];
    }

    pub fn list(p: *const Printer, items: []const json.Value, fields: []const Field, columns: []const []const u8) !u8 {
        const alloc = p.ctx.alloc;
        if (p.out) |*o| {
            var built: std.ArrayList(json.ObjectMap) = .empty;
            for (items) |item| try built.append(alloc, try shape.build(alloc, fields, item, o.fields));
            try o.write(p.ctx, built.items, false);
            return 0;
        }
        var table: term.Table = .{};
        for (items) |item| {
            const built = try shape.build(alloc, fields, item, columns);
            var cells: std.ArrayList(term.Cell) = .empty;
            for (columns) |c| try cells.append(alloc, .{ .text = try plain(alloc, built.get(c).?) });
            try table.add(alloc, cells.items);
        }
        try table.write(p.ctx);
        return 0;
    }

    pub fn one(p: *const Printer, item: json.Value, fields: []const Field) !u8 {
        const ctx = p.ctx;
        if (p.out) |*o| {
            try o.write(ctx, &.{try shape.build(ctx.alloc, fields, item, o.fields)}, true);
            return 0;
        }
        const built = try shape.build(ctx.alloc, fields, item, null);
        for (built.keys(), built.values()) |name, v| {
            if (std.mem.eql(u8, name, "body")) continue;
            const text = try plain(ctx.alloc, v);
            if (text.len > 0) try ctx.out.print("{s}:\t{s}\n", .{ name, try term.clean(ctx.alloc, text, false) });
        }
        if (built.get("body")) |body| if (body.string.len > 0) try ctx.out.print("\n{s}\n", .{try term.clean(ctx.alloc, body.string, true)});
        return 0;
    }
};

pub fn plain(alloc: Allocator, v: json.Value) Allocator.Error![]const u8 {
    return switch (v) {
        .null => "",
        .string => |s| s,
        .bool => |b| if (b) "true" else "false",
        .integer => |n| std.fmt.allocPrint(alloc, "{d}", .{n}),
        .array => |list| {
            var parts: std.ArrayList([]const u8) = .empty;
            for (list.items) |item| try parts.append(alloc, try plain(alloc, item));
            return std.mem.join(alloc, ", ", parts.items);
        },
        .object => |o| for ([_][]const u8{ "title", "name", "full_name", "number" }) |key| {
            if (o.get(key)) |named| break plain(alloc, named);
        } else "",
        else => "",
    };
}

/// Prints the page's URL in the browser instead of the answer, for `--web`.
pub fn web(ctx: *Ctx, inv: *const Invocation, url: []const u8) !bool {
    if (!inv.on("web")) return false;
    try ctx.openBrowser(url);
    return true;
}

pub fn person(ctx: *Ctx, client: *api.Client, name: ?[]const u8) !?[]const u8 {
    const n = name orelse return null;
    return if (std.mem.eql(u8, n, "@me")) try target.me(ctx, client) else n;
}

pub const Reference = struct { repo: ?[]const u8 = null, number: u64 };

/// `<number>`, `#<number>`, `OWNER/REPO#<number>` or the URL of an issue or
/// pull request.
pub fn reference(arg: []const u8) ?Reference {
    const bare = if (std.mem.startsWith(u8, arg, "#")) arg[1..] else arg;
    if (std.mem.indexOfScalar(u8, bare, '_') == null) if (std.fmt.parseInt(u64, bare, 10)) |n| return if (n > 0) .{ .number = n } else null else |_| {};
    if (std.mem.indexOf(u8, arg, "://") == null) {
        const hash = std.mem.indexOfScalar(u8, arg, '#') orelse return null;
        if (std.mem.indexOfScalar(u8, arg[0..hash], '/') == null) return null;
        if (std.mem.indexOfScalar(u8, arg[hash + 1 ..], '_') != null) return null;
        const n = std.fmt.parseInt(u64, arg[hash + 1 ..], 10) catch return null;
        return if (n > 0) .{ .repo = arg[0..hash], .number = n } else null;
    }
    const url = arg[0 .. std.mem.indexOfAny(u8, arg, "?#") orelse arg.len];
    for ([_][]const u8{ "/issues/", "/pulls/" }) |kind| {
        const i = std.mem.lastIndexOf(u8, url, kind) orelse continue;
        const rest = url[i + kind.len ..];
        const digits = std.mem.sliceTo(rest, '/');
        if (std.mem.indexOfScalar(u8, digits, '_') != null) return null;
        const n = std.fmt.parseInt(u64, digits, 10) catch return null;
        if (n == 0) return null;
        return .{ .repo = url[0..i], .number = n };
    }
    return null;
}

/// Feedback on a terminal; a pipe gets none, as with gt.
pub fn done(ctx: *Ctx, inv: *const Invocation, comptime fmt: []const u8, args: anytype) !void {
    if (!ctx.stdout_tty or inv.given("json") or ctx.dry_run != null) return;
    try ctx.err.print("✓ " ++ fmt ++ "\n", args);
}

pub fn warn(ctx: *Ctx, comptime fmt: []const u8, args: anytype) !void {
    try ctx.err.print("! " ++ fmt ++ "\n", args);
}

/// Asks before something is lost. `question` ends in a question mark. A no
/// is exit code 3, and no terminal to ask on is a usage error. A rehearsal
/// loses nothing.
pub fn confirm(ctx: *Ctx, inv: *const Invocation, comptime fmt: []const u8, args: anytype) !void {
    if (inv.on("yes") or ctx.dry_run != null) return;
    const question = try std.fmt.allocPrint(ctx.alloc, fmt, args);
    if (!ctx.interactive()) return usage(ctx, "confirmation required to {c}{s}; rerun with --yes", .{ std.ascii.toLower(question[0]), std.mem.trimEnd(u8, question[1..], "?") });
    if (!try ctx.confirm(question, false)) return error.Canceled;
}

/// `--body` or `--body-file` and flags like them; null when neither is given.
pub fn written(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8, comptime file_flag: []const u8) !?[]const u8 {
    if (inv.given(flag) and inv.given(file_flag)) return usage(ctx, "--" ++ flag ++ " cannot be combined with --" ++ file_flag, .{});
    if (inv.get(flag)) |s| return s;
    const path = inv.get(file_flag) orelse return null;
    if (path.len == 0) return usage(ctx, "--" ++ file_flag ++ " must name a file or -", .{});
    return try readInput(ctx, path);
}

/// A file's contents, or standard input for `-`.
pub fn readInput(ctx: *Ctx, path: []const u8) ![]const u8 {
    if (std.mem.eql(u8, path, "-")) return ctx.readStdin();
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, try inCwd(ctx, path), ctx.alloc, .limited(64 << 20)) catch |e| ctx.fail("cannot read {s}: {t}", .{ path, e });
}

/// A path in an argument; `--cwd` picks the clone, not where paths start.
pub fn inCwd(ctx: *Ctx, path: []const u8) ![]const u8 {
    const dir = ctx.started_in orelse ctx.cwd orelse return path;
    return if (std.fs.path.isAbsolute(path)) path else std.fs.path.join(ctx.alloc, &.{ dir, path });
}

/// Credentials from a file lose one trailing line ending.
pub fn secret(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8, comptime file_flag: []const u8) !?[]const u8 {
    const value = try written(ctx, inv, flag, file_flag) orelse return null;
    if (!inv.given(file_flag)) return value;
    const line = if (std.mem.endsWith(u8, value, "\n")) value[0 .. value.len - 1] else value;
    return if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
}

/// Seconds of `90s`, `15m`, `24h`, `1h30m`, `7d` or `2w`; null otherwise.
pub fn duration(value: []const u8) ?i64 {
    if (value.len < 2) return null;
    var total: i64 = 0;
    var i: usize = 0;
    while (i < value.len) {
        const start = i;
        while (i < value.len and std.ascii.isDigit(value[i])) i += 1;
        if (i == start or i == value.len) return null;
        const n = std.fmt.parseInt(i64, value[start..i], 10) catch return null;
        const unit: i64 = switch (value[i]) {
            's' => 1,
            'm' => 60,
            'h' => 3600,
            'd' => 86400,
            'w' => 604800,
            else => return null,
        };
        if (unit > 3600 and i + 1 < value.len) return null;
        total = std.math.add(i64, total, std.math.mul(i64, n, unit) catch return null) catch return null;
        i += 1;
    }
    return total;
}

/// When a `--since` or `--until` is: a date, a timestamp or a duration ago.
pub fn moment(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8) !?i64 {
    const value = inv.get(flag) orelse return null;
    if (duration(value)) |ago| return ctx.now - ago;
    if (value.len == 10) if (term.parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{value}))) |t| return t;
    if (term.parseTime(value)) |t| return t;
    return usage(ctx, "invalid --" ++ flag ++ " \"{s}\": use a date, RFC3339 timestamp, or duration such as 24h", .{value});
}

pub const Range = struct { since: ?[]const u8, until: ?[]const u8 };

/// `--since` and `--until` as the API takes them.
pub fn range(ctx: *Ctx, inv: *const Invocation) !Range {
    const since = try moment(ctx, inv, "since");
    const until = try moment(ctx, inv, "until");
    if (since != null and until != null and since.? > until.?) return usage(ctx, "--since must not be later than --until", .{});
    return .{
        .since = if (since) |t| try shape.timestamp(ctx.alloc, t) else null,
        .until = if (until) |t| try shape.timestamp(ctx.alloc, t) else null,
    };
}

/// `--deadline`: the last second of the day it falls on. `""` when cleared.
pub fn deadline(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    const value = inv.get("deadline") orelse return null;
    if (value.len == 0) return "";
    const seconds = when: {
        if (std.fmt.parseInt(i64, value, 10)) |n| {
            if (n < 100_000_000) break :when null;
            const scale: i64 = if (n < 1_000_000_000_000) 1 else if (n < 1_000_000_000_000_000) 1_000 else if (n < 1_000_000_000_000_000_000) 1_000_000 else 1_000_000_000;
            const seconds = @divFloor(n, scale);
            break :when if (seconds <= 253402300799) seconds else null;
        } else |_| {}
        if (value.len == 10) break :when term.parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{value}));
        // The day is the one written, whatever its offset.
        break :when if (term.parseTime(value) != null) term.parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{value[0..10]})) else null;
    } orelse return usage(ctx, "invalid --deadline; use YYYY-MM-DD, RFC3339 or a Unix timestamp", .{});
    return try std.fmt.allocPrint(ctx.alloc, "{s}T23:59:59Z", .{(try shape.timestamp(ctx.alloc, seconds))[0..10]});
}

pub fn noun(item: json.Value) []const u8 {
    return if (shape.at(item, "pull_request") == .object) "pull request" else "issue";
}

/// `owner/name#12 (Title)`, how messages name an issue or pull request.
pub fn titled(ctx: *Ctx, r: repo.Repo, n: u64, item: json.Value) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{s}/{s}#{d} ({s})", .{ r.owner, r.name, n, try term.clean(ctx.alloc, shape.text(item, "title"), false) });
}

/// A comment posted ahead of a change, taken back when the change fails.
pub const Posted = struct {
    id: ?i64 = null,
    url: []const u8 = "",

    pub fn withdraw(p: Posted, ctx: *Ctx, t: *target.Place) !void {
        const id = p.id orelse return;
        const r = try t.client.raw(.DELETE, try t.repo.path(ctx.alloc, "/issues/comments/{d}", .{id}), .{});
        if (!r.ok()) try ctx.err.print("the comment was posted anyway: {s}\n", .{p.url});
    }
};

/// Posts `--comment`, if it is given.
pub fn leaveComment(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64) !Posted {
    const body = inv.get("comment") orelse return .{};
    if (body.len == 0) return .{};
    const c = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/issues/{d}/comments", .{n}), .{ .body = body });
    return .{ .id = shape.int(c, "id"), .url = shape.text(c, "html_url") };
}

pub const Selection = struct { place: target.Place, numbers: []const u64 };

/// The issues or pull requests the arguments name, all of one repository.
pub fn references(ctx: *Ctx, inv: *const Invocation, args: []const []const u8) !Selection {
    var numbers: std.ArrayList(u64) = .empty;
    var selected: ?[]const u8 = null;
    var bare: ?[]const u8 = null;
    for (args) |arg| {
        const ref = reference(arg) orelse return usage(ctx, "invalid number \"{s}\": use N, #N, OWNER/REPO#N or a URL", .{arg});
        if (std.mem.indexOfScalar(u64, numbers.items, ref.number) != null) return usage(ctx, "#{d} is selected more than once; supply unique numbers", .{ref.number});
        try numbers.append(ctx.alloc, ref.number);
        const r = ref.repo orelse {
            bare = bare orelse arg;
            continue;
        };
        if (selected) |s| if (!try sameRepository(s, r)) return usage(ctx, "{s} and {s} are in different repositories; run one command per repository", .{ s, r });
        if (selected == null or r.len > selected.?.len) selected = r;
    }
    if (bare != null and selected != null and !inv.given("repo")) if (try target.current(ctx, inv)) |here| {
        if (!try sameRepository(here, selected.?)) return usage(ctx, "{s} means {s} here, which cannot be combined with {s}; run one command per repository", .{ bare.?, here, selected.? });
        if (repo.parseSpec(selected.?).?.host == null) selected = here;
    };
    return .{ .place = try target.repository(ctx, inv, selected), .numbers = numbers.items };
}

fn sameRepository(a: []const u8, b: []const u8) !bool {
    const x = repo.parseSpec(a) orelse return false;
    const y = repo.parseSpec(b) orelse return false;
    return std.ascii.eqlIgnoreCase(x.owner, y.owner) and std.ascii.eqlIgnoreCase(x.name, y.name) and
        (x.host == null or y.host == null or std.ascii.eqlIgnoreCase(x.host.?, y.host.?));
}

/// One change applied to each selection, going on past the ones that fail:
/// with `--json`, one selection prints an object and several an array.
pub const Batch = struct {
    printer: Printer,
    selected: usize,
    failed: ?u8 = null,
    results: std.ArrayList(json.Value) = .empty,

    pub fn init(ctx: *Ctx, inv: *const Invocation, selected: usize) !Batch {
        return .{ .printer = try .init(ctx, inv), .selected = selected };
    }

    /// Records what `result` came to; call it once for each selection.
    pub fn add(b: *Batch, label: []const u8, result: anyerror!json.Value) !void {
        const ctx = b.printer.ctx;
        const item = result catch |e| {
            const code: u8 = switch (e) {
                error.Reported => 1,
                error.AuthRequired => 4,
                error.Usage => 2,
                else => return e,
            };
            if (b.selected > 1) try ctx.err.print("{s}: failed\n", .{label});
            b.failed = b.failed orelse code;
            return;
        };
        try b.results.append(ctx.alloc, item);
    }

    pub fn finish(b: *Batch, fields: []const Field) !u8 {
        const p = &b.printer;
        if (p.out != null) {
            if (b.selected != 1) {
                _ = try p.list(b.results.items, fields, &.{});
            } else if (b.results.items.len == 1) _ = try p.one(b.results.items[0], fields);
        }
        return b.failed orelse 0;
    }
};

test duration {
    try std.testing.expectEqual(5400, duration("1h30m").?);
    try std.testing.expectEqual(7 * 86400, duration("7d").?);
    for ([_][]const u8{ "", "7", "h", "2026-01-01", "1d2h", "5y" }) |s| try std.testing.expectEqual(null, duration(s));
}
