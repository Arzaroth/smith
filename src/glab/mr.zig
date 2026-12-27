const std = @import("std");
const json = std.json;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const git = @import("../git.zig");
const note = @import("note.zig");
const pr = @import("../cmd/pr.zig");
const repo = @import("../repo.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const smith_common = @import("../cmd/common.zig");
const surface = @import("../shim/surface.zig");
const term = @import("../term.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;

const on_branch = [_][]const u8{"repo"};

pub const answers = [_]Tool.Answer{
    .{ .path = "mr approve", .takes = &(on_branch ++ [_][]const u8{"sha"}), .run = approve },
    .{ .path = "mr approvers", .takes = &common.read_flags, .run = approvers },
    .{ .path = "mr checkout", .takes = &(on_branch ++ [_][]const u8{ "branch", "force" }), .run = checkout },
    .{ .path = "mr close", .takes = &on_branch, .run = close },
    .{ .path = "mr create", .takes = &(on_branch ++ [_][]const u8{ "attach", "allow-collaboration", "assignee", "auto-merge", "copy-issue-labels", "description", "description-file", "draft", "fill", "fill-commit-body", "head", "label", "milestone", "no-editor", "push", "related-issue", "remove-source-branch", "reviewer", "signoff", "template", "source-branch", "squash-before-merge", "target-branch", "title", "web", "wip", "yes" }), .run = create },
    .{ .path = "mr delete", .takes = &on_branch, .run = delete },
    .{ .path = "mr diff", .takes = &(on_branch ++ [_][]const u8{ "color", "raw" }), .run = diff },
    .{ .path = "mr list", .takes = &(common.list_flags ++ [_][]const u8{ "all", "assignee", "author", "closed", "created-after", "created-before", "draft", "label", "merged", "milestone", "mine", "not-draft", "not-label", "opened", "order", "reviewer", "search", "sort", "source-branch", "target-branch" }), .run = list },
    .{ .path = "mr merge", .takes = &(on_branch ++ [_][]const u8{ "auto-merge", "message", "rebase", "remove-source-branch", "sha", "squash", "squash-message", "when-pipeline-succeeds", "yes" }), .run = merge },
    .{ .path = "mr rebase", .takes = &on_branch, .run = rebase },
    .{ .path = "mr reopen", .takes = &on_branch, .run = reopen },
    .{ .path = "mr revoke", .takes = &on_branch, .run = revoke },
    .{ .path = "mr subscribe", .takes = &on_branch, .run = subscribe },
    .{ .path = "mr unsubscribe", .takes = &on_branch, .run = unsubscribe },
    .{ .path = "mr update", .takes = &(on_branch ++ [_][]const u8{ "attach", "assignee", "description", "description-file", "draft", "fill", "fill-title", "fill-description", "fill-commit-body", "state", "label", "lock-discussion", "milestone", "ready", "remove-source-branch", "reviewer", "squash-before-merge", "target-branch", "title", "unassign", "unlabel", "unlock-discussion", "wip", "yes" }), .run = update },
    .{ .path = "mr todo", .takes = &on_branch, .run = todo },
    .{ .path = "mr view", .takes = &(common.list_flags ++ [_][]const u8{ "comments", "resolved", "unresolved", "web" }), .run = view },
    .{ .path = "mr issues", .takes = &.{"repo"}, .run = closingIssues },
} ++ note.answers;

pub const Mr = struct {
    at: *Place,
    number: i64,
    value: json.Value,

    pub fn title(m: *const Mr) ![]const u8 {
        return common.clean(m.at.ctx, shape.text(m.value, "title"));
    }

    pub fn head(m: *const Mr) []const u8 {
        return shape.text(m.value, "head.sha");
    }

    pub fn print(m: *const Mr) !void {
        try common.show(m.at.ctx, m.value, '!', shape.text(m.value, "head.ref"));
    }
};

pub fn many(ctx: *Ctx, inv: *const Invocation, args: []const []const u8) ![]const Mr {
    if (args.len == 0) return ctx.alloc.dupe(Mr, &.{try find(ctx, inv, null)});
    var found: std.ArrayList(Mr) = .empty;
    for (try common.several(ctx, args)) |a| try found.append(ctx.alloc, try find(ctx, inv, a));
    return found.items;
}

pub fn find(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !Mr {
    const ref: common.Ref = if (arg) |a| common.reference(a, '!') else .{};
    if (arg) |s| if ((std.mem.indexOf(u8, s, "://") != null and ref.number == null) or std.mem.startsWith(u8, s, "#") or s.len == 0) return common.usage(ctx, "expected a merge request number, branch or URL", .{});
    const at = try ctx.alloc.create(Place);
    at.* = try common.place(ctx, inv, ref.repo);
    const selector = if (ref.number) |n| try std.fmt.allocPrint(ctx.alloc, "{d}", .{n}) else ref.branch;
    const state = if (ref.number == null and common.eql(inv.path(), "mr update")) try common.choice(ctx, inv, "state", &.{ "any", "opened", "closed", "merged" }) else "any";
    const f = try pr.findIn(ctx, &at.client, at.repo, selector, std.meta.stringToEnum(pr.BranchState, state).?);
    return .{ .at = at, .number = f.pr.number, .value = f.value };
}

fn eachOf(ctx: *Ctx, inv: *const Invocation, change: *const fn (*Ctx, *const Invocation, Mr) anyerror!void) !u8 {
    for (try many(ctx, inv, inv.positionals)) |m| try change(ctx, inv, m);
    return 0;
}

fn requireOpen(ctx: *Ctx, m: Mr) !void {
    const state = shapes.stateOf(m.value);
    if (std.mem.eql(u8, state, "merged")) return ctx.fail("!{d}: this merge request has already been merged", .{m.number});
    if (std.mem.eql(u8, state, "closed")) return ctx.fail("!{d}: this merge request has been closed", .{m.number});
}

const Wanted = struct {
    state: []const u8,
    author: ?[]const u8,
    assignees: []const []const u8,
    reviewers: []const []const u8,
    labels: []const []const u8,
    not_labels: []const []const u8,
    milestone: ?[]const u8,
    draft: ?bool,
    search: ?[]const u8,
    source: ?[]const u8,
    target: ?[]const u8,
    after: ?i64,
    before: ?i64,

    pub fn keep(w: Wanted, v: json.Value) !bool {
        if (!std.mem.eql(u8, w.state, "all") and !std.mem.eql(u8, w.state, shapes.stateOf(v))) return false;
        if (w.author) |a| if (!std.ascii.eqlIgnoreCase(a, shape.text(v, "user.login"))) return false;
        for (w.assignees) |a| if (!common.holds(shape.elements(v, "assignees"), "login", a)) return false;
        for (w.reviewers) |a| if (!common.holds(shape.elements(v, "requested_reviewers"), "login", a)) return false;
        if (w.draft) |d| if (shapes.isDraft(v) != d) return false;
        if (w.source) |b| if (!std.mem.eql(u8, b, shape.text(v, "head.ref"))) return false;
        if (w.target) |b| if (!std.mem.eql(u8, b, shape.text(v, "base.ref"))) return false;
        return common.labelled(v, w.labels, w.not_labels) and common.inMilestone(v, w.milestone) and
            common.mentions(v, w.search, true, true) and common.between(v, "created_at", w.after, w.before);
    }
};

pub fn logins(ctx: *Ctx, at: *Place, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (try common.listed(ctx, inv, flag)) |n| try names.append(ctx.alloc, try common.person(ctx, &at.client, n));
    return names.items;
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "all", "closed", "merged", "opened" });
    try common.exclusive(ctx, inv, &.{ "draft", "not-draft" });
    const order = try common.choice(ctx, inv, "order", &.{ "created_at", "updated_at" });
    const up = std.mem.eql(u8, try common.choice(ctx, inv, "sort", &.{ "desc", "asc" }), "asc");
    const by_update = std.mem.eql(u8, order, "updated_at");
    try common.exclusive(ctx, inv, &.{ "mine", "assignee" });
    const state = if (inv.on("all")) "all" else if (inv.on("closed")) "closed" else if (inv.on("merged")) "merged" else "opened";
    var wanted: Wanted = .{
        .state = state,
        .author = null,
        .assignees = &.{},
        .reviewers = &.{},
        .labels = try common.listed(ctx, inv, "label"),
        .not_labels = try common.listed(ctx, inv, "not-label"),
        .milestone = inv.get("milestone"),
        .draft = if (inv.on("draft")) true else if (inv.on("not-draft")) false else null,
        .search = inv.get("search"),
        .source = inv.get("source-branch"),
        .target = inv.get("target-branch"),
        .after = try common.Moment.flag(ctx, inv, "created-after"),
        .before = try common.Moment.flag(ctx, inv, "created-before"),
    };
    var at = try common.place(ctx, inv, null);
    if (inv.get("author")) |a| wanted.author = try common.person(ctx, &at.client, a);
    wanted.assignees = if (inv.on("mine")) try ctx.alloc.dupe([]const u8, &.{try common.me(ctx, &at.client)}) else try logins(ctx, &at, inv, "assignee");
    wanted.reviewers = try logins(ctx, &at, inv, "reviewer");

    const path = try smith_common.query(ctx, try at.path("/pulls", .{}), &.{
        .{ "state", if (std.mem.eql(u8, state, "opened")) "open" else if (std.mem.eql(u8, state, "merged")) "closed" else state },
        .{ "sort", if (by_update) (if (up) "leastupdate" else "recentupdate") else if (up) "oldest" else null },
    });
    const found = try page.fetch(&at.client, path, null, wanted);
    if (as_json) return common.printJson(ctx, try shapes.list(ctx, at.repo, found, shapes.mr));

    const filtered = for ([_][]const u8{ "assignee", "author", "created-after", "created-before", "draft", "label", "milestone", "mine", "not-draft", "not-label", "reviewer", "search", "source-branch", "target-branch" }) |f| {
        if (inv.given(f)) break true;
    } else false;
    const kind = if (std.mem.eql(u8, state, "all")) "" else if (std.mem.eql(u8, state, "opened")) "open" else state;
    try common.heading(ctx, found.len, "merge request", kind, try at.name(), filtered, page);
    var table: term.Table = .{};
    for (found) |v| {
        const n = shape.int(v, "number");
        const was = shapes.stateOf(v);
        try table.add(ctx.alloc, &.{
            .{ .text = try std.fmt.allocPrint(ctx.alloc, "!{d}", .{n}), .color = if (std.mem.eql(u8, was, "opened")) .green else if (std.mem.eql(u8, was, "merged")) .magenta else .red },
            .{ .text = try std.fmt.allocPrint(ctx.alloc, "{s}!{d}", .{ try at.name(), n }) },
            .{ .text = shape.text(v, "title") },
            .{ .text = try std.fmt.allocPrint(ctx.alloc, "({s}) ← ({s})", .{ shape.text(v, "base.ref"), shape.text(v, "head.ref") }), .color = .cyan },
        });
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "resolved", "unresolved" });
    const m = try find(ctx, inv, inv.arg(0));
    if (inv.on("web")) {
        try ctx.openBrowser(shape.text(m.value, "html_url"));
        return 0;
    }
    const with_notes = inv.on("comments") or inv.on("resolved") or inv.on("unresolved");
    const threads: []const note.Thread = if (with_notes) page_of: {
        const state: ?bool = if (inv.on("resolved")) true else if (inv.on("unresolved")) false else null;
        const all = try note.threads(ctx, m, .{ .resolved = state });
        const start = @min(all.len, @as(usize, page.per) * (page.number - 1));
        break :page_of all[start..@min(all.len, start + page.per)];
    } else &.{};
    if (as_json) {
        var out = try shapes.mr(ctx, m.at.repo, m.value);
        if (with_notes) try shapes.put(ctx, &out, "Discussions", try note.asJson(ctx, threads));
        return common.printJson(ctx, out);
    }
    const v = m.value;
    try common.line(ctx, "title", shape.text(v, "title"));
    try common.line(ctx, "state", if (std.mem.eql(u8, shapes.stateOf(v), "opened")) "open" else shapes.stateOf(v));
    try common.line(ctx, "author", shape.text(v, "user.login"));
    try common.line(ctx, "labels", try common.joined(ctx, shape.elements(v, "labels"), "name"));
    try common.line(ctx, "assignees", try common.joined(ctx, shape.elements(v, "assignees"), "login"));
    try common.line(ctx, "reviewers", try common.joined(ctx, shape.elements(v, "requested_reviewers"), "login"));
    try common.line(ctx, "source_branch", shape.text(v, "head.ref"));
    try common.line(ctx, "target_branch", shape.text(v, "base.ref"));
    try common.line(ctx, "conflicts", if (shape.on(v, "mergeable")) "false" else "unknown");
    try ctx.out.print("comments:\t{d}\n", .{shape.int(v, "comments")});
    if (shape.text(v, "milestone.title").len > 0) try common.line(ctx, "milestone", shape.text(v, "milestone.title"));
    try ctx.out.print("number:\t{d}\nurl:\t{s}\n--\n", .{ m.number, shape.text(v, "html_url") });
    try common.prose(ctx, shape.text(v, "body"));
    if (with_notes) {
        if (threads.len == 0) try ctx.out.writeAll("This merge request has no comments.\n");
        try note.print(ctx, threads);
    }
    return 0;
}

