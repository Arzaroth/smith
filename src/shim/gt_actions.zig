//! Workflow runs and their jobs as gt describes them. Forgejo numbers a run
//! by id in its API and by index in its URLs, and counts the attempts of each
//! job rather than of the run, whose attempt is the highest of them.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const actions = @import("../actions.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const common = @import("gt_common.zig");
const scopes = @import("gt_scope.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;

const step_fields = shape.sorted(&.{
    .{ .name = "completed_at", .as = .time },
    .{ .name = "conclusion" },
    .{ .name = "name" },
    .{ .name = "number", .as = .int },
    .{ .name = "started_at", .as = .time },
    .{ .name = "status" },
});

pub const job_fields = shape.sorted(&.{
    .{ .name = "completed_at", .as = .time },
    .{ .name = "conclusion" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "labels", .as = .strings },
    .{ .name = "name" },
    .{ .name = "run_attempt", .as = .int },
    .{ .name = "started_at", .as = .time },
    .{ .name = "status" },
    .{ .name = "steps", .as = .{ .many = step_fields } },
    .{ .name = "url" },
});

pub const run_fields = shape.sorted(&(before_jobs ++ after_jobs));
pub const detail_fields = shape.sorted(&(before_jobs ++ [_]shape.Field{.{ .name = "jobs", .as = .{ .many = job_fields } }} ++ after_jobs));

const before_jobs = [_]shape.Field{
    .{ .name = "actor" },
    .{ .name = "attempt", .as = .int },
    .{ .name = "branch" },
    .{ .name = "commit" },
    .{ .name = "completed_at", .as = .time },
    .{ .name = "conclusion" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "event" },
    .{ .name = "id", .as = .int },
};
const after_jobs = [_]shape.Field{
    .{ .name = "run_number", .as = .int },
    .{ .name = "started_at", .as = .time },
    .{ .name = "status" },
    .{ .name = "title" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url" },
    .{ .name = "workflow" },
    .{ .name = "workflow_path" },
};

comptime {
    for ([_][]const u8{ "list", "cancel", "rerun" }) |c| scopes.covers("run " ++ c, run_fields);
    for ([_][]const u8{ "view", "watch" }) |c| scopes.covers("run " ++ c, detail_fields);
    scopes.covers("run jobs", job_fields);
}

pub const Status = struct { status: []const u8, conclusion: []const u8 = "" };

const statuses = std.StaticStringMap(Status).initComptime(.{
    .{ "waiting", Status{ .status = "queued" } },
    .{ "blocked", Status{ .status = "waiting" } },
    .{ "running", Status{ .status = "in_progress" } },
    .{ "success", Status{ .status = "completed", .conclusion = "success" } },
    .{ "failure", Status{ .status = "completed", .conclusion = "failure" } },
    .{ "cancelled", Status{ .status = "completed", .conclusion = "cancelled" } },
    .{ "skipped", Status{ .status = "completed", .conclusion = "skipped" } },
});

fn statusOf(raw: []const u8) Status {
    return statuses.get(raw) orelse .{ .status = raw };
}

/// Forgejo's statuses for the ones gt filters by; null for a word gt lacks.
pub fn filtered(status: []const u8) ?[]const []const u8 {
    const map = std.StaticStringMap([]const []const u8).initComptime(.{
        .{ "queued", &.{"waiting"} },
        .{ "in_progress", &.{"running"} },
        .{ "waiting", &.{"blocked"} },
        .{ "requested", &.{"blocked"} },
        .{ "pending", &.{"blocked"} },
        .{ "action_required", &.{"blocked"} },
        .{ "completed", &.{ "success", "failure", "cancelled", "skipped" } },
        .{ "success", &.{"success"} },
        .{ "failure", &.{"failure"} },
        .{ "cancelled", &.{"cancelled"} },
        .{ "skipped", &.{"skipped"} },
        .{ "neutral", &.{"skipped"} },
    });
    return map.get(status);
}

pub fn completed(item: json.Value) bool {
    return std.mem.eql(u8, shape.text(item, "status"), "completed");
}

/// A job a rerun or log of the failed ones is about.
pub fn failed(job: json.Value) bool {
    return actions.failed(shape.text(job, "conclusion"));
}

/// `failure`, or `in_progress` before there is a conclusion.
pub fn state(item: json.Value) []const u8 {
    const conclusion = shape.text(item, "conclusion");
    return if (conclusion.len > 0) conclusion else shape.text(item, "status");
}

fn string(s: []const u8) json.Value {
    return .{ .string = s };
}

/// Servers send the epoch, or year 1, for what has not happened.
fn moment(v: json.Value) json.Value {
    if (v != .string) return .null;
    return if ((term.parseTime(v.string) orelse 0) > 0) v else .null;
}

fn first(item: json.Value, a: []const u8, b: []const u8) []const u8 {
    const v = shape.text(item, a);
    return if (v.len > 0) v else shape.text(item, b);
}

/// Reads runs of one repository, with their workflows' names.
pub const Reader = struct {
    ctx: *Ctx,
    client: *api.Client,
    place: *target.Place,
    files: ?[]const json.Value = null,
    names: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn init(ctx: *Ctx, place: *target.Place) Reader {
        return .{ .ctx = ctx, .client = &place.client, .place = place };
    }

    pub fn path(r: *const Reader, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return r.place.repo.path(r.ctx.alloc, "/actions" ++ fmt, args);
    }

    /// The workflow's name on the default branch; a file of another branch
    /// only goes by its file name.
    pub fn workflowName(r: *Reader, file: []const u8) ![]const u8 {
        if (r.names.get(file)) |name| return name;
        const known = r.files orelse try actions.files(r.client, r.place.repo, null);
        r.files = known;
        const name = for (known) |item| {
            if (std.mem.eql(u8, shape.text(item, "name"), file)) break (try actions.read(r.client, r.place.repo, item, null)).name;
        } else actions.stem(file);
        try r.names.put(r.ctx.alloc, file, name);
        return name;
    }

    /// `raw` as gt's object, but for its attempt, and named after its file.
    pub fn run(r: *Reader, raw: json.Value) !json.ObjectMap {
        const alloc = r.ctx.alloc;
        const s = statusOf(shape.text(raw, "status"));
        const file = shape.text(raw, "workflow_id");
        var o: json.ObjectMap = .empty;
        for ([_]struct { []const u8, json.Value }{
            .{ "actor", string(shape.text(raw, "trigger_user.login")) },
            .{ "branch", string(shape.text(raw, "prettyref")) },
            .{ "commit", string(shape.text(raw, "commit_sha")) },
            .{ "completed_at", if (std.mem.eql(u8, s.status, "completed")) moment(shape.at(raw, "stopped")) else .null },
            .{ "conclusion", string(s.conclusion) },
            .{ "created_at", moment(shape.at(raw, "created")) },
            .{ "event", string(first(raw, "event", "trigger_event")) },
            .{ "id", .{ .integer = shape.int(raw, "id") } },
            .{ "run_number", .{ .integer = shape.int(raw, "index_in_repo") } },
            .{ "started_at", moment(shape.at(raw, "started")) },
            .{ "status", string(s.status) },
            .{ "title", string(shape.text(raw, "title")) },
            .{ "updated_at", moment(shape.at(raw, "updated")) },
            .{ "url", string(shape.text(raw, "html_url")) },
            .{ "workflow", string(actions.stem(file)) },
            .{ "workflow_path", string(file) },
        }) |pair| try o.put(alloc, pair[0], pair[1]);
        return o;
    }

    pub fn rawRun(r: *Reader, id: u63) !json.Value {
        const v = try r.client.getValue(try r.path("/runs/{d}", .{id}));
        return if (v == .object) v else r.ctx.fail("run {d} not found in {s}/{s}", .{ id, r.place.repo.owner, r.place.repo.name });
    }

    /// One run with its attempt and, when `named`, its workflow's name.
    pub fn one(r: *Reader, id: u63, named: bool) !json.Value {
        var o = try r.run(try r.rawRun(id));
        try o.put(r.ctx.alloc, "attempt", .{ .integer = latest(try r.rawJobs(id)) });
        if (named) try o.put(r.ctx.alloc, "workflow", string(try r.workflowName(shape.text(.{ .object = o }, "workflow_path"))));
        return .{ .object = o };
    }

    pub fn rawJobs(r: *Reader, id: u63) ![]const json.Value {
        const v = try r.client.getValue(try r.path("/runs/{d}/jobs", .{id}));
        return if (v == .array) v.array.items else &.{};
    }

    /// The run with its jobs, steps included when `steps`.
    pub fn detailed(r: *Reader, id: u63, steps: bool) !json.Value {
        const raw = try r.rawRun(id);
        const jobs = try r.rawJobs(id);
        var o = try r.run(raw);
        try o.put(r.ctx.alloc, "attempt", .{ .integer = latest(jobs) });
        try o.put(r.ctx.alloc, "workflow", string(try r.workflowName(shape.text(raw, "workflow_id"))));
        try o.put(r.ctx.alloc, "jobs", .{ .array = .fromOwnedSlice(r.ctx.alloc, try r.jobsOf(raw, jobs, steps)) });
        return .{ .object = o };
    }

    pub fn jobsOf(r: *Reader, run_raw: json.Value, jobs: []const json.Value, steps: bool) ![]json.Value {
        const all = try r.ctx.alloc.alloc(json.Value, jobs.len);
        for (jobs, all) |raw, *j| j.* = try r.job(if (steps) try r.rawJob(shape.int(raw, "id"), raw) else raw, shape.at(run_raw, "created"));
        return all;
    }

    /// Forgejo tells a job's steps, and so its times, only when asked for the
    /// one job.
    fn rawJob(r: *Reader, id: i64, listed: json.Value) !json.Value {
        const answer = try r.client.raw(.GET, try r.path("/jobs/{d}", .{id}), .{});
        if (answer.status == 404) return listed;
        if (!answer.ok()) return r.client.failStatus(.GET, "/actions/jobs", answer);
        return r.client.parseValue(answer.body);
    }

    pub fn jobById(r: *Reader, id: u63) !json.Value {
        const raw = try r.client.getValue(try r.path("/jobs/{d}", .{id}));
        const o = try r.job(raw, .null);
        return o;
    }

    fn job(r: *Reader, raw: json.Value, created: json.Value) !json.Value {
        const alloc = r.ctx.alloc;
        const s = statusOf(shape.text(raw, "status"));
        var started: json.Value = .null;
        var stopped: json.Value = .null;
        var steps: json.Array = .init(alloc);
        for (shape.elements(raw, "steps")) |step| {
            const is = statusOf(shape.text(step, "status"));
            const from = moment(shape.at(step, "started"));
            const to = moment(shape.at(step, "stopped"));
            if (from != .null and (started == .null or seconds(from) < seconds(started))) started = from;
            if (to != .null and (stopped == .null or seconds(to) > seconds(stopped))) stopped = to;
            var o: json.ObjectMap = .empty;
            try o.put(alloc, "completed_at", to);
            try o.put(alloc, "conclusion", string(is.conclusion));
            try o.put(alloc, "name", string(shape.text(step, "name")));
            try o.put(alloc, "number", .{ .integer = shape.int(step, "number") });
            try o.put(alloc, "started_at", from);
            try o.put(alloc, "status", string(is.status));
            try steps.append(.{ .object = o });
        }
        var o: json.ObjectMap = .empty;
        for ([_]struct { []const u8, json.Value }{
            .{ "completed_at", if (std.mem.eql(u8, s.status, "completed")) stopped else .null },
            .{ "conclusion", string(s.conclusion) },
            .{ "created_at", moment(created) },
            .{ "id", .{ .integer = shape.int(raw, "id") } },
            .{ "labels", shape.at(raw, "runs_on") },
            .{ "name", string(shape.text(raw, "name")) },
            .{ "run_attempt", .{ .integer = shape.int(raw, "attempt") } },
            .{ "run_id", .{ .integer = shape.int(raw, "run_id") } },
            .{ "started", .{ .bool = shape.int(raw, "task_id") > 0 } },
            .{ "started_at", started },
            .{ "status", string(s.status) },
            .{ "steps", .{ .array = steps } },
            .{ "url", string(shape.text(raw, "html_url")) },
        }) |pair| try o.put(alloc, pair[0], pair[1]);
        return .{ .object = o };
    }

    /// `run`, with its jobs, as it was in an earlier attempt: jobs that were
    /// not run again keep the attempt they had. Forgejo only lists what ran
    /// back then, without the steps.
    pub fn atAttempt(r: *Reader, now: json.Value, attempt: i64) !json.Value {
        const ctx = r.ctx;
        const last = shape.int(now, "attempt");
        if (attempt > last) return ctx.fail("attempt {d} not found in run {d}", .{ attempt, shape.int(now, "id") });
        if (attempt == last) return now;
        const number = shape.int(now, "run_number");
        const Filter = struct {
            number: i64,
            pub fn keep(f: @This(), task: json.Value) !bool {
                return shape.int(task, "run_number") == f.number;
            }
        };
        const tasks = try r.client.listMatching(try r.path("/tasks", .{}), std.math.maxInt(u32), "workflow_runs", Filter{ .number = number });
        std.mem.sort(json.Value, tasks, {}, struct {
            fn before(_: void, a: json.Value, b: json.Value) bool {
                return shape.int(a, "id") < shape.int(b, "id");
            }
        }.before);
        const jobs = try ctx.alloc.dupe(json.Value, shape.elements(now, "jobs"));
        for (jobs) |*j| if (shape.int(j.*, "run_attempt") > attempt) {
            j.* = try r.earlier(j.*, tasks, attempt);
        };
        var o = try now.object.clone(ctx.alloc);
        try o.put(ctx.alloc, "jobs", .{ .array = .fromOwnedSlice(ctx.alloc, jobs) });
        try o.put(ctx.alloc, "attempt", .{ .integer = attempt });
        var started: json.Value = .null;
        var stopped: json.Value = .null;
        var conclusion: []const u8 = "skipped";
        for (jobs) |j| {
            const from = shape.at(j, "started_at");
            const to = shape.at(j, "completed_at");
            if (from != .null and (started == .null or seconds(from) < seconds(started))) started = from;
            if (to != .null and (stopped == .null or seconds(to) > seconds(stopped))) stopped = to;
            if (rank(shape.text(j, "conclusion")) > rank(conclusion)) conclusion = shape.text(j, "conclusion");
        }
        for (jobs) |j| if (shape.int(j, "run_attempt") == attempt) {
            try o.put(ctx.alloc, "url", string(shape.text(j, "url")));
            break;
        };
        try o.put(ctx.alloc, "started_at", started);
        try o.put(ctx.alloc, "completed_at", stopped);
        try o.put(ctx.alloc, "status", string("completed"));
        try o.put(ctx.alloc, "conclusion", string(conclusion));
        return .{ .object = o };
    }

    fn earlier(r: *Reader, now: json.Value, tasks: []const json.Value, attempt: i64) !json.Value {
        const ctx = r.ctx;
        const name = shape.text(now, "name");
        var count: i64 = 0;
        var found: json.Value = .null;
        for (tasks) |task| {
            if (!std.mem.eql(u8, shape.text(task, "name"), name)) continue;
            count += 1;
            if (count == attempt) found = task;
        }
        // An attempt that waits or was cancelled before a runner took it is
        // not listed, and jobs may share a name.
        const waiting: i64 = if (shape.on(now, "started")) 0 else 1;
        if (found == .null or count + waiting != shape.int(now, "run_attempt")) return ctx.fail("Forgejo does not say how attempt {d} of job \"{s}\" went", .{ attempt, name });
        const s = statusOf(shape.text(found, "status"));
        var o = try now.object.clone(ctx.alloc);
        try o.put(ctx.alloc, "run_attempt", .{ .integer = attempt });
        try o.put(ctx.alloc, "status", string(s.status));
        try o.put(ctx.alloc, "conclusion", string(s.conclusion));
        try o.put(ctx.alloc, "started", .{ .bool = true });
        try o.put(ctx.alloc, "started_at", moment(shape.at(found, "run_started_at")));
        try o.put(ctx.alloc, "completed_at", moment(shape.at(found, "updated_at")));
        try o.put(ctx.alloc, "steps", .{ .array = .init(ctx.alloc) });
        const url = shape.text(now, "url");
        if (std.mem.lastIndexOf(u8, url, "/attempt/")) |i| try o.put(ctx.alloc, "url", string(try std.fmt.allocPrint(ctx.alloc, "{s}/attempt/{d}", .{ url[0..i], attempt })));
        return .{ .object = o };
    }

    pub fn logs(r: *Reader, id: i64, attempt: i64, step: ?i64) !?[]const u8 {
        var q: common.Query = try .init(r.ctx, "{s}", .{try r.path("/jobs/{d}/logs", .{id})});
        if (attempt > 0) try q.add("attempt", try std.fmt.allocPrint(r.ctx.alloc, "{d}", .{attempt}));
        if (step) |n| try q.add("step", try std.fmt.allocPrint(r.ctx.alloc, "{d}", .{n}));
        const answer = try r.client.raw(.GET, q.path.items, .{ .accept = "text/plain" });
        if (answer.status == 404) return null;
        if (!answer.ok()) return r.client.failStatus(.GET, q.path.items, answer);
        return answer.body;
    }
};

fn rank(conclusion: []const u8) u8 {
    if (std.mem.eql(u8, conclusion, "failure")) return 3;
    if (std.mem.eql(u8, conclusion, "cancelled")) return 2;
    return if (std.mem.eql(u8, conclusion, "success")) 1 else 0;
}

fn seconds(v: json.Value) i64 {
    return if (v == .string) term.parseTime(v.string) orelse 0 else 0;
}

pub fn latest(jobs: []const json.Value) i64 {
    var n: i64 = 1;
    for (jobs) |j| n = @max(n, shape.int(j, "attempt"));
    return n;
}

/// The job `raw` names by id or name.
pub fn findJob(ctx: *Ctx, jobs: []const json.Value, raw_in: []const u8, run: i64) !json.Value {
    const raw = std.mem.trim(u8, raw_in, " \t\r\n");
    if (std.fmt.parseInt(i64, raw, 10)) |id| {
        for (jobs) |j| if (shape.int(j, "id") == id) return j;
    } else |_| {}
    for ([_]bool{ false, true }) |fold| {
        var found: ?json.Value = null;
        for (jobs) |j| {
            const name = shape.text(j, "name");
            if (!(if (fold) std.ascii.eqlIgnoreCase(name, raw) else std.mem.eql(u8, name, raw))) continue;
            if (found) |f| return ctx.fail("job \"{s}\" is ambiguous in run {d} (IDs {d}, {d}); pass an ID", .{ raw, run, shape.int(f, "id"), shape.int(j, "id") });
            found = j;
        }
        if (found) |f| return f;
    }
    return ctx.fail("job \"{s}\" not found in run {d}", .{ raw, run });
}

/// How a command's argument names a run: by id, or by the URL of the run, an
/// attempt of it or one of its jobs.
pub const Reference = struct {
    id: ?u63 = null,
    index: ?u63 = null,
    repo: ?[]const u8 = null,
    attempt: ?u32 = null,
    /// Counts the run's jobs from 0, as Forgejo's URLs do.
    job: ?u32 = null,
    job_attempt: ?u32 = null,

    pub fn parse(ctx: *Ctx, inv: *const Invocation) !Reference {
        var ref: Reference = .{};
        const takes_attempt = std.mem.eql(u8, inv.command.?.path, "run view");
        if (takes_attempt) if (inv.get("attempt")) |raw| {
            ref.attempt = std.fmt.parseInt(u32, raw, 10) catch 0;
            if (ref.attempt.? < 1) return common.usage(ctx, "--attempt must be positive", .{});
        };
        const arg = std.mem.trim(u8, inv.arg(0) orelse return ref, " \t\r\n");
        if (std.mem.indexOf(u8, arg, "://") == null) {
            const digits = if (std.mem.startsWith(u8, arg, "#")) arg[1..] else arg;
            const id = std.fmt.parseInt(u63, digits, 10) catch 0;
            if (id < 1) return common.usage(ctx, "invalid run \"{s}\": use a run ID or URL", .{arg});
            ref.id = id;
            return ref;
        }
        const marker = "/actions/runs/";
        const url = std.mem.trimEnd(u8, arg[0 .. std.mem.indexOfAny(u8, arg, "?#") orelse arg.len], "/");
        const web = std.mem.startsWith(u8, url, "https://") or std.mem.startsWith(u8, url, "http://");
        const i = std.mem.indexOf(u8, url, marker) orelse 0;
        if (i == 0 or !web or std.mem.indexOfScalar(u8, url[0..i], '@') != null) return common.usage(ctx, "\"{s}\" is not a run URL; use a run ID or URL", .{arg});
        ref.repo = url[0..i];
        var parts = std.mem.splitScalar(u8, url[i + marker.len ..], '/');
        ref.index = std.fmt.parseInt(u63, parts.first(), 10) catch 0;
        if (ref.index.? < 1) return common.usage(ctx, "\"{s}\" is not a run URL; use a run ID or URL", .{arg});
        const kind = parts.next() orelse return ref;
        if (std.mem.eql(u8, kind, "attempts")) {
            const n = positive(parts.next()) orelse return common.usage(ctx, "a run attempt URL requires a positive attempt number", .{});
            if (parts.next() != null) return common.usage(ctx, "a run attempt URL requires a positive attempt number", .{});
            if (!takes_attempt) return common.usage(ctx, "gt {s} cannot be combined with a run attempt URL", .{inv.command.?.path});
            if (ref.attempt) |a| if (a != n) return common.usage(ctx, "--attempt {d} cannot be combined with the URL of attempt {d}", .{ a, n });
            ref.attempt = n;
        } else if (std.mem.eql(u8, kind, "jobs")) {
            ref.job = std.fmt.parseInt(u32, parts.next() orelse "", 10) catch return common.usage(ctx, "a job URL requires a job number", .{});
            const rest = parts.next() orelse return ref;
            ref.job_attempt = if (std.mem.eql(u8, rest, "attempt")) positive(parts.next()) else null;
            if (ref.job_attempt == null or parts.next() != null) return common.usage(ctx, "a job URL requires a job number", .{});
            if (ref.attempt) |a| if (a != ref.job_attempt.?) return common.usage(ctx, "--attempt {d} cannot be combined with the URL of attempt {d}", .{ a, ref.job_attempt.? });
        } else return common.usage(ctx, "unexpected run URL suffix", .{});
        return ref;
    }

    fn positive(raw: ?[]const u8) ?u32 {
        const n = std.fmt.parseInt(u32, raw orelse return null, 10) catch return null;
        return if (n > 0) n else null;
    }

    pub fn given(ref: Reference) bool {
        return ref.id != null or ref.index != null;
    }
};

pub const Selected = struct { place: *target.Place, id: u63 };

/// The run a command is about, asking for one on a terminal when no argument
/// names it. `offered` are the statuses, as gt filters by them, to choose
/// from.
pub fn select(ctx: *Ctx, inv: *const Invocation, ref: Reference, offered: []const []const u8) !Selected {
    if (!ref.given() and !ctx.interactive()) return common.usage(ctx, "missing run ID", .{});
    const place = try ctx.alloc.create(target.Place);
    place.* = try target.repository(ctx, inv, ref.repo);
    if (ref.id) |id| return .{ .place = place, .id = id };
    var reader: Reader = .init(ctx, place);
    if (ref.index) |index| {
        const v = try place.client.getValue(try reader.path("/runs?page=1&limit=1&run_number={d}", .{index}));
        const found = shape.elements(v, "workflow_runs");
        if (found.len == 0) return ctx.fail("run {d} not found in {s}/{s}", .{ index, place.repo.owner, place.repo.name });
        const id = shape.int(found[0], "id");
        if (id <= 0 or shape.int(found[0], "index_in_repo") != index) return ctx.fail("the server did not return run number {d}", .{index});
        return .{ .place = place, .id = @intCast(id) };
    }
    var q: common.Query = try .init(ctx, "{s}", .{try reader.path("/runs?page=1&limit=10", .{})});
    for (offered) |s| for (filtered(s).?) |theirs| try q.add("status", theirs);
    const found = shape.elements(try place.client.getValue(q.path.items), "workflow_runs");
    if (found.len == 0) return ctx.fail("no such runs in {s}/{s}; pass a run ID", .{ place.repo.owner, place.repo.name });
    for (found, 1..) |raw, n| {
        const line = try std.fmt.allocPrint(ctx.alloc, "{s}  {s}  {s}  (run {d}, {s})", .{ shape.text(raw, "title"), shape.text(raw, "workflow_id"), shape.text(raw, "prettyref"), shape.int(raw, "id"), shape.text(raw, "status") });
        try ctx.err.print("{d}. {s}\n", .{ n, try term.clean(ctx.alloc, line, false) });
    }
    const answer = std.mem.trim(u8, try ctx.prompt("Select a run"), " \t\r\n");
    const n = std.fmt.parseInt(usize, answer, 10) catch 0;
    if (n < 1 or n > found.len) return ctx.fail("\"{s}\" is not one of the runs listed", .{answer});
    const id = shape.int(found[n - 1], "id");
    if (id <= 0) return ctx.fail("invalid run ID", .{});
    return .{ .place = place, .id = @intCast(id) };
}

test filtered {
    try std.testing.expectEqual(4, filtered("completed").?.len);
    try std.testing.expectEqual(null, filtered("running"));
}
