const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = Tool.Invocation;
const fmt = std.fmt.allocPrint;
const eql = common.eql;
const term = @import("../term.zig");

pub const answers = [_]Tool.Answer{
    .{ .path = "repo contributors", .takes = &(common.list_flags ++ [_][]const u8{ "order", "sort" }), .run = contributors },
    .{ .path = "timelog list", .takes = &(common.read_flags ++ [_][]const u8{ "group", "user", "start-date", "end-date" }), .run = timelog },
    .{ .path = "todo list", .takes = &(common.out_flags ++ common.page_flags ++ [_][]const u8{ "state", "type" }), .run = todos },
    .{ .path = "todo done", .takes = &.{"all"}, .run = done },
};

const Author = struct {
    name: []const u8,
    email: []const u8,
    commits: i64 = 0,
};

const Order = struct {
    field: []const u8,
    ascending: bool,
    fn less(o: Order, a: Author, b: Author) bool {
        const cmp = if (eql(o.field, "commits")) std.math.order(a.commits, b.commits) else if (eql(o.field, "email")) std.mem.order(u8, a.email, b.email) else std.mem.order(u8, a.name, b.name);
        return cmp == (if (o.ascending) std.math.Order.lt else std.math.Order.gt);
    }
};

fn contributors(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    const order: Order = .{
        .field = try common.choice(ctx, inv, "order", &.{ "commits", "name", "email" }),
        .ascending = eql(try common.choice(ctx, inv, "sort", &.{ "desc", "asc" }), "asc"),
    };
    var at = try common.place(ctx, inv, null);
    var authors: std.StringArrayHashMapUnmanaged(Author) = .empty;
    const path = try at.path("/commits?stat=false&verification=false&files=false", .{});
    for (try at.client.listValues(path, std.math.maxInt(u32), null)) |v| {
        const name = shape.text(v, "commit.author.name");
        const email = shape.text(v, "commit.author.email");
        const key = if (email.len != 0) email else name;
        if (key.len == 0) continue;
        const entry = try authors.getOrPut(ctx.alloc, key);
        if (!entry.found_existing) entry.value_ptr.* = .{ .name = name, .email = email };
        entry.value_ptr.commits += 1;
    }
    const items = authors.values();
    std.mem.sort(Author, items, order, Order.less);
    const start = @min(items.len, @as(usize, page.per) * (page.number - 1));
    const selected = items[start..@min(items.len, start + page.per)];
    if (as_json) {
        var out: json.Array = .init(ctx.alloc);
        for (selected) |author| {
            var obj: json.Value = .{ .object = .empty };
            try shapes.put(ctx, &obj, "name", author.name);
            try shapes.put(ctx, &obj, "email", author.email);
            try shapes.put(ctx, &obj, "commits", author.commits);
            try out.append(obj);
        }
        return common.printJson(ctx, .{ .array = out });
    }
    for (selected) |a| try ctx.out.print("{s}\t{s}\t{d}\n", .{ try common.clean(ctx, a.name), try common.clean(ctx, a.email), a.commits });
    return 0;
}

const Log = struct {
    value: json.Value,
    project: []const u8,
    when: i64,

    fn newer(_: void, a: Log, b: Log) bool {
        return a.when > b.when;
    }

    fn render(l: Log, ctx: *Ctx) !json.Value {
        const issue = shape.at(l.value, "issue");
        const is_mr = shape.at(issue, "pull_request") == .object;
        var out = try shapes.build(ctx, &.{ .{ .name = "spentAt", .from = "created", .as = .time }, .{ .name = "timeSpent", .from = "time", .as = .int } }, l.value);
        try shapes.put(ctx, &out, "summary", "");
        try shapes.put(ctx, &out, "user", try shapes.build(ctx, &.{.{ .name = "username", .from = "user_name" }}, l.value));
        var project: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &project, "fullPath", l.project);
        try shapes.put(ctx, &out, "project", project);
        var target: json.Value = .null;
        if (issue == .object) {
            target = try shapes.build(ctx, &.{ .{ .name = "title" }, .{ .name = "webUrl", .from = "html_url" } }, issue);
            try shapes.put(ctx, &target, "iid", try fmt(ctx.alloc, "{d}", .{shape.int(issue, "number")}));
        }
        try shapes.put(ctx, &out, "issue", if (is_mr) json.Value.null else target);
        try shapes.put(ctx, &out, "mergeRequest", if (is_mr) target else json.Value.null);
        return out;
    }
};

const Range = struct {
    start: ?i64,
    end: ?i64,
    user: ?[]const u8,

    fn collect(r: Range, client: *api.Client, project: []const u8, logs: *std.ArrayList(Log)) !void {
        const ctx = client.ctx;
        const path = try fmt(ctx.alloc, "/repos/{s}/times", .{project});
        for (try client.listValues(path, std.math.maxInt(u32), null)) |v| {
            if (r.user) |name| if (!std.ascii.eqlIgnoreCase(shape.text(v, "user_name"), name)) continue;
            if (!common.between(v, "created", r.start, r.end)) continue;
            try logs.append(ctx.alloc, .{ .value = v, .project = project, .when = term.parseTime(shape.text(v, "created")) orelse 0 });
        }
    }
};