fn diff(ctx: *Ctx, inv: *const Invocation) !u8 {
    const color = try common.choice(ctx, inv, "color", &.{ "auto", "always", "never" });
    const m = try find(ctx, inv, inv.arg(0));
    if (inv.on("raw") or std.mem.eql(u8, color, "never")) ctx.color = false else if (std.mem.eql(u8, color, "always")) ctx.color = true;
    return common.smith(ctx, &.{ "pr", "diff", try number(ctx, m), "-R", try m.at.spec() });
}

fn number(ctx: *Ctx, m: Mr) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{d}", .{m.number});
}

fn checkout(ctx: *Ctx, inv: *const Invocation) !u8 {
    const m = try find(ctx, inv, inv.arg(0));
    var a = try common.Argv.init(ctx, &.{ "pr", "checkout", try number(ctx, m), "-R", try m.at.spec() });
    try a.flag("branch", inv.get("branch"));
    try a.on("force", inv.on("force"));
    return a.run();
}

fn rebase(ctx: *Ctx, inv: *const Invocation) !u8 {
    const m = try find(ctx, inv, inv.arg(0));
    try requireOpen(ctx, m);
    const code = try common.smith(ctx, &.{ "pr", "update-branch", try number(ctx, m), "--rebase", "-R", try m.at.spec() });
    if (code == 0) try ctx.out.writeAll("✓ Rebase successful!\n");
    return code;
}

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, closeOne);
}

