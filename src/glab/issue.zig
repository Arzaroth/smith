const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const common = @import("common.zig");
const tracking = @import("../tracking.zig");
const note = @import("note.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const smith_common = @import("../cmd/common.zig");
const surface = @import("../shim/surface.zig");
const term = @import("../term.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;

pub const answers = [_]Tool.Answer{
    .{ .path = "work-items create", .takes = &(common.read_flags ++ [_][]const u8{ "attach", "type", "title", "description", "description-file" }), .run = create },
    .{ .path = "work-items delete", .takes = &common.read_flags, .run = delete },
    .{ .path = "work-items list", .takes = &(common.read_flags ++ [_][]const u8{ "after", "type", "per-page", "state", "created-after", "created-before", "updated-after", "updated-before", "closed-after", "closed-before", "due-after", "due-before" }), .run = workList },
    .{ .path = "work-items update", .takes = &(common.read_flags ++ [_][]const u8{ "attach", "title", "description", "description-file", "duedate", "assignee", "milestone" }), .run = update },
    .{ .path = "issue close", .takes = &.{"repo"}, .run = close },
    .{ .path = "issue create", .takes = &.{ "repo", "attach", "assignee", "description", "description-file", "due-date", "label", "linked-issues", "link-type", "template", "linked-mr", "milestone", "no-editor", "time-spent", "title", "web", "yes" }, .run = create },
    .{ .path = "issue delete", .takes = &.{"repo"}, .run = delete },
    .{ .path = "issue list", .takes = &.{ "repo", "jq", "output", "output-format", "page", "per-page", "all", "assignee", "author", "closed", "created-after", "created-before", "in", "issue-type", "label", "milestone", "mine", "not-assignee", "not-author", "not-label", "opened", "order", "search", "sort", "updated-after", "updated-before" }, .run = list },
    .{ .path = "issue note", .takes = &.{ "repo", "attach", "message" }, .run = comment },
    .{ .path = "issue note update", .takes = &.{ "repo", "message" }, .run = updateNote },
    .{ .path = "issue reopen", .takes = &.{"repo"}, .run = reopen },
    .{ .path = "issue subscribe", .takes = &.{"repo"}, .run = subscribe },
    .{ .path = "issue unsubscribe", .takes = &.{"repo"}, .run = unsubscribe },
    .{ .path = "issue update", .takes = &.{ "repo", "attach", "assignee", "description", "description-file", "due-date", "label", "lock-discussion", "milestone", "spend", "title", "unassign", "unlabel", "unlock-discussion" }, .run = update },
    .{ .path = "issue view", .takes = &(common.list_flags ++ [_][]const u8{ "comments", "web" }), .run = view },
};

pub const refusals = [_]Tool.Refusal{
    .{ .path = "issue board", .why = "Forgejo has no API for project boards" },
    .{ .path = "incident", .why = "Forgejo has no incidents" },
    .{ .path = "iteration", .why = "Forgejo has no iterations" },
};

const Issue = struct {
    at: *Place,
    number: i64,
    value: json.Value,

    fn print(i: *const Issue) !void {
        try common.show(i.at.ctx, i.value, '#', try term.when(i.at.ctx, shape.text(i.value, "created_at")));
    }
};

fn find(ctx: *Ctx, inv: *const Invocation) !Issue {
    const arg = inv.arg(0).?;
    const ref = common.reference(arg, '#');
    const n = ref.number orelse return common.usage(ctx, "invalid issue \"{s}\": use N, #N or a URL", .{arg});
    const at = try ctx.alloc.create(Place);
    at.* = try common.place(ctx, inv, ref.repo);
    const v = try at.get("/issues/{d}", .{n});
    if (shape.at(v, "pull_request") == .object) return ctx.fail("#{d} is a merge request; use `smith --mode glab mr`", .{n});
    return .{ .at = at, .number = n, .value = v };
}

const Wanted = struct {
    assignees: []const []const u8,
    not_assignees: []const []const u8,
    author: ?[]const u8,
    not_authors: []const []const u8,
    labels: []const []const u8,
    not_labels: []const []const u8,
    milestone: ?[]const u8,
    search: ?[]const u8,
    in_title: bool,
    in_body: bool,
    created: [2]?i64,
    updated: [2]?i64,

    pub fn keep(w: Wanted, v: json.Value) !bool {
        if (shape.at(v, "pull_request") == .object) return false;
        const assignees = shape.elements(v, "assignees");
        const author = shape.text(v, "user.login");
        for (w.assignees) |a| if (!common.holds(assignees, "login", a)) return false;
        for (w.not_assignees) |a| if (common.holds(assignees, "login", a)) return false;
        if (w.author) |a| if (!std.ascii.eqlIgnoreCase(a, author)) return false;
        for (w.not_authors) |a| if (std.ascii.eqlIgnoreCase(a, author)) return false;
        return common.labelled(v, w.labels, w.not_labels) and common.inMilestone(v, w.milestone) and
            common.mentions(v, w.search, w.in_title, w.in_body) and
            common.between(v, "created_at", w.created[0], w.created[1]) and common.between(v, "updated_at", w.updated[0], w.updated[1]);
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const format = try common.choice(ctx, inv, "output-format", &.{ "details", "ids", "urls" });
    const page = try common.Page.init(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "all", "closed", "opened" });
    _ = try common.choice(ctx, inv, "issue-type", &.{"issue"});
    const order = try common.choice(ctx, inv, "order", &.{ "created_at", "updated_at", "due_date" });
    const up = std.mem.eql(u8, try common.choice(ctx, inv, "sort", &.{ "desc", "asc" }), "asc");
    const fields = try common.listed(ctx, inv, "in");
    for (fields) |f| if (!surface.contains(&.{ "title", "description" }, f)) return common.usage(ctx, "--in takes title and description, not \"{s}\"", .{f});
    const milestone = inv.get("milestone");
    try common.exclusive(ctx, inv, &.{ "mine", "assignee" });
    const state = if (inv.on("all")) "all" else if (inv.on("closed")) "closed" else "open";
    const sort = if (std.mem.eql(u8, order, "created_at"))
        (if (up) "oldest" else "latest")
    else if (std.mem.eql(u8, order, "updated_at"))
        (if (up) "leastupdate" else "recentupdate")
    else if (up) "nearduedate" else "farduedate";

    var at = try common.place(ctx, inv, null);
    const mrs = @import("mr.zig");
    const wanted: Wanted = .{
        .assignees = if (inv.on("mine")) try ctx.alloc.dupe([]const u8, &.{try common.me(ctx, &at.client)}) else try mrs.logins(ctx, &at, inv, "assignee"),
        .not_assignees = try mrs.logins(ctx, &at, inv, "not-assignee"),
        .author = if (inv.get("author")) |a| try common.person(ctx, &at.client, a) else null,
        .not_authors = try mrs.logins(ctx, &at, inv, "not-author"),
        .labels = try common.listed(ctx, inv, "label"),
        .not_labels = try common.listed(ctx, inv, "not-label"),
        .milestone = milestone,
        .search = inv.get("search"),
        .in_title = fields.len == 0 or surface.contains(fields, "title"),
        .in_body = fields.len == 0 or surface.contains(fields, "description"),
        .created = .{ try common.Moment.flag(ctx, inv, "created-after"), try common.Moment.flag(ctx, inv, "created-before") },
        .updated = .{ try common.Moment.flag(ctx, inv, "updated-after"), try common.Moment.flag(ctx, inv, "updated-before") },
    };
    const path = try smith_common.query(ctx, try at.path("/issues", .{}), &.{ .{ "type", "issues" }, .{ "state", state }, .{ "sort", sort } });
    const found = try page.fetch(&at.client, path, null, wanted);
    if (as_json) return common.printJson(ctx, try shapes.list(ctx, at.repo, found, shapes.issue));
    if (!std.mem.eql(u8, format, "details")) {
        for (found) |v| if (format[0] == 'i') try ctx.out.print("{d}\n", .{shape.int(v, "number")}) else try ctx.out.print("{s}\n", .{shape.text(v, "html_url")});
        return 0;
    }

    const filtered = for (inv.names) |n| {
        if (!surface.contains(&.{ "repo", "page", "per-page", "all", "closed", "opened", "order", "sort", "output", "output-format", "issue-type" }, n)) break true;
    } else false;
    try common.heading(ctx, found.len, "issue", if (state[0] == 'a') "" else state, try at.name(), filtered, page);
    var table: term.Table = .{};
    if (found.len > 0) try table.add(ctx.alloc, &.{ .{ .text = "ID" }, .{ .text = "Title" }, .{ .text = "Labels" }, .{ .text = "Created at" } });
    for (found) |v| {
        const labels = try common.joined(ctx, shape.elements(v, "labels"), "name");
        try table.add(ctx.alloc, &.{
            .{ .text = try std.fmt.allocPrint(ctx.alloc, "#{d}", .{shape.int(v, "number")}), .color = if (std.mem.eql(u8, shape.text(v, "state"), "open")) .green else .red },
            .{ .text = shape.text(v, "title") },
            .{ .text = if (labels.len > 0) try std.fmt.allocPrint(ctx.alloc, "({s})", .{labels}) else "", .color = .cyan },
            .{ .text = try term.when(ctx, shape.text(v, "created_at")), .color = .dim },
        });
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    const i = try find(ctx, inv);
    const v = i.value;
    if (inv.on("web")) {
        try ctx.openBrowser(shape.text(v, "html_url"));
        return 0;
    }
    const notes = if (inv.on("comments")) page.window(try note.comments(i.at, i.number)) else &.{};
    if (as_json) {
        var out = try shapes.issue(ctx, i.at.repo, v);
        if (inv.on("comments")) {
            var all: json.Array = .init(ctx.alloc);
            for (notes) |n| try all.append(try note.noteJson(ctx, n));
            try shapes.put(ctx, &out, "Notes", json.Value{ .array = all });
        }
        return common.printJson(ctx, out);
    }
    try common.line(ctx, "title", shape.text(v, "title"));
    try common.line(ctx, "state", shape.text(v, "state"));
    try common.line(ctx, "author", shape.text(v, "user.login"));
    try common.line(ctx, "labels", try common.joined(ctx, shape.elements(v, "labels"), "name"));
    try ctx.out.print("comments:\t{d}\n", .{shape.int(v, "comments")});
    try common.line(ctx, "assignees", try common.joined(ctx, shape.elements(v, "assignees"), "login"));
    if (shape.text(v, "milestone.title").len > 0) try common.line(ctx, "milestone", shape.text(v, "milestone.title"));
    try ctx.out.writeAll("--\n");
    try common.prose(ctx, shape.text(v, "body"));
    if (inv.on("comments")) {
        try ctx.out.writeByte('\n');
        if (notes.len == 0) try ctx.out.writeAll("There are no comments on this issue.\n");
        for (notes) |n| {
            try ctx.out.print("{s} commented {s}\n", .{ try common.clean(ctx, shape.text(n, "user.login")), try term.when(ctx, shape.text(n, "created_at")) });
            try common.prose(ctx, shape.text(n, "body"));
            try ctx.out.writeByte('\n');
        }
    }
    return 0;
}

fn issueType(ctx: *Ctx, inv: *const Invocation) !void {
    for (try common.listed(ctx, inv, "type")) |kind| {
        if (!std.ascii.eqlIgnoreCase(kind, "issue")) return common.usage(ctx, "Forgejo only supports work items of type issue", .{});
    }
}

fn workItem(ctx: *Ctx, v: json.Value) !json.Value {
    var item = try shapes.build(ctx, &.{ .{ .name = "title" }, .{ .name = "webUrl", .from = "html_url" } }, v);
    try shapes.put(ctx, &item, "iid", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(v, "number")}));
    try shapes.put(ctx, &item, "state", shapes.stateOf(v));
    try shapes.put(ctx, &item, "author", try shapes.build(ctx, &.{.{ .name = "username", .from = "user.login" }}, v));
    var kind: json.Value = .{ .object = .empty };
    try shapes.put(ctx, &kind, "name", "Issue");
    try shapes.put(ctx, &item, "workItemType", kind);
    return item;
}

const WorkFilter = struct {
    const dates = .{ .{ "created", "created_at" }, .{ "updated", "updated_at" }, .{ "closed", "closed_at" }, .{ "due", "due_date" } };
    ranges: [dates.len][2]?i64,

    pub fn keep(f: WorkFilter, v: json.Value) !bool {
        if (shape.at(v, "pull_request") == .object) return false;
        inline for (dates, 0..) |pair, i| {
            if (!common.between(v, pair[1], f.ranges[i][0], f.ranges[i][1])) return false;
        }
        return true;
    }
};

fn workList(ctx: *Ctx, inv: *const Invocation) !u8 {
    try issueType(ctx, inv);
    const as_json = try common.wantsJson(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "opened", "closed", "all" });
    const per = if (inv.given("per-page")) (try common.Page.init(ctx, inv)).per else 20;
    const offset = if (inv.get("after")) |value| std.fmt.parseInt(u31, value, 10) catch return common.usage(ctx, "invalid work item cursor", .{}) else 0;
    var filter: WorkFilter = undefined;
    inline for (WorkFilter.dates, 0..) |pair, i| {
        const before = try common.Moment.flag(ctx, inv, pair[0] ++ "-before");
        filter.ranges[i] = .{ try common.Moment.flag(ctx, inv, pair[0] ++ "-after"), if (before) |b| if (i == 3) b + 86399 else b else null };
    }
    var at = try common.place(ctx, inv, null);
    const path = try smith_common.query(ctx, try at.path("/issues", .{}), &.{ .{ "type", "issues" }, .{ "state", if (common.eql(state, "opened")) "open" else state }, .{ "sort", "latest" } });
    const end = offset + per;
    const found = try at.client.listMatching(path, end + 1, null, filter);
    var data: json.Array = .init(ctx.alloc);
    for (found[@min(offset, found.len)..@min(found.len, end)]) |v| {
        if (as_json) try data.append(try workItem(ctx, v)) else try ctx.out.print("#{d}\tIssue\t{s}\t{s}\n", .{ shape.int(v, "number"), shapes.stateOf(v), try common.clean(ctx, shape.text(v, "title")) });
    }
    if (!as_json) {
        if (found.len > end) try ctx.out.print("Next page: --after {d}\n", .{end});
        return 0;
    }
    var pagination: json.Value = .{ .object = .empty };
    try shapes.put(ctx, &pagination, "per_page", per);
    try shapes.put(ctx, &pagination, "has_next", found.len > end);
    if (found.len > end) try shapes.put(ctx, &pagination, "next_cursor", try std.fmt.allocPrint(ctx.alloc, "{d}", .{end}));
    var result: json.Value = .{ .object = .empty };
    try shapes.put(ctx, &result, "pagination", pagination);
    try shapes.put(ctx, &result, "data", json.Value{ .array = data });
    return common.printJson(ctx, result);
}

