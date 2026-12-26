//! gt's notifications: listing them, for every account too, marking them and
//! watching for new ones.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const accounts = @import("gt_accounts.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const config = @import("../config.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const term = @import("../term.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const scope_flags = accounts.item_flags ++ common.repo_flags ++ [_][]const u8{"this-repo"};
const mark_flags = scope_flags ++ [_][]const u8{ "all", "status", "until", "yes" };
const list_flags = scope_flags ++ [_][]const u8{ "limit", "page", "since", "status", "type", "until" };

pub const answers = [_]Tool.Answer{
    .{ .path = "notification list", .takes = &(list_flags ++ [_][]const u8{"all-accounts"}), .run = list },
    .{ .path = "notification watch", .takes = &(list_flags ++ [_][]const u8{ "interval", "timeout" }), .run = watch },
    .{ .path = "notification view", .takes = &scope_flags, .run = view },
    .{ .path = "notification mark-read", .takes = &mark_flags, .run = Mark.read.run },
    .{ .path = "notification mark-unread", .takes = &mark_flags, .run = Mark.unread.run },
    .{ .path = "notification pin", .takes = &mark_flags, .run = Mark.pin.run },
    .{ .path = "notification unpin", .takes = &mark_flags, .run = Mark.unpin.run },
};

const states = [_][]const u8{ "unread", "read", "pinned" };
const columns = [_][]const u8{ "id", "repository", "type", "state", "title" };

fn everyOne(ctx: *Ctx, given: []const []const u8, comptime flag: []const u8, allowed: []const []const u8) ![]const []const u8 {
    for (given) |v| if (!surface.contains(allowed, v)) return common.usage(ctx, "--" ++ flag ++ " takes {s}, not \"{s}\"", .{ try std.mem.join(ctx.alloc, ", ", allowed), v });
    return given;
}

const Filter = struct {
    statuses: []const []const u8,
    types: []const []const u8,
    range: common.Range,

    fn init(ctx: *Ctx, inv: *const Invocation) !Filter {
        const statuses = try everyOne(ctx, try common.listed(ctx, inv, "status"), "status", &states);
        return .{
            .statuses = if (statuses.len > 0) statuses else &.{ "unread", "pinned" },
            .types = try everyOne(ctx, try common.listed(ctx, inv, "type"), "type", &.{ "issue", "pull", "commit", "repository" }),
            .range = try common.range(ctx, inv),
        };
    }

    fn path(f: Filter, ctx: *Ctx, s: *const accounts.Scope) ![]const u8 {
        var q = try inbox(ctx, s);
        try q.add("since", f.range.since);
        try q.add("before", f.range.until);
        for (f.statuses) |v| try q.add("status-types", v);
        for (f.types) |v| try q.add("subject-type", v);
        return q.path.items;
    }
};

fn inbox(ctx: *Ctx, s: *const accounts.Scope) !common.Query {
    return if (s.repo) |r| .init(ctx, "{s}", .{try r.path(ctx.alloc, "/notifications", .{})}) else .init(ctx, "/notifications", .{});
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("all-accounts")) {
        for ([_][]const u8{ "repo", "remote", "this-repo", "page" }) |f| if (inv.given(f)) return common.usage(ctx, "--all-accounts cannot be combined with --{s}", .{f});
        if (ctx.getenv("GITEA_TOKEN") != null) return common.usage(ctx, "--all-accounts cannot be combined with GITEA_TOKEN", .{});
    }
    const filter: Filter = try .init(ctx, inv);
    if (inv.on("all-accounts")) return listAccounts(ctx, inv, &p, filter);
    var s = try accounts.scope(ctx, inv, inv.on("this-repo"));
    const items = try p.fetch(&s.client, try filter.path(ctx, &s), null);
    return p.list(try signed(ctx, items, try s.client.host.webBase(ctx.alloc), try target.me(ctx, &s.client)), shapes.notification_fields, &columns);
}

/// Whose notifications these are, for the fields `host` and `user`.
fn signed(ctx: *Ctx, items: []const json.Value, host: []const u8, user: []const u8) ![]json.Value {
    const all = try ctx.alloc.dupe(json.Value, items);
    for (all) |*item| if (item.* == .object) {
        try item.object.put(ctx.alloc, "gt_host", shapes.string(host));
        try item.object.put(ctx.alloc, "gt_user", shapes.string(user));
    };
    return all;
}

