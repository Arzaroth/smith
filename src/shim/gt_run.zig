const std = @import("std");
const json = std.json;
const actions = @import("../actions.zig");
const git = @import("../git.zig");
const term = @import("../term.zig");
const Ctx = @import("../Ctx.zig");
const Tool = @import("Tool.zig");
const Invocation = Tool.Invocation;
const common = @import("gt_common.zig");
const target = @import("gt_target.zig");
const act = @import("gt_actions.zig");
const shape = @import("shape.zig");
const eql = std.mem.eql;
const no_output = common.repo_flags ++ [_][]const u8{ "host", "user" };

pub const answers = [_]Tool.Answer{
    .{ .path = "run list", .takes = &(common.in_repo ++ .{ "actor", "branch", "commit", "event", "since", "status", "until", "workflow" }), .run = list },
    .{ .path = "run view", .takes = &(common.view_flags ++ .{ "attempt", "exit-status", "job", "no-jobs", "log", "log-failed" }), .run = view },
    .{ .path = "run watch", .takes = &(common.write_flags ++ .{ "interval", "timeout", "expect-head" }), .run = watch },
    .{ .path = "run jobs", .takes = &common.in_repo, .run = jobs },
    .{ .path = "run artifact list", .takes = &common.in_repo, .run = artifacts },
    .{ .path = "run logs", .takes = &(no_output ++ .{ "clobber", "dir", "failed", "follow", "interval", "job", "output", "skip-existing", "tail", "timeout", "timestamps" }), .run = logs },
    .{ .path = "run download", .takes = &(no_output ++ .{ "clobber", "dir", "name", "output", "pattern", "skip-existing", "zip" }), .run = @import("gt_artifact.zig").download },
    .{ .path = "run cancel", .takes = &(common.write_flags ++ .{"force"}), .run = change },
    .{ .path = "run rerun", .takes = &(common.write_flags ++ .{ "job", "failed" }), .run = change },
    .{ .path = "run delete", .takes = &(no_output ++ .{"yes"}), .run = change },
} ++ @import("gt_workflow.zig").answers;

pub const refusals = [_]Tool.Refusal{};

const artifact_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "expired", .as = .boolean },
    .{ .name = "expires_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "name" },
    .{ .name = "size_in_bytes", .as = .int },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "archive_download_url" },
});

const Filter = struct {
    actor: ?[]const u8,
    since: ?i64,
    until: ?i64,

    pub fn keep(f: @This(), item: json.Value) !bool {
        if (f.actor) |name| if (!std.ascii.eqlIgnoreCase(name, shape.text(item, "trigger_user.login"))) return false;
        if (f.since == null and f.until == null) return true;
        const created = term.parseTime(shape.text(item, "created")) orelse return false;
        return created >= (f.since orelse 0) and created <= (f.until orelse std.math.maxInt(i64));
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const filter: Filter = .{ .actor = inv.get("actor"), .since = try common.moment(ctx, inv, "since"), .until = try common.moment(ctx, inv, "until") };
    if (filter.since != null and filter.until != null and filter.since.? > filter.until.?) return common.usage(ctx, "--since must not be later than --until", .{});
    var t = try target.repository(ctx, inv, null);
    var reader: act.Reader = .init(ctx, &t);
    var q = try common.Query.init(ctx, "{s}", .{try reader.path("/runs", .{})});
    if (inv.get("branch")) |name| try q.add("ref", try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{name}));
    try q.add("event", inv.get("event"));
    try q.add("head_sha", inv.get("commit"));
    if (inv.get("status")) |s| {
        const statuses = act.filtered(s) orelse return common.usage(ctx, "invalid run status: {s}", .{s});
        for (statuses) |status| try q.add("status", status);
    }
    if (inv.get("workflow")) |name| try q.add("workflow_id", (try actions.require(&t.client, t.repo, name, null)).file);
    const found = try t.client.listMatching(q.path.items, p.limit * p.page + 1, "workflow_runs", filter);
    try p.hint(found.len);
    const items = p.window(found);
    const rows = try ctx.alloc.alloc(json.Value, items.len);
    for (items, rows) |item, *row| {
        var o = try reader.run(item);
        if (p.wants("workflow") or p.out == null) try o.put(ctx.alloc, "workflow", .{ .string = try reader.workflowName(shape.text(item, "workflow_id")) });
        if (p.wants("attempt")) {
            const id = try validId(ctx, shape.int(item, "id"));
            try o.put(ctx.alloc, "attempt", .{ .integer = act.latest(try reader.rawJobs(id)) });
        }
        row.* = .{ .object = o };
    }
    return p.list(rows, act.run_fields, &.{ "id", "status", "conclusion", "workflow", "branch", "title" });
}