fn timeSpent(ctx: *Ctx, inv: *const Invocation) !?i64 {
    const duration = inv.get("time-spent") orelse inv.get("spend") orelse return null;
    return tracking.spent(duration) orelse common.usage(ctx, "expected a positive duration such as 1h30m", .{});
}

fn due(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    const text = inv.get("due-date") orelse inv.get("duedate") orelse return null;
    if (text.len == 0) return "";
    if (text.len != 10 or term.parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{text})) == null)
        return common.usage(ctx, "--due-date takes YYYY-MM-DD, not \"{s}\"", .{text});
    return try std.fmt.allocPrint(ctx.alloc, "{s}T23:59:59Z", .{text});
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    const as_json = try common.wantsJson(ctx, inv);
    const spent = try timeSpent(ctx, inv);
    const deadline = try due(ctx, inv);
    var at = try common.place(ctx, inv, null);
    try issueType(ctx, inv);
    if (inv.on("web")) {
        try common.only(ctx, inv, &.{ "repo", "web" });
        try ctx.openBrowser(try at.repo.webUrl(ctx.alloc, "/issues/new", .{}));
        return 0;
    }
    const title = inv.get("title") orelse if (ctx.interactive()) try ctx.prompt("Title:") else return common.usage(ctx, "--title is needed when not running interactively", .{});
    if (std.mem.trim(u8, title, " ").len == 0) return ctx.fail("an issue needs a title", .{});
    var body = try common.template(&at, inv, "issue_templates") orelse try common.description(ctx, inv, "ISSUE.md", "") orelse
        if (inv.on("yes") or inv.on("no-editor") or !ctx.interactive()) "" else try ctx.editText("ISSUE.md", "");
    if (inv.get("linked-mr")) |ref| {
        const n = try common.linked(&at, ref, '!');
        _ = try at.get("/pulls/{d}", .{n});
        body = try std.fmt.allocPrint(ctx.alloc, "{s}{s}Related to #{d}", .{ body, if (body.len > 0) "\n\n" else "", n });
    }
    const relation = try common.choice(ctx, inv, "link-type", &.{ "relates_to", "blocks", "is_blocked_by" });
    const links = try common.listed(ctx, inv, "linked-issues");
    if (links.len == 0 and (inv.given("link-type") or inv.given("linked-issues"))) return common.usage(ctx, "supply --linked-issues with an issue number", .{});
    var ids: std.ArrayList(i64) = .empty;
    for (links) |text| {
        const id = try common.id(ctx, text, "linked issue");
        if (std.mem.indexOfScalar(i64, ids.items, id) != null) continue;
        const linked = try at.get("/issues/{d}", .{id});
        if (shape.at(linked, "pull_request") == .object) return common.usage(ctx, "#{d} is a merge request; use --linked-mr", .{id});
        if (common.eql(relation, "relates_to")) body = try std.fmt.allocPrint(ctx.alloc, "{s}{s}Related to #{d}", .{ body, if (body.len > 0) "\n\n" else "", id });
        try ids.append(ctx.alloc, id);
    }
    const Create = struct { title: []const u8, body: []const u8, labels: []const i64, assignees: []const []const u8, milestone: ?i64, due_date: ?[]const u8 };
    try ctx.err.print("\n- Creating issue in {s}\n\n", .{try at.name()});
    if (!try common.confirmed(ctx, inv, "Create issue in {s}?", .{try at.name()})) return error.Canceled;
    const made = try at.send(.POST, "/issues", .{}, Create{
        .title = title,
        .body = std.mem.trimEnd(u8, body, " \r\n\t"),
        .labels = try smith_common.labelIds(ctx, &at.client, at.repo, try common.listed(ctx, inv, "label")),
        .assignees = try @import("mr.zig").logins(ctx, &at, inv, "assignee"),
        .milestone = try smith_common.milestoneId(ctx, &at.client, at.repo, inv.get("milestone")),
        .due_date = if (deadline) |d| (if (d.len > 0) d else null) else null,
    });
    if (!common.eql(relation, "relates_to")) {
        const endpoint = if (common.eql(relation, "blocks")) "blocks" else "dependencies";
        for (ids.items) |id| {
            const path = try at.path("/issues/{d}/{s}", .{ shape.int(made, "number"), endpoint });
            try at.client.sendNoContent(.POST, path, .{ .index = id, .owner = at.repo.owner, .repo = at.repo.name });
        }
    }
    try files.send(&at, shape.int(made, "number"), .issue);
    if (spent) |seconds| _ = try tracking.record(ctx, &at.client, try at.path("/issues/{d}", .{shape.int(made, "number")}), seconds);
    if (as_json) return common.printJson(ctx, try workItem(ctx, made));
    try (Issue{ .at = &at, .number = shape.int(made, "number"), .value = made }).print();
    return 0;
}