fn closeOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    try requireOpen(ctx, m);
    try ctx.out.writeAll("- Closing merge request...\n");
    _ = try m.at.send(.PATCH, "/pulls/{d}", .{m.number}, .{ .state = "closed" });
    try ctx.out.print("✗ Closed merge request !{d}.\n", .{m.number});
    try m.print();
}

fn reopen(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, reopenOne);
}

fn reopenOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    const state = shapes.stateOf(m.value);
    if (std.mem.eql(u8, state, "merged")) return ctx.fail("!{d}: this merge request has already been merged", .{m.number});
    if (std.mem.eql(u8, state, "opened")) return ctx.fail("!{d}: this merge request is already open", .{m.number});
    try ctx.out.print("- Reopening merge request !{d}...\n", .{m.number});
    _ = try m.at.send(.PATCH, "/pulls/{d}", .{m.number}, .{ .state = "open" });
    try ctx.out.print("✓ Reopened merge request !{d}.\n", .{m.number});
    try m.print();
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, deleteOne);
}

fn deleteOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    try ctx.out.print("- Deleting merge request !{d}.\n", .{m.number});
    try m.at.delete("/issues/{d}", .{m.number});
    try ctx.out.print("✗ Merge request !{d} deleted.\n", .{m.number});
}

fn requireHead(ctx: *Ctx, inv: *const Invocation, m: Mr) !void {
    const sha = inv.get("sha") orelse return;
    if (sha.len >= 7 and std.ascii.startsWithIgnoreCase(m.head(), sha)) return;
    return ctx.fail("!{d} is at {s}, not at {s}", .{ m.number, m.head(), sha });
}

