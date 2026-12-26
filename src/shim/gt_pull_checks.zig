//! `gt pr checks`: the statuses of a pull request's head commit, and waiting
//! for them.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const common = @import("gt_common.zig");
const pulls = @import("gt_pull_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const eql = std.mem.eql;

pub const flags = [_][]const u8{ "interval", "required", "timeout", "watch", "web" };

const fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "description" },
    .{ .name = "id", .as = .int },
    .{ .name = "name", .from = "context" },
    .{ .name = "sha", .from = "gt_sha" },
    .{ .name = "state", .from = "status" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "target_url" },
});

/// How long a watch goes on through a server that does not answer.
const patience = 5 * 60;

const Outcome = enum(u8) { passed = 0, failed = 1, pending = 8 };

const Tally = struct {
    failing: usize = 0,
    pending: usize = 0,
    passed: usize = 0,

    fn of(items: []const json.Value) Tally {
        var t: Tally = .{};
        for (items) |item| {
            const state = shape.text(item, "status");
            if (surface.contains(&.{ "error", "failure", "warning" }, state)) t.failing += 1 else if (surface.contains(&.{ "success", "skipped" }, state)) t.passed += 1 else t.pending += 1;
        }
        return t;
    }

    fn outcome(t: Tally) Outcome {
        return if (t.failing > 0) .failed else if (t.pending > 0) .pending else .passed;
    }
};

const Watch = struct { ctx: *Ctx, t: *target.Place, number: u64, required: ?[]const []const u8 = null };

pub fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const watch = inv.on("watch");
    const interval = try seconds(ctx, inv, "interval", 5);
    if (interval < 1) return common.usage(ctx, "--interval must be at least 1s", .{});
    const timeout = try seconds(ctx, inv, "timeout", 3600);
    if (timeout <= 0) return common.usage(ctx, "--timeout must be positive", .{});
    if (inv.on("web")) for ([_][]const u8{ "watch", "required" }) |name| if (inv.on(name)) return common.usage(ctx, "--{s} cannot be combined with --web", .{name});
    if (!watch) for ([_][]const u8{ "interval", "timeout" }) |name| if (inv.given(name)) return common.usage(ctx, "--{s} requires --watch", .{name});
    var chosen = try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &chosen.place;
    const pull: json.Value = if (watch) .null else try pulls.view(ctx, t, chosen.number);
    if (try common.web(ctx, inv, shape.text(pull, "html_url"))) return 0;
    var w: Watch = .{ .ctx = ctx, .t = t, .number = chosen.number };
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    if (!watch and inv.on("required")) w.required = try patterns(&w, shape.text(pull, "base.ref"));
    const items = if (watch) try wait(&w, &arena, inv.on("required"), interval, timeout) else try checks(&w, pulls.headSha(pull));
    const tally: Tally = .of(items);
    if (p.out != null) {
        _ = try p.list(items, fields, &.{});
        return @backingInt(tally.outcome());
    }
    if (items.len == 0) {
        if (ctx.stdout_tty) try ctx.err.print("no checks reported for pull request {s}/{s}#{d}\n", .{ t.repo.owner, t.repo.name, chosen.number });
        return 0;
    }
    if (ctx.stdout_tty) {
        const verdict: struct { []const u8, term.Color } = switch (tally.outcome()) {
            .passed => .{ "All checks were successful", .green },
            .failed => .{ "Some checks were not successful", .red },
            .pending => .{ "Some checks are still pending", .yellow },
        };
        try term.paint(ctx, ctx.out, verdict[1], verdict[0]);
        try ctx.out.writeByte('\n');
        try counts(ctx.out, tally);
        try ctx.out.writeAll("\n\n");
    }
    _ = try p.list(items, fields, &.{ "name", "state", "description", "url" });
    return @backingInt(tally.outcome());
}

fn counts(w: *std.Io.Writer, t: Tally) !void {
    try w.print("{d} failing, {d} successful, and {d} pending check{s}", .{ t.failing, t.passed, t.pending, if (t.failing + t.passed + t.pending == 1) "" else "s" });
}

fn seconds(ctx: *Ctx, inv: *const Invocation, comptime name: []const u8, default: i64) !i64 {
    const v = inv.get(name) orelse return default;
    if (std.mem.eql(u8, v, "0")) return 0;
    return common.duration(v) orelse common.usage(ctx, "--" ++ name ++ " takes a duration such as 30s or 5m, not \"{s}\"", .{v});
}

