const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;
const eql = common.eql;

const actions = @import("../actions.zig");
const git = @import("../git.zig");
const query = @import("../cmd/common.zig").query;
const select_flags = [_][]const u8{ "repo", "branch", "pipeline-id" };

pub const answers = [_]Tool.Answer{
    .{ .path = "ci run", .takes = &.{ "branch", "input", "repo", "web" }, .run = dispatch },
    .{ .path = "job artifact", .takes = &.{ "repo", "path", "list-paths" }, .run = artifact },
    .{ .path = "ci list", .takes = &(common.list_flags ++ [_][]const u8{ "ref", "sha", "name", "source", "status", "username", "updated-after", "updated-before", "order", "sort" }), .run = list },
    .{ .path = "ci get", .takes = &(select_flags ++ common.out_flags ++ [_][]const u8{ "merge-request", "status", "with-job-details" }), .run = details },
    .{ .path = "ci status", .takes = &(select_flags ++ common.out_flags ++ [_][]const u8{ "wait", "live", "compact" }), .run = details },
    .{ .path = "ci view", .takes = &.{ "repo", "branch", "pipelineid", "web" }, .run = details },
    .{ .path = "ci trace", .takes = &select_flags, .run = job },
    .{ .path = "ci retry", .takes = &select_flags, .run = job },
    .{ .path = "ci cancel pipeline", .takes = &.{"repo"}, .run = change },
    .{ .path = "ci delete", .takes = &.{ "repo", "status", "source", "older-than", "page", "per-page", "paginate" }, .run = change },
};

pub const refusals = [_]Tool.Refusal{
    .{ .path = "ci cancel job", .why = "Forgejo cancels whole runs. Use smith --mode glab ci cancel pipeline" },
    .{ .path = "ci config", .why = "Forgejo uses Actions workflows" },
    .{ .path = "ci lint", .why = "Forgejo cannot lint GitLab CI files" },
    .{ .path = "ci run-trig", .why = "Forgejo has no GitLab pipeline trigger tokens" },
    .{ .path = "ci trigger", .why = "Forgejo has no manual GitLab jobs" },
    .{ .path = "schedule create", .why = "Forgejo keeps schedules in workflow files" },
    .{ .path = "schedule update", .why = "Forgejo keeps schedules in workflow files" },
    .{ .path = "schedule run", .why = "Forgejo keeps schedules in workflow files" },
    .{ .path = "schedule delete", .why = "Forgejo keeps schedules in workflow files" },
};