fn listAccounts(ctx: *Ctx, inv: *const Invocation, p: *const common.Printer, filter: Filter) !u8 {
    const cfg = try config.load(ctx);
    const host = target.instance(ctx, inv);
    const user = inv.get("user") orelse ctx.getenv("GITEA_CLI_USER");
    var chosen: std.ArrayList(config.Host) = .empty;
    for (cfg.hosts) |h| {
        if (host) |wanted| if (!try target.names(ctx, h, wanted)) continue;
        if (user) |wanted| if (!std.ascii.eqlIgnoreCase(h.user orelse "", wanted)) continue;
        try chosen.append(ctx.alloc, h);
    }
    if (chosen.items.len == 0) {
        try ctx.err.print("not logged in{s}{s}{s}{s}; run `smith auth login`\n", .{ if (host != null) " to " else "", host orelse "", if (user != null) " as " else "", user orelse "" });
        return error.AuthRequired;
    }
    std.mem.sort(config.Host, chosen.items, {}, byName);

    var items: std.ArrayList(json.Value) = .empty;
    var failed: ?anyerror = null;
    var answered = false;
    var more = false;
    for (chosen.items) |h| {
        const name = h.user orelse "";
        const found = inboxOf(ctx, cfg, h, p.limit + 1, filter) catch |e| switch (e) {
            error.Reported, error.AuthRequired => {
                try ctx.err.print("{s} on {s}: failed\n", .{ name, try h.webBase(ctx.alloc) });
                failed = failed orelse e;
                continue;
            },
            else => return e,
        };
        answered = true;
        more = more or found.len > p.limit;
        try items.appendSlice(ctx.alloc, try signed(ctx, found[0..@min(found.len, p.limit)], try h.webBase(ctx.alloc), name));
    }
    if (!answered) return failed.?;
    std.mem.sort(json.Value, items.items, {}, newer);
    if (more or items.items.len > p.limit) try ctx.err.writeAll("more notifications exist; raise --limit to list them\n");
    _ = try p.list(items.items[0..@min(items.items.len, p.limit)], shapes.notification_fields, &([_][]const u8{ "host", "user" } ++ columns));
    return if (failed != null) 1 else 0;
}

fn inboxOf(ctx: *Ctx, cfg: config.Config, h: config.Host, limit: u32, filter: Filter) ![]json.Value {
    const ready = try target.withToken(ctx, cfg, h);
    if (ready.token == null) {
        try ctx.err.writeAll("there is no token for this account; run `smith auth login`\n");
        return error.AuthRequired;
    }
    var s: accounts.Scope = .{ .client = try .init(ctx, ready), .repo = null };
    return s.client.listValues(try filter.path(ctx, &s), limit, null);
}

fn byName(_: void, a: config.Host, b: config.Host) bool {
    return switch (std.mem.order(u8, a.name, b.name)) {
        .eq => std.mem.lessThan(u8, a.user orelse "", b.user orelse ""),
        else => |o| o == .lt,
    };
}

fn updated(item: json.Value) i64 {
    return term.parseTime(shape.text(item, "updated_at")) orelse 0;
}

fn newer(_: void, a: json.Value, b: json.Value) bool {
    return updated(a) > updated(b);
}

fn thread(ctx: *Ctx, s: *accounts.Scope, id: u64) !json.Value {
    const item = try s.client.getValue(try std.fmt.allocPrint(ctx.alloc, "/notifications/threads/{d}", .{id}));
    if (s.repo) |r| {
        const theirs = shape.text(item, "repository.full_name");
        const ours = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ r.owner, r.name });
        if (!std.ascii.eqlIgnoreCase(theirs, ours)) return ctx.fail("notification {d} belongs to {s}, not to {s}", .{ id, theirs, ours });
    }
    return item;
}

fn setStatus(ctx: *Ctx, s: *accounts.Scope, id: u64, status: []const u8) !json.Value {
    const r = try s.client.call(.PATCH, try std.fmt.allocPrint(ctx.alloc, "/notifications/threads/{d}?to-status={s}", .{ id, status }), .{});
    return if (r.body.len > 0) s.client.parseValue(r.body) else .null;
}