fn patterns(w: *Watch, base: []const u8) ![]const []const u8 {
    const ctx = w.ctx;
    const branch = try w.t.client.getValue(try w.t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, base)}));
    if (!shape.on(branch, "enable_status_check")) return ctx.fail("the protection of the base branch '{s}' requires no checks", .{base});
    var list: std.ArrayList([]const u8) = .empty;
    for (shape.elements(branch, "status_check_contexts")) |c| if (c == .string) try list.append(ctx.alloc, c.string);
    return list.items;
}

/// The last status of each check of a commit, by name.
fn checks(w: *Watch, sha: []const u8) ![]const json.Value {
    const ctx = w.ctx;
    if (sha.len == 0) return ctx.fail("the server did not say which commit is the head of the pull request", .{});
    var latest: std.ArrayList(json.Value) = .empty;
    statuses: for (try w.t.client.listValues(try w.t.repo.path(ctx.alloc, "/commits/{s}/statuses", .{sha}), pulls.everything, null)) |status| {
        for (latest.items) |*l| if (eql(u8, shape.text(l.*, "context"), shape.text(status, "context"))) {
            if (shape.int(status, "id") > shape.int(l.*, "id")) l.* = status;
            continue :statuses;
        };
        try latest.append(ctx.alloc, status);
    }
    const web = try w.t.client.host.webBase(ctx.alloc);
    for (latest.items) |*item| {
        const url = shape.text(item.*, "target_url");
        if (std.mem.startsWith(u8, url, "/")) try item.object.put(ctx.alloc, "target_url", shapes.string(try std.mem.concat(ctx.alloc, u8, &.{ web, url })));
    }
    var kept: std.ArrayList(json.Value) = .empty;
    const wanted = w.required orelse &.{};
    for (latest.items) |item| {
        const required = wanted.len == 0 or for (wanted) |p| {
            if (glob(p, shape.text(item, "context"))) break true;
        } else false;
        if (required) try kept.append(ctx.alloc, item);
    }
    for (wanted) |p| {
        for (latest.items) |item| {
            if (glob(p, shape.text(item, "context"))) break;
        } else {
            var missing: json.ObjectMap = .empty;
            try missing.put(ctx.alloc, "context", shapes.string(p));
            try missing.put(ctx.alloc, "status", shapes.string("pending"));
            try missing.put(ctx.alloc, "description", shapes.string("Waiting for status to be reported"));
            try kept.append(ctx.alloc, .{ .object = missing });
        }
    }
    for (kept.items) |*item| try item.object.put(ctx.alloc, "gt_sha", shapes.string(sha));
    std.mem.sort(json.Value, kept.items, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return std.mem.lessThan(u8, shape.text(a, "context"), shape.text(b, "context"));
        }
    }.before);
    return kept.items;
}

/// Asks again until every check finished or one failed, on a head that did
/// not move meanwhile.
fn wait(w: *Watch, arena: *std.heap.ArenaAllocator, required: bool, interval: i64, timeout: i64) ![]const json.Value {
    var ctx = w.ctx.*;
    ctx.alloc = arena.allocator();
    var place = w.t.*;
    place.client.ctx = &ctx;
    var poll: Watch = .{ .ctx = &ctx, .t = &place, .number = w.number };
    const start = std.Io.Clock.awake.now(ctx.io);
    const limit = std.Io.Duration.fromSeconds(timeout).toNanoseconds();
    const period = std.Io.Duration.fromSeconds(interval).toNanoseconds();
    var last: ?std.Io.Timestamp = null;
    var said: ?Tally = null;
    while (start.durationTo(std.Io.Clock.awake.now(ctx.io)).toNanoseconds() < limit) {
        _ = arena.reset(.free_all);
        const quiet = if (last) |success| success.durationTo(std.Io.Clock.awake.now(ctx.io)).toSeconds() < patience else false;
        const budget = limit - start.durationTo(std.Io.Clock.awake.now(ctx.io)).toNanoseconds();
        if (budget <= 0) break;
        const Result = union(enum) { reply: anyerror!?[]const json.Value, timeout: std.Io.Cancelable!void };
        var buffer: [2]Result = undefined;
        var select = std.Io.Select(Result).init(ctx.io, &buffer);
        defer select.cancelDiscard();
        try select.concurrent(.timeout, std.Io.sleep, .{ ctx.io, .fromNanoseconds(budget), .awake });
        try select.concurrent(.reply, once, .{ &poll, &said, quiet, required });
        const result = switch (try select.await()) {
            .timeout => break,
            .reply => |reply| reply,
        };
        if (result) |found| {
            if (found) |items| {
                if (start.durationTo(std.Io.Clock.awake.now(ctx.io)).toNanoseconds() >= limit) break;
                return items;
            }
            last = std.Io.Clock.awake.now(ctx.io);
        } else |e| {
            if (e != error.Reported or !quiet) return e;
        }
        try ctx.err.flush();
        const remaining = limit - start.durationTo(std.Io.Clock.awake.now(ctx.io)).toNanoseconds();
        if (remaining <= 0) break;
        ctx.io.sleep(.fromNanoseconds(@min(remaining, period)), .awake) catch return error.Canceled;
        if (remaining <= period) break;
    }
    const pending = if (said) |s| s.pending else 0;
    if (pending == 0) return ctx.fail("timed out after {d}s waiting for checks to be reported", .{timeout});
    return ctx.fail("timed out after {d}s waiting for {d} pending check{s}", .{ timeout, pending, if (pending == 1) "" else "s" });
}