const Filter = struct {
    ctx: *Ctx,
    inv: *const Invocation,
    after: ?i64,
    before: ?i64,
    pub fn keep(f: Filter, run: json.Value) !bool {
        if (!common.between(run, "updated", f.after, f.before)) return false;
        if (f.inv.get("status")) |s| if (!eql(s, shapes.ciWord(shape.text(run, "status")))) return false;
        if (f.inv.get("source")) |s| if (!eql(s, shape.text(try shapes.build(f.ctx, &shapes.run_fields, run), "source"))) return false;
        if (f.inv.get("name")) |s| if (!eql(s, shape.text(run, "workflow_id"))) return false;
        if (f.inv.get("username")) |s| if (!std.ascii.eqlIgnoreCase(s, shape.text(run, "trigger_user.login"))) return false;
        return true;
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    _ = try common.choice(ctx, inv, "order", &.{"id"});
    _ = try common.choice(ctx, inv, "sort", &.{"desc"});
    var at = try common.place(ctx, inv, null);
    const path = try query(ctx, try at.path("/actions/runs", .{}), &.{ .{ "head_sha", inv.get("sha") }, .{ "ref", if (inv.get("ref")) |b| try branchRef(ctx, b) else null } });
    const filter: Filter = .{ .ctx = ctx, .inv = inv, .after = try common.Moment.flag(ctx, inv, "updated-after"), .before = try common.Moment.flag(ctx, inv, "updated-before") };
    const runs = try page.fetch(&at.client, path, "workflow_runs", filter);
    var out: json.Array = .init(ctx.alloc);
    for (runs) |r| {
        if (as_json) try out.append(try shapes.build(ctx, &shapes.run_fields, r)) else try printRun(ctx, r);
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn branchRef(ctx: *Ctx, b: []const u8) ![]const u8 {
    if (std.mem.startsWith(u8, b, "refs/")) return b;
    return std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{b});
}

fn pick(at: *Place, inv: *const Invocation, arg: ?[]const u8) !json.Value {
    const ctx = at.ctx;
    try common.exclusive(ctx, inv, &.{ "branch", "pipeline-id", "pipelineid", "merge-request" });
    if (arg != null and (inv.given("pipeline-id") or inv.given("pipelineid") or inv.given("branch"))) return common.usage(ctx, "select one pipeline", .{});
    if (inv.get("pipeline-id") orelse inv.get("pipelineid")) |id| return at.get("/actions/runs/{d}", .{try common.id(ctx, id, "pipeline ID")});
    const sha = if (inv.get("merge-request")) |n| shape.text(try at.get("/pulls/{d}", .{try common.id(ctx, n, "merge request")}), "head.sha") else null;
    const branch = if (sha == null) arg orelse inv.get("branch") orelse try git.currentBranch(ctx) orelse return common.usage(ctx, "pass --branch or a pipeline ID", .{}) else null;
    const path = try query(ctx, try at.path("/actions/runs", .{}), &.{ .{ "ref", if (branch) |b| try branchRef(ctx, b) else null }, .{ "head_sha", sha } });
    const runs = try at.client.listValues(path, 1, "workflow_runs");
    if (runs.len == 0) return ctx.fail("no matching pipeline", .{});
    return runs[0];
}

fn printRun(ctx: *Ctx, run: json.Value) !void {
    try ctx.out.print("#{d}\t{s}\t{s}\t{s}\t{s}\n", .{ shape.int(run, "id"), shapes.ciWord(shape.text(run, "status")), try common.clean(ctx, shape.text(run, "prettyref")), try common.clean(ctx, shape.text(run, "workflow_id")), try common.clean(ctx, shape.text(run, "html_url")) });
}

fn jobs(at: *Place, run: json.Value) ![]const json.Value {
    const v = try at.get("/actions/runs/{d}/jobs", .{shape.int(run, "id")});
    if (v != .array) return at.ctx.fail("expected a list of jobs", .{});
    return v.array.items;
}

fn details(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    if (as_json and (inv.on("compact") or inv.on("wait") or inv.on("live"))) return common.usage(ctx, "--output json cannot be combined with --compact, --wait or --live", .{});
    const selected = if (eql(inv.path(), "ci status")) inv.arg(0) else null;
    const url = if (selected) |s| s[0 .. std.mem.indexOfAny(u8, s, "?#") orelse s.len] else "";
    const split = if (selected != null) (std.mem.lastIndexOf(u8, url, "/actions/runs/") orelse std.mem.lastIndexOf(u8, url, "/-/pipelines/") orelse return common.usage(ctx, "pass a pipeline URL or use --pipeline-id", .{})) else null;
    if (selected != null and (inv.given("pipeline-id") or inv.given("branch"))) return common.usage(ctx, "select one pipeline", .{});
    var at = try common.place(ctx, inv, if (split) |i| url[0..i] else null);
    const run = if (split != null) try at.get("/actions/runs/{d}", .{try common.id(ctx, url[std.mem.lastIndexOfScalar(u8, url, '/').? + 1 ..], "pipeline ID")}) else try pick(&at, inv, inv.arg(0));
    if (inv.on("web")) {
        try ctx.openBrowser(shape.text(run, "html_url"));
        return 0;
    }
    if (inv.on("live") or inv.on("wait")) return common.smith(ctx, &.{ "run", "watch", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(run, "id")}), "--exit-status", "-R", try at.spec() });
    var out = try shapes.build(ctx, &shapes.run_fields, run);
    if (!as_json) try printRun(ctx, run);
    if (!inv.on("compact")) {
        var items: json.Array = .init(ctx.alloc);
        for (try jobs(&at, run)) |j| {
            const status = shapes.ciWord(shape.text(j, "status"));
            if (inv.get("status")) |s| if (!eql(status, s)) continue;
            const item = if (inv.on("with-job-details")) try at.get("/actions/jobs/{d}", .{shape.int(j, "id")}) else j;
            if (as_json) try items.append(try shapes.build(ctx, &shapes.job_fields, item)) else try ctx.out.print("{s}\t{d}\t{s}\n", .{ status, shape.int(item, "id"), try common.clean(ctx, shape.text(item, "name")) });
        }
        try shapes.put(ctx, &out, "jobs", json.Value{ .array = items });
    }
    if (as_json) return common.printJson(ctx, out);
    return 0;
}