fn validId(ctx: *Ctx, id: i64) !u63 {
    if (id <= 0) return ctx.fail("the server returned an invalid Actions ID", .{});
    return @intCast(id);
}

fn wholeRun(ctx: *Ctx, inv: *const Invocation, offered: []const []const u8) !act.Selected {
    const ref = try act.Reference.parse(ctx, inv);
    if (ref.job != null) return common.usage(ctx, "expected a run, not a job URL", .{});
    return act.select(ctx, inv, ref, offered);
}

fn jobs(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const s = try wholeRun(ctx, inv, &.{});
    var reader: act.Reader = .init(ctx, s.place);
    const raw = try reader.rawRun(s.id);
    const found = try reader.rawJobs(s.id);
    try p.hint(found.len);
    return p.list(try reader.jobsOf(raw, p.window(found), p.wants("steps") or p.wants("started_at") or p.wants("completed_at")), act.job_fields, &.{ "id", "name", "status", "conclusion" });
}

fn artifacts(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const s = try wholeRun(ctx, inv, &.{});
    const reader: act.Reader = .init(ctx, s.place);
    const found = try reader.client.listValues(try reader.path("/runs/{d}/artifacts", .{s.id}), p.limit * p.page + 1, "artifacts");
    try p.hint(found.len);
    return p.list(p.window(found), artifact_fields, &.{ "id", "name", "size_in_bytes", "expired" });
}

fn jobOf(ctx: *Ctx, inv: *const Invocation, ref: act.Reference, id: u63, all: []const json.Value) !?json.Value {
    if (ref.job) |index| {
        if (inv.given("job")) return common.usage(ctx, "--job conflicts with a job URL", .{});
        if (index >= all.len) return ctx.fail("no job at index {d} in run {d}", .{ index, id });
        if (ref.job_attempt) |expected| {
            const field = if (eql(u8, inv.path(), "run rerun")) "attempt" else "run_attempt";
            if (shape.int(all[index], field) != expected) return ctx.fail("job {d} does not match attempt {d}", .{ index, expected });
        }
        return all[index];
    }
    if (inv.get("job")) |name| return try act.findJob(ctx, all, name, id);
    return null;
}