fn timelog(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "group", "repo" });
    const as_json = try common.wantsJson(ctx, inv);
    const start = try common.Moment.flag(ctx, inv, "start-date");
    var end = try common.Moment.flag(ctx, inv, "end-date");
    if (inv.get("end-date")) |raw| {
        if (raw.len == 10 and raw[4] == '-' and raw[7] == '-') end.? += 86399;
    }
    if (start != null and end != null and start.? > end.?) return common.usage(ctx, "--start-date must be on or before --end-date", .{});
    var logs: std.ArrayList(Log) = .empty;
    const group = inv.get("group");
    var at = if (group == null) try common.place(ctx, inv, null) else null;
    var host = if (group != null) try common.hostClient(ctx, null) else null;
    const client = if (at) |*p| &p.client else &host.?;
    const range: Range = .{
        .start = start,
        .end = end,
        .user = if (inv.get("user")) |name| try common.person(ctx, client, name) else null,
    };
    if (group) |org| {
        if (org.len == 0 or eql(org, ".") or eql(org, "..") or std.mem.indexOfAny(u8, org, "/\\") != null) return common.usage(ctx, "expected an organization name", .{});
        const path = try fmt(ctx.alloc, "/orgs/{s}/repos", .{try api.escape(ctx.alloc, org)});
        for (try client.listValues(path, std.math.maxInt(u32), null)) |repo| {
            if (!std.ascii.eqlIgnoreCase(org, shape.text(repo, "owner.login")) or !shape.on(repo, "has_issues")) continue;
            const project = try common.place(ctx, inv, shape.text(repo, "full_name"));
            try range.collect(client, try project.name(), &logs);
        }
    } else try range.collect(client, try at.?.name(), &logs);
    std.mem.sort(Log, logs.items, {}, Log.newer);
    var total: i128 = 0;
    var out: json.Array = .init(ctx.alloc);
    for (logs.items) |log| {
        if (as_json) {
            try out.append(try log.render(ctx));
            continue;
        }
        const v = log.value;
        const seconds = shape.int(v, "time");
        total += seconds;
        try ctx.out.print("{s}\t{s}\t{s}{c}{d}\t{s}\t{d}s\n", .{ try common.clean(ctx, shape.text(v, "created")), try common.clean(ctx, shape.text(v, "user_name")), try common.clean(ctx, log.project), @as(u8, if (shape.at(v, "issue.pull_request") == .object) '!' else '#'), shape.int(v, "issue.number"), try common.clean(ctx, shape.text(v, "issue.title")), seconds });
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    try ctx.out.print("Total: {d}h {d}m {d}s\n", .{ @divTrunc(total, 3600), @rem(@divTrunc(total, 60), 60), @rem(total, 60) });
    return 0;
}

fn targetType(v: json.Value) []const u8 {
    const kind = shape.text(v, "subject.type");
    return if (eql(kind, "Pull") or eql(kind, "PullRequest")) "MergeRequest" else kind;
}

const TodoFilter = struct {
    state: []const u8,
    kind: ?[]const u8,

    pub fn keep(f: TodoFilter, v: json.Value) !bool {
        if (f.kind) |kind| if (!eql(kind, targetType(v))) return false;
        return eql(f.state, "all") or shape.on(v, "unread") == eql(f.state, "pending");
    }
};

fn todos(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    const filter: TodoFilter = .{
        .state = try common.choice(ctx, inv, "state", &.{ "pending", "done", "all" }),
        .kind = if (inv.given("type")) try common.choice(ctx, inv, "type", &.{ "Issue", "MergeRequest" }) else null,
    };
    var client = try common.hostClient(ctx, null);
    const items = try page.fetch(&client, "/notifications?all=true", null, filter);
    var out: json.Array = .init(ctx.alloc);
    for (items) |v| {
        const state = if (shape.on(v, "unread")) @as([]const u8, "pending") else "done";
        if (as_json) {
            var obj = try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "body", .from = "subject.title" }, .{ .name = "target_url", .from = "subject.html_url" }, .{ .name = "updated_at", .as = .time } }, v);
            try shapes.put(ctx, &obj, "target_type", targetType(v));
            try shapes.put(ctx, &obj, "state", state);
            try shapes.put(ctx, &obj, "project", try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "name" }, .{ .name = "path_with_namespace", .from = "full_name" } }, shape.at(v, "repository")));
            try out.append(obj);
        } else try ctx.out.print("{d}\t{s}\t{s}\t{s}\t{s}\n", .{ shape.int(v, "id"), state, try common.clean(ctx, shape.text(v, "repository.full_name")), try common.clean(ctx, targetType(v)), try common.clean(ctx, shape.text(v, "subject.title")) });
    }
    if (as_json) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn done(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.on("all") == (inv.arg(0) != null)) return common.usage(ctx, "give one notification ID or --all", .{});
    var client = try common.hostClient(ctx, null);
    if (inv.on("all")) {
        _ = try client.call(.PUT, "/notifications?all=true&to-status=read", .{});
        try ctx.out.writeAll("Marked all notifications as read.\n");
    } else {
        const id = try common.id(ctx, inv.arg(0).?, "notification ID");
        _ = try client.call(.PATCH, try fmt(ctx.alloc, "/notifications/threads/{d}?to-status=read", .{id}), .{});
        try ctx.out.print("Marked notification {d} as read.\n", .{id});
    }
    return 0;
}