fn once(w: *Watch, said: *?Tally, quiet: bool, required: bool) !?[]const json.Value {
    const ctx = w.ctx;
    const err = ctx.err;
    var discard: std.Io.Writer.Discarding = .init(&.{});
    if (quiet) ctx.err = &discard.writer;
    defer ctx.err = err;
    const pull = try pulls.view(ctx, w.t, w.number);
    const sha = pulls.headSha(pull);
    const base = shape.text(pull, "base.ref");
    if (required) w.required = try patterns(w, base);
    const items = try checks(w, sha);
    const tally: Tally = .of(items);
    if (said.* == null or !std.meta.eql(said.*.?, tally)) {
        try err.writeAll("checks: ");
        try counts(err, tally);
        try err.writeByte('\n');
        said.* = tally;
    }
    if (tally.failing == 0 and (tally.pending > 0 or items.len == 0)) return null;
    const current = try pulls.view(ctx, w.t, w.number);
    if (required and !eql(u8, shape.text(current, "base.ref"), base)) return null;
    return if (eql(u8, pulls.headSha(current), sha)) items else null;
}

/// The patterns of a branch protection: `*`, `?`, `[a-z]`, `[!x]` and `{a,b}`.
fn glob(pattern: []const u8, name: []const u8) bool {
    if (pattern.len == 0) return name.len == 0;
    switch (pattern[0]) {
        '*' => {
            for (0..name.len + 1) |i| if (glob(pattern[1..], name[i..])) return true;
            return false;
        },
        '?' => return name.len > 0 and glob(pattern[1..], name[1..]),
        '[' => {
            const end = std.mem.indexOfScalarPos(u8, pattern, 1, ']') orelse return false;
            if (name.len == 0) return false;
            var set = pattern[1..end];
            const not = set.len > 0 and set[0] == '!';
            if (not) set = set[1..];
            var found = false;
            var i: usize = 0;
            while (i < set.len) : (i += 1) {
                if (i + 2 < set.len and set[i + 1] == '-') {
                    if (name[0] >= set[i] and name[0] <= set[i + 2]) found = true;
                    i += 2;
                } else if (name[0] == set[i]) found = true;
            }
            return found != not and glob(pattern[end + 1 ..], name[1..]);
        },
        '{' => {
            const end = std.mem.indexOfScalar(u8, pattern, '}') orelse return false;
            var choices = std.mem.splitScalar(u8, pattern[1..end], ',');
            while (choices.next()) |c| for (0..name.len + 1) |i| {
                if (glob(c, name[0..i]) and glob(pattern[end + 1 ..], name[i..])) return true;
            };
            return false;
        },
        '\\' => return pattern.len > 1 and name.len > 0 and pattern[1] == name[0] and glob(pattern[2..], name[1..]),
        else => return name.len > 0 and name[0] == pattern[0] and glob(pattern[1..], name[1..]),
    }
}

test glob {
    const yes = [_][2][]const u8{ .{ "ci / *", "ci / build (push)" }, .{ "{lint,test*}", "tests" }, .{ "v[0-9]", "v3" }, .{ "a?c", "abc" }, .{ "*", "x/y" } };
    for (yes) |c| try std.testing.expect(glob(c[0], c[1]));
    for ([_][2][]const u8{ .{ "ci", "ci / x" }, .{ "v[!0-9]", "v3" }, .{ "{a,b}", "c" } }) |c| try std.testing.expect(!glob(c[0], c[1]));
}
