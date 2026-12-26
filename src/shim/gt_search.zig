const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const act = @import("gt_actions.zig");
const pulls = @import("gt_pull_common.zig");
const repo = @import("../repo.zig");
const meta = @import("gt_metadata.zig");
const same = std.ascii.eqlIgnoreCase;
const flags = common.in_repo ++ [_][]const u8{ "assignee", "author", "label", "mentions", "milestone", "owner", "since", "state", "team", "until" };
pub const answers = [_]Tool.Answer{
    .{ .path = "search issue", .takes = &(flags ++ [_][]const u8{"include-prs"}), .run = search },
    .{ .path = "search pr", .takes = &(flags ++ [_][]const u8{ "merged", "review-requested", "reviewed" }), .run = search },
    .{ .path = "status", .takes = &(common.write_flags ++ [_][]const u8{ "exclude", "limit", "org", "runs" }), .run = status },
    .{ .path = "pr status", .takes = &(common.write_flags ++ [_][]const u8{"limit"}), .run = status },
};

const fields = shape.sorted(&.{
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "body" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "number", .as = .int },
    .{ .name = "repository", .from = "repository.full_name" },
    .{ .name = "state", .as = .{ .with = shapes.issueState } },
    .{ .name = "title" },
    .{ .name = "type", .as = .{ .with = shapes.kindOf } },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
});
const pull_fields = shape.sorted(&.{
    .{ .name = "assigned", .as = .{ .many = fields } },
    .{ .name = "authored", .as = .{ .many = fields } },
    .{ .name = "current_branch", .as = .{ .one = shapes.pull_fields } },
    .{ .name = "review_requested", .as = .{ .many = fields } },
});
const summary = shape.sorted(&.{
    .{ .name = "assigned_issues", .as = .{ .many = fields } },
    .{ .name = "failing_runs", .as = .{ .many = act.run_fields } },
    .{ .name = "host" },
    .{ .name = "mentions", .as = .{ .many = fields } },
    .{ .name = "pull_requests", .as = .{ .one = pull_fields } },
    .{ .name = "repository" },
    .{ .name = "runs_included", .as = .boolean },
    .{ .name = "runs_repository" },
    .{ .name = "user" },
});
comptime {
    code.covers("search issue", fields);
    code.covers("search pr", fields);
    code.covers("pr status", pull_fields);
    code.covers("status", summary);
}

const Filter = struct {
    author: ?[]const u8 = null,
    merged: ?bool = null,
    exclude: []const []const u8 = &.{},
    owner: ?[]const u8 = null,
    scope: ?[]const u8 = null,

    fn includes(f: Filter, name: []const u8) bool {
        if (f.scope) |r| if (!same(name, r)) return false;
        if (f.owner) |owner| if (!same(name[0 .. std.mem.indexOfScalar(u8, name, '/') orelse name.len], owner)) return false;
        for (f.exclude) |s| if (same(name, s)) return false;
        return true;
    }

    pub fn keep(f: Filter, v: json.Value) !bool {
        if (f.author) |user| if (!same(user, shape.text(v, "user.login"))) return false;
        if (f.merged) |want| if (shape.at(v, "pull_request") != .object or shape.on(v, "pull_request.merged") != want) return false;
        return f.includes(shape.text(v, "repository.full_name"));
    }
};

const Source = struct {
    ctx: *Ctx,
    client: api.Client,
    selected: ?repo.Repo = null,
    name: []const u8 = "",
    path: []const u8 = "/repos/issues/search",

    fn open(ctx: *Ctx, inv: *const Invocation) !Source {
        if (inv.given("repo") or inv.given("remote") or ctx.getenv("GITEA_CLI_REPO") != null) {
            const t = try target.repository(ctx, inv, null);
            return .{ .ctx = ctx, .client = t.client, .selected = t.repo, .path = try t.repo.path(ctx.alloc, "/issues", .{}), .name = try t.repo.fullName(ctx.alloc) };
        }
        return .{ .ctx = ctx, .client = try target.server(ctx, inv) };
    }

    fn fill(s: *Source, items: []json.Value) !void {
        if (s.selected == null) return;
        for (items) |*item| {
            if (item.* != .object or shape.text(item.*, "repository.full_name").len > 0) continue;
            var obj: json.ObjectMap = .empty;
            try obj.put(s.ctx.alloc, "full_name", shapes.string(s.name));
            try item.object.put(s.ctx.alloc, "repository", .{ .object = obj });
        }
    }

    fn section(s: *Source, filter: Filter, user: []const u8, limit: u32, kind: []const u8, flag: []const u8) !json.Value {
        const ctx = s.ctx;
        var a: json.Array = .init(ctx.alloc);
        if (s.selected != null and !filter.includes(s.name)) return .{ .array = a };
        const local = s.selected != null and !eql(u8, flag, "review_requested");
        var q = try common.Query.init(ctx, "{s}?state=open&type={s}", .{ if (local) s.path else "/repos/issues/search", kind });
        if (local) {
            try q.add(if (eql(u8, flag, "assigned")) "assigned_by" else if (eql(u8, flag, "created")) "created_by" else "mentioned_by", user);
        } else {
            try q.add(flag, "true");
            try q.add("owner", if (s.selected) |r| r.owner else filter.owner);
        }
        const items = try s.client.listMatching(q.path.items, limit, null, if (local) Filter{} else filter);
        try s.fill(items);
        try a.appendSlice(items);
        return .{ .array = a };
    }
};