fn update(ctx: *Ctx, inv: *const Invocation) !u8 {
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    try common.exclusive(ctx, inv, &.{ "lock-discussion", "unlock-discussion" });
    try common.exclusive(ctx, inv, &.{ "assignee", "unassign" });
    const as_json = try common.wantsJson(ctx, inv);
    const spent = try timeSpent(ctx, inv);
    const deadline = try due(ctx, inv);
    const i = try find(ctx, inv);
    var change: json.Value = .{ .object = .empty };
    var said: std.ArrayList([]const u8) = .empty;
    if (inv.get("title")) |t| {
        if (std.mem.trim(u8, t, " ").len == 0) return ctx.fail("an issue needs a title", .{});
        try shapes.put(ctx, &change, "title", t);
        try said.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "updated title to \"{s}\"", .{t}));
    }
    if (try common.description(ctx, inv, "ISSUE.md", shape.text(i.value, "body"))) |d| {
        try shapes.put(ctx, &change, "body", d);
        try said.append(ctx.alloc, "updated description");
    }
    if (deadline) |d| {
        if (d.len > 0) try shapes.put(ctx, &change, "due_date", d) else try shapes.put(ctx, &change, "unset_due_date", true);
        try said.append(ctx.alloc, if (d.len > 0) try std.fmt.allocPrint(ctx.alloc, "set due date to {s}", .{d[0..10]}) else "removed due date");
    }
    const extras = try note.Extras.init(ctx, inv, i.at, i.value, &said);
    if (spent != null) try said.append(ctx.alloc, "recorded time spent");
    if (files.files.len > 0) try said.append(ctx.alloc, "attached files");
    if (said.items.len == 0) return common.usage(ctx, "nothing to update; pass what should change", .{});
    if (!as_json) try ctx.out.print("- Updating issue #{d}\n", .{i.number});
    var value = i.value;
    if (change.object.count() > 0) value = try i.at.send(.PATCH, "/issues/{d}", .{i.number}, change);
    try extras.apply(ctx, i.at, i.number);
    try files.send(i.at, i.number, .issue);
    if (spent) |seconds| _ = try tracking.record(ctx, &i.at.client, try i.at.path("/issues/{d}", .{i.number}), seconds);
    if (as_json) return common.printJson(ctx, try workItem(ctx, value));
    for (said.items) |s| try ctx.out.print("✓ {s}\n", .{try common.clean(ctx, s)});
    try (Issue{ .at = i.at, .number = i.number, .value = value }).print();
    return 0;
}

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    const i = try find(ctx, inv);
    if (std.mem.eql(u8, shape.text(i.value, "state"), "closed")) return ctx.fail("this issue is already closed", .{});
    try ctx.out.writeAll("- Closing issue...\n");
    _ = try i.at.send(.PATCH, "/issues/{d}", .{i.number}, .{ .state = "closed" });
    try ctx.out.print("✗ Closed issue #{d}\n", .{i.number});
    try i.print();
    return 0;
}