fn approve(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, approveOne);
}

fn approveOne(ctx: *Ctx, inv: *const Invocation, m: Mr) !void {
    try requireOpen(ctx, m);
    try requireHead(ctx, inv, m);
    try ctx.out.print("- Approving merge request !{d}\n", .{m.number});
    _ = try m.at.send(.POST, "/pulls/{d}/reviews", .{m.number}, .{ .event = "APPROVED", .body = "", .commit_id = m.head() });
    try ctx.out.writeAll("✓ Approved\n");
}

fn approvals(m: Mr) ![]const json.Value {
    return m.at.client.listValues(try m.at.path("/pulls/{d}/reviews", .{m.number}), 1000, null);
}

fn approves(review: json.Value) bool {
    return std.mem.eql(u8, shape.text(review, "state"), "APPROVED") and !shape.on(review, "dismissed");
}

fn revoke(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, revokeOne);
}

fn revokeOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    const mine = try common.me(ctx, &m.at.client);
    try ctx.out.print("- Revoking approval for merge request !{d}...\n", .{m.number});
    var revoked = false;
    for (try approvals(m)) |r| if (approves(r) and std.ascii.eqlIgnoreCase(shape.text(r, "user.login"), mine)) {
        _ = try m.at.send(.POST, "/pulls/{d}/reviews/{d}/dismissals", .{ m.number, shape.int(r, "id") }, .{ .message = "Approval revoked by reviewer" });
        revoked = true;
    };
    if (!revoked) return ctx.fail("you have not approved !{d}", .{m.number});
    try ctx.out.writeAll("✓ Merge request approval revoked.\n");
}

fn approvers(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const m = try find(ctx, inv, inv.arg(0));
    const able = try m.at.get("/reviewers", .{});
    const people = if (able == .array) able.array.items else &.{};
    var approved: json.Array = .init(ctx.alloc);
    for (try approvals(m)) |r| if (approves(r) and !common.holds(approved.items, "login", shape.text(r, "user.login")))
        try approved.append(shape.at(r, "user"));
    if (as_json) {
        var rule: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &rule, "name", "All Members");
        try shapes.put(ctx, &rule, "rule_type", "any_approver");
        var lists = [_]json.Array{ .init(ctx.alloc), .init(ctx.alloc) };
        for (people) |u| try lists[0].append(try shapes.build(ctx, &shapes.user, u));
        for (approved.items) |u| try lists[1].append(try shapes.build(ctx, &shapes.user, u));
        try shapes.put(ctx, &rule, "eligible_approvers", json.Value{ .array = lists[0] });
        try shapes.put(ctx, &rule, "approved_by", json.Value{ .array = lists[1] });
        try shapes.put(ctx, &rule, "approved", approved.items.len > 0);
        var out: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &out, "rules", try common.array(ctx, &.{rule}));
        return common.printJson(ctx, out);
    }
    try ctx.out.print("\nListing merge request !{d} eligible approvers:\n", .{m.number});
    var table: term.Table = .{};
    for (people) |u| try table.add(ctx.alloc, &.{
        .{ .text = shape.text(u, "full_name") },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "@{s}", .{shape.text(u, "login")}) },
        .{ .text = if (common.holds(approved.items, "login", shape.text(u, "login"))) "👍" else "-" },
    });
    try table.write(ctx);
    return 0;
}

fn subscribe(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, subscribeOne);
}

fn subscribeOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    try ctx.out.print("- Subscribing to merge request !{d}.\n", .{m.number});
    if (!try note.subscription(m.at, m.number, .PUT)) return ctx.fail("you are already subscribed to this merge request", .{});
    try ctx.out.print("✓ You have successfully subscribed to merge request !{d}.\n", .{m.number});
    try m.print();
}

fn unsubscribe(ctx: *Ctx, inv: *const Invocation) !u8 {
    return eachOf(ctx, inv, unsubscribeOne);
}

fn unsubscribeOne(ctx: *Ctx, _: *const Invocation, m: Mr) !void {
    try ctx.out.print("- Unsubscribing from merge request !{d}.\n", .{m.number});
    if (!try note.subscription(m.at, m.number, .DELETE)) return ctx.fail("you are not subscribed to this merge request", .{});
    try ctx.out.print("✓ You have successfully unsubscribed from merge request !{d}.\n", .{m.number});
}