fn job(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const selector = inv.arg(0) orelse return common.usage(ctx, "pass a job ID or name", .{});
    var id = std.fmt.parseInt(u63, selector, 10) catch 0;
    if (id == 0 or inv.given("branch") or inv.given("pipeline-id")) {
        const run = try pick(&at, inv, null);
        var found: ?i64 = null;
        for (try jobs(&at, run)) |j| {
            if (if (id > 0) shape.int(j, "id") != id else !eql(selector, shape.text(j, "name"))) continue;
            if (found != null) return ctx.fail("more than one job named {s}, pass its ID", .{selector});
            found = shape.int(j, "id");
        }
        id = std.math.cast(u63, found orelse return ctx.fail("no job {s} in the pipeline", .{selector})) orelse return ctx.fail("invalid job ID", .{});
    }
    if (eql(inv.path(), "ci retry")) {
        _ = try at.client.call(.POST, try at.path("/actions/jobs/{d}/rerun", .{id}), .{});
    } else {
        const response = try at.client.call(.GET, try at.path("/actions/jobs/{d}/logs", .{id}), .{ .accept = "text/plain" });
        try ctx.out.writeAll(if (ctx.stdout_tty) try @import("../term.zig").clean(ctx.alloc, response.body, true) else response.body);
    }
    return 0;
}

fn filteredDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.arg(0) != null) return common.usage(ctx, "choose pipeline IDs or filters, not both", .{});
    if (inv.given("status")) _ = try common.choice(ctx, inv, "status", &.{ "running", "pending", "success", "failed", "canceled", "skipped", "created" });
    if (inv.given("source")) _ = try common.choice(ctx, inv, "source", &.{ "push", "merge_request_event", "schedule", "web" });
    const before = if (inv.get("older-than")) |age| blk: {
        const seconds = @import("../tracking.zig").spent(age) orelse return common.usage(ctx, "supply a positive duration such as 24h", .{});
        break :blk ctx.now - seconds;
    } else null;
    var page = try common.Page.init(ctx, inv);
    if (!inv.given("per-page")) page.per = 20;
    var at = try common.place(ctx, inv, null);
    const filter: Filter = .{ .ctx = ctx, .inv = inv, .after = null, .before = before };
    const path = try at.path("/actions/runs", .{});
    const runs = if (inv.on("paginate")) blk: {
        const all = try at.client.listMatching(path, std.math.maxInt(u32), "workflow_runs", filter);
        break :blk all[@min(all.len, @as(usize, page.per) * (page.number - 1))..];
    } else try page.fetch(&at.client, path, "workflow_runs", filter);
    for (runs) |run| {
        if (shape.int(run, "id") <= 0 or !surface.contains(&.{ "running", "waiting", "success", "failure", "cancelled", "skipped", "blocked" }, shape.text(run, "status")))
            return ctx.fail("unexpected pipeline data; no pipelines deleted", .{});
    }
    for (runs) |run| {
        const id = shape.int(run, "id");
        try at.delete("/actions/runs/{d}", .{id});
        try ctx.out.print("Deleted #{d}\n", .{id});
    }
    return 0;
}

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.given("status") or inv.given("source") or inv.given("older-than")) return filteredDelete(ctx, inv);
    if (inv.given("page") or inv.given("per-page") or inv.given("paginate")) return common.usage(ctx, "pagination requires a pipeline filter", .{});
    const args = try common.several(ctx, inv.positionals);
    if (args.len == 0) return common.usage(ctx, "supply a pipeline ID", .{});
    const ids = try ctx.alloc.alloc(i64, args.len);
    for (args, ids) |arg, *id| id.* = try common.id(ctx, arg, "pipeline ID");
    var at = try common.place(ctx, inv, null);
    for (ids) |id| {
        if (eql(inv.path(), "ci delete")) try at.delete("/actions/runs/{d}", .{id}) else _ = try at.client.call(.POST, try at.path("/actions/runs/{d}/cancel", .{id}), .{});
        try ctx.out.print("{s} #{d}\n", .{ if (eql(inv.path(), "ci delete")) "Deleted" else "Canceled", id });
    }
    return 0;
}