fn reopen(ctx: *Ctx, inv: *const Invocation) !u8 {
    const i = try find(ctx, inv);
    if (std.mem.eql(u8, shape.text(i.value, "state"), "open")) return ctx.fail("this issue is already open", .{});
    try ctx.out.writeAll("- Reopening issue...\n");
    _ = try i.at.send(.PATCH, "/issues/{d}", .{i.number}, .{ .state = "open" });
    try ctx.out.print("✓ Reopened issue #{d}.\n", .{i.number});
    try i.print();
    return 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const i = try find(ctx, inv);
    if (!as_json) try ctx.out.writeAll("- Deleting issue...\n");
    try i.at.delete("/issues/{d}", .{i.number});
    if (as_json) {
        var result: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &result, "deleted_work_item_id", i.number);
        return common.printJson(ctx, result);
    }
    try ctx.out.writeAll("✓ Issue deleted.\n");
    return 0;
}

fn comment(ctx: *Ctx, inv: *const Invocation) !u8 {
    const i = try find(ctx, inv);
    return note.post(ctx, inv, i.at, i.number, try common.message(ctx, inv, ""));
}

fn updateNote(ctx: *Ctx, inv: *const Invocation) !u8 {
    const arg = inv.arg(0).?;
    const i = try find(ctx, inv);
    const text = inv.arg(1) orelse for ([_][]const u8{ "#issuecomment-", "#note_" }) |mark| {
        if (std.mem.indexOf(u8, arg, mark)) |at| break arg[at + mark.len ..];
    } else return common.usage(ctx, "name the note: <issue> <note id>, or the note's URL", .{});
    const id = try common.id(ctx, text, "note id");
    const current = for (try note.comments(i.at, i.number)) |c| {
        if (shape.int(c, "id") == id) break c;
    } else return ctx.fail("#{d} has no note {d}", .{ i.number, id });
    _ = try i.at.send(.PATCH, "/issues/comments/{d}", .{id}, .{ .body = try common.message(ctx, inv, shape.text(current, "body")) });
    try ctx.out.print("{s}\n", .{shape.text(current, "html_url")});
    return 0;
}

fn subscribe(ctx: *Ctx, inv: *const Invocation) !u8 {
    const i = try find(ctx, inv);
    if (!try note.subscription(i.at, i.number, .PUT)) return ctx.fail("you are already subscribed to this issue", .{});
    try ctx.out.print("✓ Subscribed to issue #{d}\n", .{i.number});
    try i.print();
    return 0;
}

fn unsubscribe(ctx: *Ctx, inv: *const Invocation) !u8 {
    const i = try find(ctx, inv);
    if (!try note.subscription(i.at, i.number, .DELETE)) return ctx.fail("you are not subscribed to this issue", .{});
    try ctx.out.print("✓ Unsubscribed from issue #{d}\n", .{i.number});
    return 0;
}