fn merge(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "rebase", "squash" });
    if (inv.given("squash-message") and !inv.on("squash")) return common.usage(ctx, "--squash-message needs --squash", .{});
    if (inv.given("squash-message") and inv.given("message")) return common.usage(ctx, "Forgejo writes one commit when it squashes; pass --message or --squash-message, not both", .{});
    const m = try find(ctx, inv, inv.arg(0));
    try requireOpen(ctx, m);
    if (shapes.isDraft(m.value)) return ctx.fail("this merge request is still a draft; run `smith --mode glab mr update {d} --ready` to mark it as ready for review", .{m.number});
    try requireHead(ctx, inv, m);

    var wait = false;
    try common.exclusive(ctx, inv, &.{ "auto-merge", "when-pipeline-succeeds" });
    const chosen = inv.get("auto-merge") orelse inv.get("when-pipeline-succeeds") orelse "true";
    if (std.mem.eql(u8, chosen, "true")) {
        const status = try m.at.get("/commits/{s}/status", .{m.head()});
        if (shape.int(status, "total_count") > 0) switch (pr.classify(shape.text(status, "state"))) {
            .fail => return ctx.fail("the pipeline for !{d} has failed; pass --auto-merge=false to merge anyway", .{m.number}),
            .pending => wait = true,
            .pass, .skip => {},
        };
    }
    if (!try common.confirmed(ctx, inv, "Merge !{d} ({s}) into {s}?", .{ m.number, try m.title(), try common.clean(ctx, shape.text(m.value, "base.ref")) })) return error.Canceled;

    try submitMerge(ctx, inv, m, wait);
    try m.print();
    return 0;
}

fn submitMerge(ctx: *Ctx, inv: *const Invocation, m: Mr, wait: bool) !void {
    const style = if (inv.on("squash")) "squash" else if (inv.on("rebase")) "rebase" else shape.text(try m.at.get("", .{}), "default_merge_style");
    const text = inv.get("squash-message") orelse inv.get("message");
    const message = text orelse "";
    const end = std.mem.indexOfScalar(u8, message, '\n') orelse message.len;
    if (m.head().len == 0) return ctx.fail("no head commit for !{d}", .{m.number});
    const body = try json.Stringify.valueAlloc(ctx.alloc, .{
        .Do = if (style.len > 0) style else "merge",
        .MergeTitleField = if (text != null) std.mem.trim(u8, message[0..end], " \r") else null,
        .MergeMessageField = if (text != null) std.mem.trim(u8, message[end..], " \r\n") else null,
        .head_commit_id = m.head(),
        .delete_branch_after_merge = inv.on("remove-source-branch"),
        .merge_when_checks_succeed = wait,
    }, .{ .emit_null_optional_fields = false });
    const result = try pr.submitMerge(ctx, &m.at.client, m.at.repo, m.number, shape.text(m.value, "html_url"), body);
    try ctx.out.writeAll(if (result.status == 201) "✓ Will auto-merge.\n" else "✓ Merged!\n");
}

pub fn mergeOnly(path: []const u8, flag: []const u8) ?[]const u8 {
    if (!common.eql(path, "mr create") and !common.eql(path, "mr update")) return null;
    if (common.eql(flag, "remove-source-branch")) return flag;
    if (common.eql(flag, "squash-before-merge")) return "squash";
    return null;
}