fn forJob(ctx: *Ctx, inv: *const Invocation, ref: act.Reference) !act.Selected {
    if (ref.given() or !inv.given("job")) return act.select(ctx, inv, ref, &.{});
    const id = std.fmt.parseInt(u63, inv.get("job").?, 10) catch 0;
    if (id == 0) return common.usage(ctx, "a job name requires a run ID", .{});
    const place = try ctx.alloc.create(target.Place);
    place.* = try target.repository(ctx, inv, null);
    var reader: act.Reader = .init(ctx, place);
    return .{ .place = place, .id = try validId(ctx, shape.int(try reader.jobById(id), "run_id")) };
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const ref = try act.Reference.parse(ctx, inv);
    const logging = inv.on("log") or inv.on("log-failed");
    if (logging and (inv.on("web") or p.out != null or (inv.on("log") and inv.on("log-failed")))) return common.usage(ctx, "select one log option without --web or structured output", .{});
    const choose = ref.job != null or inv.given("job");
    if (inv.on("no-jobs") and (logging or choose)) return common.usage(ctx, "--no-jobs conflicts with job and log options", .{});
    const s = try forJob(ctx, inv, ref);
    var reader: act.Reader = .init(ctx, s.place);
    const attempt = ref.attempt orelse ref.job_attempt;
    const details = choose or logging or attempt != null or (!inv.on("no-jobs") and (p.out == null or p.wants("jobs")));
    var run = if (details) try reader.detailed(s.id, true) else try reader.one(s.id, p.wants("workflow") or p.out == null);
    if (attempt) |n| run = try reader.atAttempt(run, n);
    const selected = try jobOf(ctx, inv, ref, s.id, shape.elements(run, "jobs"));
    if (selected) |j| try run.object.put(ctx.alloc, "jobs", .{ .array = .fromOwnedSlice(ctx.alloc, try ctx.alloc.dupe(json.Value, &.{j})) });
    if (inv.on("no-jobs")) _ = run.object.swapRemove("jobs");
    const focus = selected orelse run;
    if (inv.on("web")) {
        try ctx.openBrowser(shape.text(focus, "url"));
    } else if (logging) {
        try emitLogs(ctx, &reader, shape.elements(run, "jobs"), .{ .failed = inv.on("log-failed") });
    } else _ = try p.one(run, act.detail_fields);
    return if (inv.on("exit-status") and act.completed(focus) and !eql(u8, act.state(focus), "success")) 5 else 0;
}

const LogOptions = struct {
    failed: bool = false,
    timestamps: bool = false,
    tail: u32 = 0,

    fn write(opts: LogOptions, ctx: *Ctx, data: []const u8, prefix: []const u8) !void {
        var rest = data;
        if (opts.tail != 0) {
            var remaining = opts.tail;
            var at = data.len;
            if (at > 0 and data[at - 1] == '\n') at -= 1;
            while (at > 0) {
                at -= 1;
                if (data[at] != '\n') continue;
                remaining -= 1;
                if (remaining == 0) {
                    rest = data[at + 1 ..];
                    break;
                }
            }
        }
        while (rest.len > 0) {
            const end = if (std.mem.indexOfScalar(u8, rest, '\n')) |n| n + 1 else rest.len;
            var line = rest[0..end];
            rest = rest[end..];
            if (!opts.timestamps) {
                if (std.mem.indexOfScalar(u8, line, ' ')) |i| {
                    if (term.parseTime(line[0..i]) != null) line = line[i + 1 ..];
                }
            }
            if (prefix.len > 0) try ctx.out.print("{s}\t", .{prefix});
            try ctx.out.writeAll(if (ctx.stdout_tty) try term.clean(ctx.alloc, line, true) else line);
        }
    }
};

fn emitLogs(ctx: *Ctx, reader: *act.Reader, items: []const json.Value, opts: LogOptions) !void {
    var printed = false;
    for (items) |job| {
        if (opts.failed and !act.failed(job)) continue;
        const id = shape.int(job, "id");
        const attempt = shape.int(job, "run_attempt");
        var data: std.ArrayList(u8) = .empty;
        if (opts.failed) for (shape.elements(job, "steps")) |step| {
            if (!act.failed(step)) continue;
            const part = try reader.logs(id, attempt, shape.int(step, "number")) orelse continue;
            try data.appendSlice(ctx.alloc, part);
        };
        const content = if (data.items.len > 0) data.items else try reader.logs(id, attempt, null) orelse continue;
        try ctx.err.print("{s} (job {d})\n", .{ try term.clean(ctx.alloc, shape.text(job, "name"), false), id });
        try opts.write(ctx, content, "");
        printed = true;
    }
    if (!printed) return ctx.fail("no matching job logs", .{});
}