fn dispatch(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    if (inv.on("web")) {
        try common.only(ctx, inv, &.{ "repo", "web" });
        try ctx.openBrowser(try at.repo.webUrl(ctx.alloc, "/actions", .{}));
        return 0;
    }
    const ref = inv.get("branch") orelse (if (!inv.given("repo")) try git.currentBranch(ctx) else null) orelse shape.text(try at.get("", .{}), "default_branch");
    if (ref.len == 0) return common.usage(ctx, "supply a nonempty --branch", .{});
    var selected: ?actions.Workflow = null;
    var specs: []const actions.Input = &.{};
    for (try actions.workflows(&at.client, at.repo, ref)) |workflow| {
        const inputs = try actions.dispatchInputs(ctx, workflow) orelse continue;
        if (selected != null) return ctx.fail("multiple workflows accept dispatches; select one with smith --mode gh workflow run FILE", .{});
        selected = workflow;
        specs = inputs;
    }
    const workflow = selected orelse return ctx.fail("no workflow on {s} accepts workflow_dispatch", .{ref});
    var values: json.ObjectMap = .empty;
    for (inv.names, inv.values) |flag, pair| {
        if (!eql(flag, "input")) continue;
        const split = std.mem.indexOfScalar(u8, pair, ':') orelse return common.usage(ctx, "use --input name:value", .{});
        const key = pair[0..split];
        var value = pair[split + 1 ..];
        for (specs) |spec| {
            if (!eql(key, spec.name)) continue;
            inline for (.{ "int(", "float(", "string(", "bool(", "array(" }) |prefix| {
                if (std.mem.startsWith(u8, value, prefix) and std.mem.endsWith(u8, value, ")")) {
                    if (eql(prefix, "array(")) return common.usage(ctx, "Forgejo Actions inputs cannot be arrays", .{});
                    value = value[prefix.len .. value.len - 1];
                    break;
                }
            }
            if (eql(spec.type, "choice") and !surface.contains(spec.options, value)) return common.usage(ctx, "invalid choice for {s}", .{key});
            if (eql(spec.type, "boolean") and !eql(value, "true") and !eql(value, "false")) return common.usage(ctx, "{s} requires true or false", .{key});
            if (eql(spec.type, "number")) _ = std.fmt.parseFloat(f64, value) catch return common.usage(ctx, "{s} requires a number", .{key});
            try values.put(ctx.alloc, key, .{ .string = value });
            break;
        } else return common.usage(ctx, "unknown workflow input {s}", .{key});
    }
    for (specs) |spec| {
        if (spec.required and spec.default.len == 0 and (values.get(spec.name) == null or values.get(spec.name).?.string.len == 0)) return common.usage(ctx, "supply --input {s}:value", .{spec.name});
    }
    const response = try at.send(.POST, "/actions/workflows/{s}/dispatches", .{try api.escape(ctx.alloc, workflow.file)}, .{ .ref = ref, .inputs = json.Value{ .object = values }, .return_run_info = true });
    try ctx.out.print("Dispatched {s} on {s}\n", .{ try common.clean(ctx, workflow.file), try common.clean(ctx, ref) });
    if (shape.text(response, "html_url").len != 0) try ctx.out.print("{s}\n", .{try common.clean(ctx, shape.text(response, "html_url"))});
    return 0;
}

fn artifact(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const ref = try branchRef(ctx, inv.arg(0).?);
    const name = inv.arg(1).?;
    const path = try query(ctx, try at.path("/actions/runs", .{}), &.{ .{ "ref", ref }, .{ "status", "success" } });
    const runs = try at.client.listValues(path, 1, "workflow_runs");
    if (runs.len == 0 or !eql(shape.text(runs[0], "status"), "success")) return ctx.fail("no successful run on {s}", .{ref});
    const id = shape.int(runs[0], "id");
    const tasks = try jobs(&at, runs[0]);
    if (tasks.len != 1) return ctx.fail("Forgejo cannot separate artifacts by job in run {d}; use smith --mode gh run download {d}", .{ id, id });
    if (!eql(shape.text(tasks[0], "name"), name)) return ctx.fail("run {d} has no job named {s}", .{ id, name });
    const response = try at.get("/actions/runs/{d}/artifacts", .{id});
    const items = if (response == .array) response.array.items else shape.elements(response, "artifacts");
    const dir = try @import("../shim/gt_common.zig").inCwd(ctx, inv.get("path") orelse ".");
    const cwd = std.Io.Dir.cwd();
    var count: usize = 0;
    for (items) |item| {
        if (shape.on(item, "expired")) continue;
        const artifact_id = shape.int(item, "id");
        if (artifact_id <= 0 or (shape.int(item, "run_id") != 0 and shape.int(item, "run_id") != id)) return ctx.fail("invalid artifact in run {d}", .{id});
        try cwd.createDirPath(ctx.io, dir);
        const tmp = try std.fs.path.join(ctx.alloc, &.{ dir, try ctx.nonce() });
        _ = try at.client.download(try at.path("/actions/artifacts/{d}/zip", .{artifact_id}), tmp, false);
        defer cwd.deleteFile(ctx.io, tmp) catch {};
        var files: std.ArrayList([]const u8) = .empty;
        try @import("../unpack.zig").unpackListing(ctx, tmp, dir, .refuse, if (inv.on("list-paths")) &files else null);
        for (files.items) |file| try ctx.out.print("{s}\n", .{try common.clean(ctx, file)});
        count += 1;
    }
    if (count == 0) return ctx.fail("no unexpired artifacts in run {d}", .{id});
    return 0;
}