fn refuseMergeOptions(ctx: *Ctx, inv: *const Invocation) !void {
    for (inv.names) |name| {
        if (mergeOnly(inv.path(), name)) |flag| if (inv.on(name))
            return common.usage(ctx, "pass --{s} to `smith --mode glab mr merge` when merging on Forgejo", .{flag});
    }
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    try refuseMergeOptions(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "description", "description-file" });
    const fill = inv.on("fill") and !inv.given("related-issue");
    if (inv.given("related-issue") and !inv.given("source-branch")) return common.usage(ctx, "pass --source-branch with --related-issue, smith does not create an issue branch", .{});
    if (inv.on("web")) try common.only(ctx, inv, &.{ "web", "repo", "source-branch", "target-branch", "head", "push", "fill" });
    if (inv.on("fill-commit-body") and !fill) return common.usage(ctx, "--fill-commit-body needs --fill", .{});
    if (inv.on("copy-issue-labels") and !inv.given("related-issue")) return common.usage(ctx, "--copy-issue-labels needs --related-issue", .{});
    var at = try common.place(ctx, inv, null);

    const issue: ?json.Value = if (inv.get("related-issue")) |ref| related: {
        const n = try common.linked(&at, ref, '#');
        const item = try at.get("/issues/{d}", .{n});
        if (shape.at(item, "pull_request") == .object) return ctx.fail("#{d} is a merge request", .{n});
        break :related item;
    } else null;
    const push = if (inv.given("push")) inv.on("push") else fill;
    const source = try sourceOf(ctx, inv, &at, push);
    if (fill and !std.mem.eql(u8, source.branch, try git.currentBranch(ctx) orelse "")) return common.usage(ctx, "--fill needs the current branch", .{});
    const target = inv.get("target-branch") orelse shape.text(try at.get("", .{}), "default_branch");

    if (inv.on("web")) {
        try source.publish(ctx);
        try ctx.openBrowser(try at.repo.webUrl(ctx.alloc, "/compare/{s}...{s}", .{ target, source.head }));
        return 0;
    }

    const filled: ?pr.Fill = if (fill) try pr.fillFromCommits(ctx, at.repo, target, source.branch) else null;
    var title = if (inv.get("title")) |t|
        t
    else if (filled) |f|
        f.title
    else if (issue) |i|
        try std.fmt.allocPrint(ctx.alloc, "Resolve \"{s}\"", .{shape.text(i, "title")})
    else if (ctx.interactive())
        try ctx.prompt("Title:")
    else
        return common.usage(ctx, "--title or --fill is needed when not running interactively", .{});
    if (std.mem.trim(u8, title, " ").len == 0) return ctx.fail("a merge request needs a title", .{});
    if ((inv.on("draft") or inv.on("wip")) and pr.withoutDraftPrefix(title).len == title.len)
        title = try std.mem.concat(ctx.alloc, u8, &.{ pr.draft_prefix, title });

    if (inv.on("auto-merge") and pr.withoutDraftPrefix(title).len != title.len)
        return common.usage(ctx, "cannot auto-merge a draft", .{});
    const from_commits = if (inv.on("fill-commit-body")) try commitBodies(ctx, at.repo, target) else if (filled) |f| f.body else "";
    var body = try common.template(&at, inv, "merge_request_templates") orelse try common.description(ctx, inv, "MERGE_REQUEST.md", from_commits) orelse
        if (filled != null or inv.on("yes") or inv.on("no-editor") or !ctx.interactive()) from_commits else try ctx.editText("MERGE_REQUEST.md", "");
    body = std.mem.trimEnd(u8, body, " \r\n\t");
    if (inv.on("signoff")) body = try std.fmt.allocPrint(ctx.alloc, "{s}{s}Signed-off-by: {s} <{s}>", .{ body, gap(body), try identity(ctx, "user.name"), try identity(ctx, "user.email") });
    if (issue) |i| body = try std.fmt.allocPrint(ctx.alloc, "{s}{s}Closes #{d}", .{ body, gap(body), shape.int(i, "number") });

    var labels: std.ArrayList([]const u8) = .empty;
    try labels.appendSlice(ctx.alloc, try common.listed(ctx, inv, "label"));
    if (inv.on("copy-issue-labels")) for (shape.elements(issue.?, "labels")) |l| {
        if (!surface.contains(labels.items, shape.text(l, "name"))) try labels.append(ctx.alloc, shape.text(l, "name"));
    };
    const reviewers = try logins(ctx, &at, inv, "reviewer");

    try ctx.err.print("\nCreating merge request for {s} into {s} in {s}\n\n", .{ source.head, target, try at.name() });
    const payload = .{
        .head = source.head,
        .base = target,
        .title = title,
        .body = body,
        .labels = try smith_common.labelIds(ctx, &at.client, at.repo, labels.items),
        .assignees = try logins(ctx, &at, inv, "assignee"),
        .milestone = try smith_common.milestoneId(ctx, &at.client, at.repo, inv.get("milestone")),
    };
    if (!try common.confirmed(ctx, inv, "Create merge request in {s}?", .{try at.name()})) return error.Canceled;
    try source.publish(ctx);
    const made = try at.send(.POST, "/pulls", .{}, payload);
    const m: Mr = .{ .at = &at, .number = shape.int(made, "number"), .value = made };
    try files.send(&at, m.number, .issue);
    if (reviewers.len > 0) _ = try at.send(.POST, "/pulls/{d}/requested_reviewers", .{m.number}, .{ .reviewers = reviewers });
    if (inv.on("allow-collaboration")) _ = try at.send(.PATCH, "/pulls/{d}", .{m.number}, .{ .allow_maintainer_edit = true });
    try m.print();
    if (inv.on("auto-merge")) try submitMerge(ctx, inv, m, true);
    return 0;
}

fn gap(body: []const u8) []const u8 {
    return if (body.len > 0) "\n\n" else "";
}

fn identity(ctx: *Ctx, key: []const u8) ![]const u8 {
    return try git.capture(ctx, &.{ "config", "--get", key }) orelse ctx.fail("--signoff needs git's {s}", .{key});
}

fn commitBodies(ctx: *Ctx, r: repo.Repo, target: []const u8) ![]const u8 {
    const range = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}..HEAD", .{ r.remote orelse "origin", target });
    return std.mem.trim(u8, try git.capture(ctx, &.{ "log", "--reverse", "--format=- %s%n%n%w(0,2,2)%b", range }) orelse "", "\n");
}

const Source = struct {
    head: []const u8,
    branch: []const u8,
    remote: ?[]const u8 = null,

    fn publish(s: Source, ctx: *Ctx) !void {
        const to = s.remote orelse return;
        const ref = try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}:refs/heads/{s}", .{ s.branch, s.branch });
        try git.run(ctx, &.{ "push", "--set-upstream", "--", to, ref });
    }
};