fn logs(ctx: *Ctx, inv: *const Invocation) !u8 {
    const ref = try act.Reference.parse(ctx, inv);
    const archive = inv.given("output") or inv.given("dir");
    const follow = inv.on("follow");
    const selected = inv.given("job") or ref.job != null;
    const tail = if (inv.get("tail")) |n| std.fmt.parseInt(u32, n, 10) catch 0 else 0;
    if (inv.given("tail") and tail == 0) return common.usage(ctx, "--tail must be positive", .{});
    if (!follow and (inv.given("interval") or inv.given("timeout"))) return common.usage(ctx, "--interval and --timeout require --follow", .{});
    if (archive and (selected or follow or inv.on("failed") or inv.on("timestamps") or tail > 0)) return common.usage(ctx, "--output and --dir save the whole log archive", .{});
    if (!archive and (inv.on("clobber") or inv.on("skip-existing"))) return common.usage(ctx, "choose --output or --dir to save logs", .{});
    if ((follow and tail > 0) or (inv.on("failed") and (follow or selected))) return common.usage(ctx, "incompatible log filters", .{});
    const poll = try Poll.init(ctx, inv);
    const s = try forJob(ctx, inv, ref);
    if (archive) {
        const d = try @import("gt_artifact.zig").Destination.init(ctx, inv);
        const reader: act.Reader = .init(ctx, s.place);
        try d.save(reader.client, try reader.path("/runs/{d}/logs", .{s.id}), try std.fmt.allocPrint(ctx.alloc, "run-{d}-logs.zip", .{s.id}));
        return 0;
    }
    const opts: LogOptions = .{ .failed = inv.on("failed"), .timestamps = inv.on("timestamps"), .tail = tail };
    const start = std.Io.Clock.awake.now(ctx.io);
    const outer = ctx.alloc;
    var progress: std.AutoHashMapUnmanaged(i64, struct { attempt: i64, pos: usize }) = .empty;
    while (true) {
        var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer arena.deinit();
        ctx.alloc = arena.allocator();
        defer ctx.alloc = outer;
        var reader: act.Reader = .init(ctx, s.place);
        const raw = try reader.rawRun(s.id);
        const all = try reader.jobsOf(raw, try reader.rawJobs(s.id), opts.failed);
        const one = try jobOf(ctx, inv, ref, s.id, all);
        const items: []const json.Value = if (one) |j| &.{j} else all;
        if (!follow) {
            try emitLogs(ctx, &reader, items, opts);
            return 0;
        }
        const focus = one orelse json.Value{ .object = try reader.run(raw) };
        for (items) |job| {
            const id = shape.int(job, "id");
            const attempt = shape.int(job, "run_attempt");
            const data = try reader.logs(id, attempt, null) orelse continue;
            const slot = try progress.getOrPut(outer, id);
            const previous = if (slot.found_existing and slot.value_ptr.attempt == attempt and slot.value_ptr.pos <= data.len) slot.value_ptr.pos else 0;
            const end = if (act.completed(job) or act.completed(focus)) data.len else if (std.mem.lastIndexOfScalar(u8, data, '\n')) |i| i + 1 else 0;
            if (end > previous) try opts.write(ctx, data[previous..end], if (items.len > 1) try term.clean(ctx.alloc, shape.text(job, "name"), false) else "");
            slot.value_ptr.* = .{ .attempt = attempt, .pos = end };
        }
        try ctx.out.flush();
        if (act.completed(focus)) return if (progress.count() > 0) 0 else ctx.fail("no matching job logs", .{});
        const left = poll.timeout - start.durationTo(std.Io.Clock.awake.now(ctx.io)).nanoseconds;
        if (left <= 0) return 3;
        try ctx.io.sleep(.fromNanoseconds(@min(left, poll.interval)), .awake);
        if (start.durationTo(std.Io.Clock.awake.now(ctx.io)).nanoseconds >= poll.timeout) return 3;
    }
}

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const ref = try act.Reference.parse(ctx, inv);
    const rerun = eql(u8, inv.path(), "run rerun");
    if (!rerun and ref.job != null) return common.usage(ctx, "a job URL does not select a whole run", .{});
    if (inv.on("force")) return ctx.fail("Forgejo cannot force-cancel a run", .{});
    if (inv.on("failed") and (inv.given("job") or ref.job != null)) return common.usage(ctx, "--failed conflicts with a selected job", .{});
    const s = try act.select(ctx, inv, ref, if (rerun) &.{"completed"} else &.{});
    var reader: act.Reader = .init(ctx, s.place);
    const run = try reader.one(s.id, p.wants("workflow"));
    if (eql(u8, inv.path(), "run delete")) {
        try common.confirm(ctx, inv, "Delete run {d} in {s}/{s}?", .{ s.id, s.place.repo.owner, s.place.repo.name });
        _ = try reader.client.call(.DELETE, try reader.path("/runs/{d}", .{s.id}), .{});
        return 0;
    }
    if (rerun != act.completed(run)) return ctx.fail("cannot {s} a run in state {s}", .{ if (rerun) "rerun" else "cancel", act.state(run) });
    if (inv.on("failed")) {
        if (!try actions.rerunFailed(reader.client, s.place.repo, s.id)) return ctx.fail("no failed jobs in run {d}", .{s.id});
    } else {
        const selected = if (rerun) try jobOf(ctx, inv, ref, s.id, try reader.rawJobs(s.id)) else null;
        const path = if (selected) |j| try reader.path("/jobs/{d}/rerun", .{try validId(ctx, shape.int(j, "id"))}) else try reader.path("/runs/{d}/{s}", .{ s.id, if (rerun) "rerun" else "cancel" });
        _ = try reader.client.call(.POST, path, .{});
    }
    return p.one(run, act.run_fields);
}

