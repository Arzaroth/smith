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

const git = @import("../git.zig");
const query = @import("../cmd/common.zig").query;
const select_flags = [_][]const u8{ "repo", "branch", "pipeline-id" };

pub const answers = [_]Tool.Answer{
    .{ .path = "ci list", .takes = &(common.list_flags ++ [_][]const u8{ "ref", "sha", "name", "source", "status", "username", "updated-after", "updated-before", "order", "sort" }), .run = list },
    .{ .path = "ci get", .takes = &(select_flags ++ common.out_flags ++ [_][]const u8{ "merge-request", "status", "with-job-details" }), .run = details },
    .{ .path = "ci status", .takes = &(select_flags ++ common.out_flags ++ [_][]const u8{ "wait", "live", "compact" }), .run = details },
    .{ .path = "ci view", .takes = &.{ "repo", "branch", "pipelineid", "web" }, .run = details },
    .{ .path = "ci trace", .takes = &select_flags, .run = job },
    .{ .path = "ci retry", .takes = &select_flags, .run = job },
    .{ .path = "ci cancel pipeline", .takes = &.{"repo"}, .run = change },
    .{ .path = "ci delete", .takes = &.{"repo"}, .run = change },
};

pub const refusals = [_]Tool.Refusal{
    .{ .path = "ci cancel job", .why = "Forgejo cancels whole runs. Use smith --mode glab ci cancel pipeline" },
    .{ .path = "ci config", .why = "Forgejo uses Actions workflows" },
    .{ .path = "ci lint", .why = "Forgejo cannot lint GitLab CI files" },
    .{ .path = "ci run", .why = "Forgejo needs a named workflow. Use smith --mode gh workflow run" },
    .{ .path = "ci run-trig", .why = "Forgejo has no GitLab pipeline trigger tokens" },
    .{ .path = "ci trigger", .why = "Forgejo has no manual GitLab jobs" },
    .{ .path = "job artifact", .why = "Forgejo addresses artifacts by run. Use smith --mode gh run download" },
    .{ .path = "schedule", .why = "Forgejo keeps schedules in workflow files" },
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

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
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