/// Reading a notification marks it as read; a pinned one stays pinned.
fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try accounts.number(ctx, inv.arg(0).?);
    var s = try accounts.scope(ctx, inv, inv.on("this-repo"));
    var item = try thread(ctx, &s, id);
    const comment = if (p.out == null) try latestComment(ctx, &s, item) else .null;
    if (shape.on(item, "unread") and !shape.on(item, "pinned")) {
        if (setStatus(ctx, &s, id, "read")) |_| {
            try item.object.put(ctx.alloc, "unread", .{ .bool = false });
        } else |e| switch (e) {
            error.Reported, error.AuthRequired => try common.warn(ctx, "notification {d} could not be marked as read", .{id}),
            else => return e,
        }
    }
    if (p.out != null) return p.one(item, shapes.notification_fields);
    const built = try shape.build(ctx.alloc, shapes.notification_fields, item, &.{ "id", "number", "pinned", "repository", "state", "title", "type", "unread", "updated_at", "url" });
    for (built.keys(), built.values()) |name, v| {
        const text = try common.plain(ctx.alloc, v);
        if (text.len > 0) try ctx.out.print("{s}:\t{s}\n", .{ name, try term.clean(ctx.alloc, text, false) });
    }
    if (comment != .null) {
        try ctx.out.print("latest_comment:\t{s}\n", .{try term.clean(ctx.alloc, shape.text(comment, "user.login"), false)});
        const body = shape.text(comment, "body");
        if (body.len > 0) try ctx.out.print("\n{s}\n", .{try term.clean(ctx.alloc, body, true)});
    }
    return 0;
}

fn latestComment(ctx: *Ctx, s: *accounts.Scope, item: json.Value) !json.Value {
    const repository = shape.text(item, "repository.full_name");
    const id = std.fmt.parseInt(u64, std.fs.path.basenamePosix(shape.text(item, "subject.latest_comment_url")), 10) catch return .null;
    // Without a comment the server repeats the issue's own address.
    if (repository.len == 0 or std.mem.indexOf(u8, shape.text(item, "subject.latest_comment_url"), "/comments/") == null) return .null;
    return s.client.getValue(try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/issues/comments/{d}", .{ repository, id }));
}

const Mark = struct {
    status: []const u8,
    /// The status `--all` starts from.
    from: []const u8,
    ask: []const u8,
    done: []const u8,

    const read = Command(.{ .status = "read", .from = "unread", .ask = "Mark all {s} as read?", .done = "Marked {s} as read" });
    const unread = Command(.{ .status = "unread", .from = "read", .ask = "Mark all {s} as unread?", .done = "Marked {s} as unread" });
    const pin = Command(.{ .status = "pinned", .from = "unread", .ask = "Pin all {s}?", .done = "Pinned {s}" });
    const unpin = Command(.{ .status = "read", .from = "pinned", .ask = "Unpin all {s}?", .done = "Unpinned {s}" });
};

fn Command(comptime mark: Mark) type {
    return struct {
        const only_pinned = std.mem.eql(u8, mark.from, "pinned");

        fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
            const all = inv.on("all");
            if (all == (inv.positionals.len > 0)) return common.usage(ctx, "name notifications by ID, or pass --all", .{});
            if (!all and (inv.given("status") or inv.given("until"))) return common.usage(ctx, "--status and --until require --all", .{});
            var ids: std.ArrayList(u64) = .empty;
            for (inv.positionals) |arg| {
                const id = try accounts.number(ctx, arg);
                if (std.mem.indexOfScalar(u64, ids.items, id) != null) return common.usage(ctx, "notification {d} is named more than once", .{id});
                try ids.append(ctx.alloc, id);
            }
            if (all) return everything(ctx, inv);

            var b: common.Batch = try .init(ctx, inv, ids.items.len);
            var s = try accounts.scope(ctx, inv, inv.on("this-repo"));
            for (ids.items) |id| {
                const label = try std.fmt.allocPrint(ctx.alloc, "notification {d}", .{id});
                const result = one(ctx, &s, id);
                try b.add(label, result);
                if (result) |_| try common.done(ctx, inv, mark.done, .{label}) else |_| {}
            }
            return b.finish(shapes.notification_fields);
        }

        fn one(ctx: *Ctx, s: *accounts.Scope, id: u64) !json.Value {
            if (s.repo != null or only_pinned) {
                const item = try thread(ctx, s, id);
                if (only_pinned and !shape.on(item, "pinned")) return ctx.fail("notification {d} is not pinned", .{id});
            }
            return setStatus(ctx, s, id, mark.status);
        }

        fn everything(ctx: *Ctx, inv: *const Invocation) !u8 {
            const p = try common.Printer.init(ctx, inv);
            const given = try everyOne(ctx, try common.listed(ctx, inv, "status"), "status", if (only_pinned) &.{"pinned"} else &states);
            if (given.len == 0 and inv.given("status")) return common.usage(ctx, "--status cannot be empty", .{});
            const statuses: []const []const u8 = if (given.len > 0) given else &.{mark.from};
            const until = try common.moment(ctx, inv, "until");
            var s = try accounts.scope(ctx, inv, inv.on("this-repo"));
            const what = try std.fmt.allocPrint(ctx.alloc, "{s} notifications", .{try std.mem.join(ctx.alloc, " or ", statuses)});
            if (!inv.on("yes") and ctx.dry_run == null and ctx.interactive()) {
                const answer = try ctx.prompt(try std.fmt.allocPrint(ctx.alloc, mark.ask ++ " [Y/n]", .{what}));
                if (answer.len > 0 and std.ascii.toLower(answer[0]) != 'y') return error.Canceled;
            }
            var q = try inbox(ctx, &s);
            try q.add("last_read_at", if (until) |t| try shape.timestamp(ctx.alloc, t) else null);
            for (statuses) |v| try q.add("status-types", v);
            try q.add("to-status", mark.status);
            const r = try s.client.call(.PUT, q.path.items, .{});
            const marked = if (r.body.len > 0) try s.client.parseValue(r.body) else .null;
            const items: []const json.Value = if (marked == .array) marked.array.items else &.{};
            if (p.out != null) return p.list(items, shapes.notification_fields, &.{});
            if (ctx.dry_run != null) return 0;
            if (items.len == 0) {
                try common.warn(ctx, "there are no {s}", .{what});
            } else try common.done(ctx, inv, mark.done, .{try std.fmt.allocPrint(ctx.alloc, "{d} notification{s}", .{ items.len, if (items.len == 1) "" else "s" })});
            return 0;
        }
    };
}