fn search(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const owner = try code.notBlank(ctx, inv, "owner");
    const team = try code.notBlank(ctx, inv, "team");
    if (team != null and owner == null) return common.usage(ctx, "--team requires --owner", .{});
    const range = try common.range(ctx, inv);
    var state = try common.choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    if (inv.given("merged")) {
        if (!inv.given("state")) state = "all";
        if (inv.on("merged")) {
            if (eql(u8, state, "open")) return common.usage(ctx, "--merged conflicts with --state open", .{});
            state = "closed";
        }
    }
    const labels = try code.separated(ctx, inv, "label");
    const milestones = try code.separated(ctx, inv, "milestone");
    const local = inv.given("repo") or inv.given("remote") or ctx.getenv("GITEA_CLI_REPO") != null;
    if (local and (team != null or inv.on("reviewed") or inv.on("review-requested"))) return common.usage(ctx, "team and review filters require instance-wide search", .{});
    if (!local and labels.len > 1) return common.usage(ctx, "multiple labels require a repository", .{});
    var s = try Source.open(ctx, inv);
    if (s.selected) |r| {
        if (owner) |o| if (!same(o, r.owner)) return common.usage(ctx, "--owner conflicts with the repository", .{});
        if (labels.len > 0) {
            const all = try s.client.listValues(try r.path(ctx.alloc, "/labels", .{}), pulls.everything, null);
            for (labels) |label| {
                for (all) |item| {
                    if (eql(u8, shape.text(item, "name"), label)) break;
                } else return ctx.fail("unknown repository label {s}", .{label});
            }
        }
        if (milestones.len > 0) {
            var t = target.Place{ .client = s.client, .repo = r };
            const known = try meta.milestones(ctx, &t);
            for (milestones) |m| _ = try meta.find(ctx, known, "milestone", "title", m, true);
        }
    }
    var q = try common.Query.init(ctx, "{s}", .{s.path});
    try q.add("state", state);
    if (!inv.on("include-prs")) try q.add("type", if (eql(u8, inv.path(), "search pr")) "pulls" else "issues");
    if (inv.positionals.len > 0) try q.add("q", try std.mem.join(ctx.alloc, " ", inv.positionals));
    if (labels.len > 0) try q.add("labels", try std.mem.join(ctx.alloc, ",", labels));
    if (milestones.len > 0) try q.add("milestones", try std.mem.join(ctx.alloc, ",", milestones));
    try q.add("since", range.since);
    try q.add("before", range.until);
    if (!local) try q.add("owner", owner);
    try q.add("team", team);
    const author = try common.person(ctx, &s.client, try code.notBlank(ctx, inv, "author"));
    if (local) try q.add("created_by", author);
    for ([_][3][]const u8{ .{ "assignee", "assigned_by", "assigned" }, .{ "mentions", "mentioned_by", "mentioned" } }) |v| {
        const person = try common.person(ctx, &s.client, inv.get(v[0])) orelse continue;
        if (local) try q.add(v[1], person) else {
            if (!same(person, try target.me(ctx, &s.client))) return common.usage(ctx, "--{s} for another user requires a repository", .{v[0]});
            try q.add(v[2], "true");
        }
    }
    if (inv.on("review-requested")) try q.add("review_requested", "true");
    if (inv.on("reviewed")) try q.add("reviewed", "true");
    const f = Filter{ .author = if (local) null else author, .merged = code.switched(inv, "merged") };
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&s.client, q.path.items, f));
    try s.fill(items);
    return p.list(items, fields, &.{ "repository", "number", "state", "title", "updated_at" });
}

fn recent(_: void, a: json.Value, b: json.Value) bool {
    return std.mem.lessThan(u8, shape.text(b, "updated_at"), shape.text(a, "updated_at"));
}

fn branch(ctx: *Ctx, inv: *const Invocation, client: *const api.Client) !json.Value {
    if (inv.given("repo") or try @import("../git.zig").currentBranch(ctx) == null) return .null;
    var quiet: std.Io.Writer.Discarding = .init(&.{});
    const saved = ctx.err;
    ctx.err = &quiet.writer;
    defer ctx.err = saved;
    const place = target.repository(ctx, inv, null) catch return .null;
    if (!same(place.client.host.name, client.host.name) or !same(place.client.host.scheme, client.host.scheme)) return .null;
    var s = pulls.select(ctx, inv, null, true) catch return .null;
    if (!same(s.place.client.host.name, client.host.name) or !same(s.place.client.host.scheme, client.host.scheme)) return .null;
    var item = pulls.view(ctx, &s.place, s.number) catch return .null;
    pulls.withReviews(ctx, &s.place, &item, s.number) catch {};
    return item;
}