fn sourceOf(ctx: *Ctx, inv: *const Invocation, at: *Place, push: bool) !Source {
    const current = try git.currentBranch(ctx);
    const branch = inv.get("source-branch") orelse current orelse return ctx.fail("not on a branch; pass --source-branch", .{});
    var owner: ?[]const u8 = null;
    var source_repo = at.repo.name;
    var remote = at.repo.remote;
    if (inv.get("head")) |text| {
        const s = repo.parseSpec(text) orelse return common.usage(ctx, "--head takes OWNER/REPO, not \"{s}\"", .{text});
        if (s.host) |h| if (!at.repo.host.matches(h)) return common.usage(ctx, "--head must be on the target Forgejo host", .{});
        if (!std.ascii.eqlIgnoreCase(s.owner, at.repo.owner)) owner = s.owner else if (!std.ascii.eqlIgnoreCase(s.name, at.repo.name)) return common.usage(ctx, "--head must identify the target repository or another owner's fork", .{});
        source_repo = s.name;
        remote = try repo.remoteFor(ctx, at.repo.host, s.owner, s.name);
        if (push and remote == null) return ctx.fail("no git remote points at {s}; add one to push to it", .{text});
    }
    if (push) {
        const to = remote orelse try repo.remoteFor(ctx, at.repo.host, at.repo.owner, at.repo.name) orelse
            return ctx.fail("no git remote points at {s}; add one to push to it", .{try at.name()});
        _ = try git.safeName(ctx, "branch", branch);
        _ = try git.safeName(ctx, "remote", to);
        const urls = try git.capture(ctx, &.{ "remote", "get-url", "--push", "--all", "--", to }) orelse return ctx.fail("cannot resolve the push destination of {s}", .{to});
        var lines = std.mem.tokenizeAny(u8, urls, "\r\n");
        const first = lines.next() orelse return ctx.fail("no push destination for {s}", .{to});
        const u = git.parseRemoteUrl(first) orelse return ctx.fail("unrecognized push destination for {s}", .{to});
        const same_host = if (u.ssh) at.repo.host.matches(u.host) else std.ascii.eqlIgnoreCase(at.repo.host.name, u.host) and std.ascii.eqlIgnoreCase(at.repo.host.scheme, u.scheme);
        if (lines.next() != null or !git.rootRemote(first) or !same_host or !std.ascii.eqlIgnoreCase(u.owner, owner orelse at.repo.owner) or !std.ascii.eqlIgnoreCase(u.repo, source_repo))
            return ctx.fail("refusing to push: {s} must push only to the selected head repository", .{to});
        remote = to;
    } else if (inv.get("source-branch") == null and inv.get("head") == null) {
        const h = try pr.headFor(ctx, &.{ .positionals = &.{}, .names = &.{}, .values = &.{} }, at.repo);
        return .{ .head = h.head, .branch = h.branch };
    }
    return .{ .head = if (owner) |o| try std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ o, branch }) else branch, .branch = branch, .remote = if (push) remote else null };
}

fn fillUpdate(ctx: *Ctx, inv: *const Invocation, m: Mr, title: *?[]const u8, description: *?[]const u8) !void {
    const want_title = (inv.on("fill") or inv.on("fill-title")) and title.* == null;
    const want_body = (inv.on("fill") or inv.on("fill-description")) and description.* == null;
    if (inv.on("fill-commit-body") and !inv.on("fill") and !inv.on("fill-description")) return common.usage(ctx, "--fill-commit-body needs --fill or --fill-description", .{});
    if (!want_title and !want_body) return;
    const path = try m.at.path("/pulls/{d}/commits?verification=false&files=false", .{m.number});
    const commits = try m.at.client.listValues(path, std.math.maxInt(u32), null);
    if (commits.len == 0) return ctx.fail("no commits to fill from", .{});
    if (commits.len == 1) {
        const message = shape.text(commits[0], "commit.message");
        const end = std.mem.indexOfScalar(u8, message, '\n') orelse message.len;
        if (want_title) title.* = std.mem.trimEnd(u8, message[0..end], "\r");
        if (want_body) description.* = std.mem.trim(u8, message[end..], " \r\n\t");
    } else {
        if (want_title) {
            if (!inv.on("fill")) return common.usage(ctx, "--fill-title requires exactly one commit", .{});
            const branch = try ctx.alloc.dupe(u8, shape.text(m.value, "head.ref"));
            for (branch) |*c| {
                if (c.* == '-' or c.* == '_' or c.* == '/') c.* = ' ';
            }
            title.* = branch;
        }
        if (want_body) {
            var lines: std.ArrayList([]const u8) = .empty;
            for (commits) |commit| {
                const message = std.mem.trimEnd(u8, shape.text(commit, "commit.message"), " \r\n");
                const end = if (inv.on("fill-commit-body")) message.len else std.mem.indexOfScalar(u8, message, '\n') orelse message.len;
                try lines.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "- {s}", .{message[0..end]}));
            }
            description.* = try std.mem.join(ctx.alloc, "\n", lines.items);
        }
    }
    if (want_body and description.*.?.len == 0 and !inv.on("fill")) return ctx.fail("the commit has no description", .{});
}