/// How long a watch goes on through failures that may pass.
const patience: std.Io.Duration = .fromSeconds(5 * 60);

const Watch = struct {
    p: common.Printer,
    client: *api.Client,
    path: []const u8,
    page_size: u32,
    /// Every notification of the last look, as it was printed.
    seen: std.AutoHashMapUnmanaged(i64, []const u8) = .empty,
    /// The latest change of all looks; null before the first ended.
    newest: ?i64 = null,
    headed: bool = false,

    /// The items at `offset` and after in the list, and whether more follow;
    /// null when the server is out of reach for now.
    fn look(w: *Watch, page: u32) !?[]const json.Value {
        const ctx = w.p.ctx;
        const r = w.client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "{s}&page={d}&limit={d}", .{ w.path, page, w.page_size }), .{}) catch |e| return if (e == error.Reported) null else e;
        if (r.status >= 502 and r.status <= 504) {
            _ = w.client.failStatus(.GET, w.path, r) catch {};
            return null;
        }
        if (!r.ok()) return w.client.failStatus(.GET, w.path, r);
        const v = try w.client.parseValue(r.body);
        return if (v == .array) v.array.items else &.{};
    }

    /// Prints what changed since the last look; false when the server was out
    /// of reach. The first look prints one page; a later one reads on while
    /// all it finds is new.
    fn poll(w: *Watch) !bool {
        const ctx = w.p.ctx;
        const alloc = ctx.alloc;
        var next: std.AutoHashMapUnmanaged(i64, []const u8) = .empty;
        var changes: std.ArrayList(json.Value) = .empty;
        const first = @as(usize, w.p.limit) * (w.p.page - 1);
        const end = first + w.p.limit;
        var latest = w.newest orelse 0;
        var all_new = true;
        var page: u32 = @intCast(first / w.page_size + 1);
        reading: while (page < first / w.page_size + 100) : (page += 1) {
            const items = try w.look(page) orelse return false;
            for (items, 0..) |item, i| {
                const at = @as(usize, page - 1) * w.page_size + i;
                if (at < first) continue;
                if (at >= end and (w.newest == null or !all_new)) break :reading;
                const id = shape.int(item, "id");
                const now = try json.Stringify.valueAlloc(alloc, json.Value{ .object = try shape.build(alloc, shapes.notification_fields, item, null) }, .{});
                const before = w.seen.get(id);
                const changed = before == null or !std.mem.eql(u8, before.?, now);
                const older = w.newest != null and updated(item) < w.newest.?;
                if (at >= end and (!changed or older)) break :reading;
                try next.put(alloc, id, now);
                latest = @max(latest, updated(item));
                if (changed and (before != null or !older)) try changes.append(alloc, item) else all_new = false;
            }
            if (items.len < w.page_size or (@as(usize, page) * w.page_size >= end and (w.newest == null or !all_new))) break;
        }
        w.seen = next;
        w.newest = latest;
        try w.print(changes.items);
        return true;
    }

    fn print(w: *Watch, items: []const json.Value) !void {
        const ctx = w.p.ctx;
        if (items.len == 0) return;
        const out = w.p.out orelse {
            _ = try w.p.list(items, shapes.notification_fields, &columns);
            return ctx.out.flush();
        };
        const tty = ctx.stdout_tty;
        defer ctx.stdout_tty = tty;
        // One object on each line, on a terminal too.
        if (ctx.jq == null and ctx.template == null) ctx.stdout_tty = false;
        for (items) |item| {
            if (!out.csv) {
                _ = try w.p.one(item, shapes.notification_fields);
                continue;
            }
            var line: std.Io.Writer.Allocating = .init(ctx.alloc);
            const real = ctx.out;
            {
                ctx.out = &line.writer;
                defer ctx.out = real;
                _ = try w.p.one(item, shapes.notification_fields);
            }
            const text = line.written();
            // The header ends at the first line break: field names hold none.
            try real.writeAll(if (w.headed) text[std.mem.indexOfScalar(u8, text, '\n').? + 1 ..] else text);
            w.headed = true;
        }
        try ctx.out.flush();
    }
};