fn failures(ctx: *Ctx, inv: *const Invocation, s: *Source, f: Filter, p: *const common.Printer, result: *json.ObjectMap) !void {
    if (inv.given("runs") and !inv.on("runs")) return;
    var t = if (s.selected) |r| target.Place{ .client = s.client, .repo = r } else blk: {
        const spec = try target.current(ctx, inv) orelse return;
        const place = target.repository(ctx, inv, spec) catch return;
        if (!same(place.client.host.name, s.client.host.name)) return;
        break :blk place;
    };
    const name = try t.repo.fullName(ctx.alloc);
    if (!f.includes(name)) return;
    const path = try t.repo.path(ctx.alloc, "", .{});
    const response = try t.client.raw(.GET, path, .{});
    if (!response.ok()) {
        if (s.selected == null and (response.status == 403 or response.status == 404)) return;
        return t.client.failStatus(.GET, path, response);
    }
    const info = try t.client.parseValue(response.body);
    if (!shape.on(info, "has_actions")) return;
    try result.put(ctx.alloc, "runs_repository", shapes.string(name));
    try result.put(ctx.alloc, "runs_included", .{ .bool = true });
    if (p.out != null and !p.wants("failing_runs")) return;
    var reader = act.Reader.init(ctx, &t);
    var a: json.Array = .init(ctx.alloc);
    const runs = try t.client.listValues(try reader.path("/runs?status=failure", .{}), p.limit, "workflow_runs");
    for (runs) |item| {
        var obj = try reader.run(item);
        if (p.out != null) {
            try obj.put(ctx.alloc, "workflow", shapes.string(try reader.workflowName(shape.text(item, "workflow_id"))));
            const id = std.math.cast(u63, shape.int(item, "id")) orelse return ctx.fail("invalid run ID", .{});
            if (id == 0) return ctx.fail("missing run ID", .{});
            try obj.put(ctx.alloc, "attempt", .{ .integer = act.latest(try reader.rawJobs(id)) });
        }
        try a.append(.{ .object = obj });
    }
    try result.put(ctx.alloc, "failing_runs", .{ .array = a });
}

fn status(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (p.limit > 100) return common.usage(ctx, "--limit cannot exceed 100", .{});
    const org = try code.notBlank(ctx, inv, "org");
    const exclude = try code.separated(ctx, inv, "exclude");
    for (exclude) |name| {
        const spec = repo.parseSpec(name) orelse return common.usage(ctx, "--exclude needs owner/repo", .{});
        if (spec.host != null) return common.usage(ctx, "--exclude needs owner/repo", .{});
    }
    var s = try Source.open(ctx, inv);
    const user = try target.me(ctx, &s.client);
    const f = Filter{ .owner = org, .exclude = exclude, .scope = if (s.selected != null) s.name else null };
    const only = eql(u8, inv.path(), "pr status");
    var prs: json.ObjectMap = .empty;
    try prs.put(ctx.alloc, "assigned", try s.section(f, user, p.limit, "pulls", "assigned"));
    try prs.put(ctx.alloc, "authored", try s.section(f, user, p.limit, "pulls", "created"));
    try prs.put(ctx.alloc, "review_requested", try s.section(f, user, p.limit, "pulls", "review_requested"));
    if (only) {
        try prs.put(ctx.alloc, "current_branch", try branch(ctx, inv, &s.client));
        return p.one(.{ .object = prs }, pull_fields);
    }
    var result: json.ObjectMap = .empty;
    try result.put(ctx.alloc, "host", shapes.string(try s.client.host.webBase(ctx.alloc)));
    try result.put(ctx.alloc, "user", shapes.string(user));
    try result.put(ctx.alloc, "repository", shapes.string(s.name));
    try result.put(ctx.alloc, "pull_requests", .{ .object = prs });
    try result.put(ctx.alloc, "assigned_issues", try s.section(f, user, p.limit, "issues", "assigned"));
    var mentions = try s.section(f, user, p.limit, "issues", "mentioned");
    const more = try s.section(f, user, p.limit, "pulls", "mentioned");
    try mentions.array.appendSlice(more.array.items);
    std.mem.sort(json.Value, mentions.array.items, {}, recent);
    mentions.array.items.len = @min(p.limit, mentions.array.items.len);
    try result.put(ctx.alloc, "mentions", mentions);
    if (p.out == null or p.wants("runs_included") or p.wants("runs_repository") or p.wants("failing_runs")) try failures(ctx, inv, &s, f, &p, &result);
    if (p.out == null) _ = try p.one(.{ .object = prs }, pull_fields);
    return p.one(.{ .object = result }, summary);
}