pub const Poll = struct {
    interval: i64,
    timeout: i64,

    pub fn init(ctx: *Ctx, inv: *const Invocation) !Poll {
        const nanos = @import("gt_accounts.zig").nanoseconds;
        const interval = nanos(inv.get("interval") orelse "3s") orelse 0;
        const timeout = nanos(inv.get("timeout") orelse "1h") orelse 0;
        if (interval < std.time.ns_per_s or timeout <= 0) return common.usage(ctx, "use an interval of at least 1s and a positive timeout", .{});
        return .{ .interval = interval, .timeout = timeout };
    }

    pub fn follow(poll: Poll, ctx: *Ctx, s: act.Selected, p: ?*const common.Printer, head: ?[]const u8) !u8 {
        const start = std.Io.Clock.awake.now(ctx.io);
        const outer = ctx.alloc;
        while (true) {
            var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
            defer arena.deinit();
            ctx.alloc = arena.allocator();
            defer ctx.alloc = outer;
            var reader: act.Reader = .init(ctx, s.place);
            const run = try reader.detailed(s.id, true);
            if (head) |expected| if (!std.ascii.startsWithIgnoreCase(shape.text(run, "commit"), expected)) {
                try ctx.err.print("run {d} is for another commit\n", .{s.id});
                return 6;
            };
            if (act.completed(run)) {
                if (p) |printer| _ = try printer.one(run, act.detail_fields) else try emitLogs(ctx, &reader, shape.elements(run, "jobs"), .{});
                return if (eql(u8, act.state(run), "success")) 0 else 5;
            }
            const left = poll.timeout - start.durationTo(std.Io.Clock.awake.now(ctx.io)).nanoseconds;
            if (left <= 0) return 3;
            try ctx.io.sleep(.fromNanoseconds(@min(left, poll.interval)), .awake);
            if (start.durationTo(std.Io.Clock.awake.now(ctx.io)).nanoseconds >= poll.timeout) return 3;
        }
    }
};

fn watch(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const poll = try Poll.init(ctx, inv);
    const expected = if (inv.get("expect-head")) |rev| head: {
        const commit = try std.fmt.allocPrint(ctx.alloc, "{s}^{{commit}}", .{rev});
        if (try git.capture(ctx, &.{ "rev-parse", "--verify", "--quiet", "--end-of-options", commit })) |sha| break :head sha;
        if (rev.len < 4 or rev.len > 64) return common.usage(ctx, "expected a commit hash or local revision", .{});
        for (rev) |c| if (!std.ascii.isHex(c)) return common.usage(ctx, "expected a commit hash or local revision", .{});
        break :head rev;
    } else null;
    return poll.follow(ctx, try wholeRun(ctx, inv, &.{ "queued", "in_progress", "waiting" }), &p, expected);
}