fn wait(ctx: *Ctx, inv: *const Invocation, comptime flag: []const u8, default: std.Io.Duration) !std.Io.Duration {
    const text = inv.get(flag) orelse return default;
    return .fromNanoseconds(accounts.nanoseconds(text) orelse return common.usage(ctx, "--" ++ flag ++ " takes a duration such as 30s or 5m, not \"{s}\"", .{text}));
}

fn watch(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const filter: Filter = try .init(ctx, inv);
    const interval = try wait(ctx, inv, "interval", .fromSeconds(5));
    if (interval.nanoseconds < std.time.ns_per_s) return common.usage(ctx, "--interval must be at least 1s", .{});
    const timeout = try wait(ctx, inv, "timeout", if (ctx.stdout_tty) .zero else .fromSeconds(60));
    if (timeout.nanoseconds < 0) return common.usage(ctx, "--timeout cannot be negative", .{});
    var s = try accounts.scope(ctx, inv, inv.on("this-repo"));
    var w: Watch = .{ .p = p, .client = &s.client, .path = try filter.path(ctx, &s), .page_size = @min(p.limit, try pageCap(&s.client)) };
    if (ctx.stdout_tty and p.out == null) try ctx.err.writeAll("Watching for notifications; press Ctrl-C to stop\n");
    try ctx.err.flush();

    // A watch may run for days: each look has memory of its own, freed once
    // the next one no longer compares with it.
    var arenas: [2]std.heap.ArenaAllocator = .{ .init(std.heap.page_allocator), .init(std.heap.page_allocator) };
    defer for (&arenas) |*a| a.deinit();
    const lasting = ctx.alloc;
    const real_err = ctx.err;
    defer {
        ctx.alloc = lasting;
        ctx.err = real_err;
    }
    const clock: std.Io.Clock = .awake;
    const start = clock.now(ctx.io);
    var down: ?std.Io.Timestamp = null;
    var turn: usize = 0;
    while (true) {
        ctx.alloc = arenas[turn].allocator();
        var said: std.Io.Writer.Allocating = .init(ctx.alloc);
        ctx.err = &said.writer;
        const reached = w.poll();
        ctx.err = real_err;
        const now = clock.now(ctx.io);
        if (reached) |ok| {
            if (ok) {
                down = null;
                turn = 1 - turn;
            } else {
                down = down orelse now;
                if (w.newest == null or down.?.durationTo(now).nanoseconds >= patience.nanoseconds) {
                    try ctx.err.writeAll(said.written());
                    return error.Reported;
                }
            }
        } else |e| {
            try ctx.err.writeAll(said.written());
            return e;
        }
        var pause = interval;
        if (timeout.nanoseconds > 0) {
            const left = timeout.nanoseconds - start.durationTo(now).nanoseconds;
            if (left <= 0) return 0;
            pause = .fromNanoseconds(@min(pause.nanoseconds, left));
        }
        try ctx.io.sleep(pause, clock);
        if (timeout.nanoseconds > 0 and start.durationTo(clock.now(ctx.io)).nanoseconds >= timeout.nanoseconds) return 0;
        _ = arenas[turn].reset(.retain_capacity);
    }
}

/// The most items the server puts on a page.
fn pageCap(client: *api.Client) !u32 {
    if (client.host.page_size) |n| return @max(1, n);
    const n = shape.int(try client.getValue("/settings/api"), "max_response_items");
    return if (n > 0) @intCast(@min(n, 1000)) else 50;
}