fn update(ctx: *Ctx, inv: *const Invocation) !u8 {
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    try refuseMergeOptions(ctx, inv);
    try common.exclusive(ctx, inv, &.{ "draft", "wip", "ready" });
    try common.exclusive(ctx, inv, &.{ "lock-discussion", "unlock-discussion" });
    try common.exclusive(ctx, inv, &.{ "assignee", "unassign" });
    const m = try find(ctx, inv, inv.arg(0));
    var change: json.Value = .{ .object = .empty };
    var said: std.ArrayList([]const u8) = .empty;

    var title = inv.get("title");
    var description = try common.description(ctx, inv, "MERGE_REQUEST.md", shape.text(m.value, "body"));
    try fillUpdate(ctx, inv, m, &title, &description);
    if (title) |t| {
        if (std.mem.trim(u8, t, " ").len == 0) return ctx.fail("a merge request needs a title", .{});
        try said.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "updated title to \"{s}\"", .{t}));
    }
    const to_draft = inv.on("draft") or inv.on("wip");
    if (to_draft or inv.on("ready")) {
        const bare = pr.withoutDraftPrefix(title orelse shape.text(m.value, "title"));
        title = if (to_draft) try std.mem.concat(ctx.alloc, u8, &.{ pr.draft_prefix, bare }) else bare;
        try said.append(ctx.alloc, if (to_draft) "marked as Draft" else "marked as ready");
    }
    if (title) |t| try shapes.put(ctx, &change, "title", t);
    if (description) |d| {
        try shapes.put(ctx, &change, "body", d);
        try said.append(ctx.alloc, "updated description");
    }
    if (inv.get("target-branch")) |b| {
        try shapes.put(ctx, &change, "base", b);
        try said.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "set target branch to \"{s}\"", .{b}));
    }
    const extras = try note.Extras.init(ctx, inv, m.at, m.value, &said);
    const reviewers = shape.elements(m.value, "requested_reviewers");
    const wanted: ?[]const []const u8 = if (inv.given("reviewer")) try common.people(ctx, &m.at.client, "reviewer", try common.listed(ctx, inv, "reviewer"), reviewers) else null;
    if (wanted) |w| try said.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "requested review from {s}", .{try std.mem.join(ctx.alloc, ", ", w)}));
    if (files.files.len > 0) try said.append(ctx.alloc, "attached files");
    if (said.items.len == 0) return common.usage(ctx, "nothing to update; pass what should change", .{});

    if ((inv.on("fill") or inv.on("fill-title") or inv.on("fill-description")) and !try common.confirmed(ctx, inv, "Update merge request !{d} from commits?", .{m.number})) return error.Canceled;
    try ctx.out.print("- Updating merge request !{d}\n", .{m.number});
    var value = m.value;
    if (change.object.count() > 0) value = try m.at.send(.PATCH, "/pulls/{d}", .{m.number}, change);
    try extras.apply(ctx, m.at, m.number);
    try files.send(m.at, m.number, .issue);
    if (wanted) |w| {
        var gone: std.ArrayList([]const u8) = .empty;
        for (reviewers) |r| {
            const login = shape.text(r, "login");
            for (w) |n| {
                if (std.ascii.eqlIgnoreCase(n, login)) break;
            } else try gone.append(ctx.alloc, login);
        }
        var new: std.ArrayList([]const u8) = .empty;
        for (w) |n| if (!common.holds(reviewers, "login", n)) try new.append(ctx.alloc, n);
        if (gone.items.len > 0) try m.at.client.sendNoContent(.DELETE, try m.at.path("/pulls/{d}/requested_reviewers", .{m.number}), .{ .reviewers = gone.items });
        if (new.items.len > 0) _ = try m.at.send(.POST, "/pulls/{d}/requested_reviewers", .{m.number}, .{ .reviewers = new.items });
    }
    for (said.items) |s| try ctx.out.print("✓ {s}\n", .{try common.clean(ctx, s)});
    try (Mr{ .at = m.at, .number = m.number, .value = value }).print();
    return 0;
}

fn todo(ctx: *Ctx, inv: *const Invocation) !u8 {
    const m = try find(ctx, inv, inv.arg(0));
    const url = shape.text(m.value, "html_url");
    const path = try m.at.path("/notifications?all=true", .{});
    for (try m.at.client.listValues(path, std.math.maxInt(u32), null)) |v| {
        if (url.len == 0 or !common.eql(url, shape.text(v, "subject.html_url"))) continue;
        const id = shape.int(v, "id");
        if (id <= 0) return ctx.fail("invalid notification ID", .{});
        if (!shape.on(v, "unread")) _ = try m.at.client.call(.PATCH, try std.fmt.allocPrint(ctx.alloc, "/notifications/threads/{d}?to-status=unread", .{id}), .{});
        try ctx.out.print("Notification {d} for !{d} is pending.\n", .{ id, m.number });
        return 0;
    }
    return ctx.fail("Forgejo can only mark a merge request as pending if it already has a notification", .{});
}

fn closingIssues(ctx: *Ctx, inv: *const Invocation) !u8 {
    const m = try find(ctx, inv, inv.arg(0));
    const url = shape.text(m.value, "html_url");
    if (url.len == 0) return ctx.fail("the server omitted the pull request URL", .{});
    const items = try m.at.client.listValues(try m.at.path("/issues?type=issues&state=all", .{}), std.math.maxInt(u32), null);
    for (items) |item| {
        if (shape.at(item, "pull_request") == .object) continue;
        const n = shape.int(item, "number");
        const history = try m.at.client.listValues(try m.at.path("/issues/{d}/timeline", .{n}), std.math.maxInt(u32), null);
        for (history) |event| {
            if (!common.eql(shape.text(event, "type"), "pull_ref") or !common.eql(shape.text(event, "ref_action"), "closes")) continue;
            if (shape.int(event, "ref_issue.number") != m.number or !common.eql(shape.text(event, "ref_issue.html_url"), url)) continue;
            try ctx.out.print("#{d}\t{s}\t{s}\n", .{ n, try common.clean(ctx, shape.text(item, "title")), shape.text(item, "html_url") });
            break;
        }
    }
    return 0;
}
