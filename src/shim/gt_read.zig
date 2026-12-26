//! gt's lists and views, answered from the API in gt's JSON shapes. Their
//! text is smith's own: gt documents its text as unstable.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const term = @import("../term.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const select = @import("gt_select.zig");
const config = @import("../config.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

pub const answers = [_]Tool.Answer{
    .{ .path = "issue list", .takes = &(common.in_repo ++ [_][]const u8{ "assignee", "author", "kind", "label", "mention", "mentions", "milestone", "no-assignee", "search", "select", "since", "state", "until", "web" }), .run = issueList },
    .{ .path = "issue view", .takes = &(common.view_flags ++ [_][]const u8{"comments"}), .run = issueView },
    .{ .path = "pr list", .takes = &(common.in_repo ++ [_][]const u8{ "assignee", "author", "base", "draft", "head", "label", "milestone", "no-assignee", "search", "select", "sort", "state", "web" }), .run = pullList },
    .{ .path = "pr view", .takes = &(common.view_flags ++ [_][]const u8{"comments"}), .run = pullView },
    .{ .path = "release list", .takes = &(common.in_repo ++ [_][]const u8{ "exclude-drafts", "exclude-pre-releases", "order", "select" }), .run = releaseList },
    .{ .path = "release view", .takes = &common.view_flags, .run = releaseView },
    .{ .path = "repo list", .takes = &(common.page_flags ++ [_][]const u8{ "archived", "no-archived", "language", "select", "starred", "topic", "type", "visibility", "watched" }), .run = repoList },
    .{ .path = "repo view", .takes = &(common.view_flags ++ [_][]const u8{"branch"}), .run = repoView },
    .{ .path = "label list", .takes = &(common.in_repo ++ [_][]const u8{ "order", "org", "search", "sort", "web" }), .run = labelList },
    .{ .path = "milestone list", .takes = &(common.in_repo ++ [_][]const u8{"state"}), .run = milestoneList },
    .{ .path = "milestone view", .takes = &(common.view_flags ++ [_][]const u8{"by-name"}), .run = milestoneView },
    .{ .path = "org list", .takes = &(common.page_flags ++ [_][]const u8{ "all", "query", "username" }), .run = orgList },
    .{ .path = "ssh-key list", .takes = &common.page_flags, .run = sshKeyList },
    .{ .path = "gpg-key list", .takes = &common.page_flags, .run = gpgKeyList },
    .{ .path = "notification list", .takes = &(common.page_flags ++ [_][]const u8{ "all-accounts", "repo", "since", "status", "this-repo", "type", "until" }), .run = notificationList },
    .{ .path = "search repo", .takes = &(common.page_flags ++ [_][]const u8{ "archived", "order", "owner", "private", "sort", "topic", "type" }), .run = searchRepos },
    .{ .path = "secret list", .takes = &(common.in_repo ++ [_][]const u8{"org"}), .run = secretList },
    .{ .path = "variable list", .takes = &(common.in_repo ++ [_][]const u8{ "org", "account", "global" }), .run = variableList },
    .{ .path = "variable get", .takes = &(output.flags ++ common.repo_flags ++ [_][]const u8{ "host", "user", "org", "account", "global" }), .run = variableGet },
};

const Unassigned = struct {
    pub fn keep(_: Unassigned, item: json.Value) !bool {
        return shape.elements(item, "assignees").len == 0;
    }
};

fn issueList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    const range = try common.range(ctx, inv);
    const kind = try common.choice(ctx, inv, "kind", &.{ "issues", "pulls", "all" });
    if (inv.given("assignee") and inv.on("no-assignee")) return common.usage(ctx, "--assignee cannot be combined with --no-assignee", .{});
    if (inv.given("mention") and inv.given("mentions")) return common.usage(ctx, "--mention and --mentions are the same flag; pass one", .{});
    const selecting = try select.asked(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    if (try common.web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/issues", .{}))) return 0;
    var q = try common.Query.init(ctx, "/repos/{s}/{s}/issues", .{ t.repo.owner, t.repo.name });
    try q.add("state", state);
    if (!std.mem.eql(u8, kind, "all")) try q.add("type", kind);
    try q.add("q", inv.get("search"));
    for ([_][2][]const u8{ .{ "label", "labels" }, .{ "milestone", "milestones" } }) |pair| {
        const values = try common.listed(ctx, inv, pair[0]);
        if (values.len > 0) try q.add(pair[1], try std.mem.join(ctx.alloc, ",", values));
    }
    try q.add("since", range.since);
    try q.add("before", range.until);
    try q.add("created_by", try common.person(ctx, &t.client, inv.get("author")));
    try q.add("assigned_by", try common.person(ctx, &t.client, inv.get("assignee")));
    try q.add("mentioned_by", try common.person(ctx, &t.client, inv.get("mention") orelse inv.get("mentions")));
    const items = if (inv.on("no-assignee")) try p.fetch(&t.client, q.path.items, Unassigned{}) else try p.fetch(&t.client, q.path.items, null);
    if (selecting) return select.run(ctx, inv, .issue, items, try spec(ctx, &t));
    return p.list(items, shapes.issue_fields, &.{ "number", "state", "title", "labels", "updated_at" });
}

fn issueView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("comments") and p.out != null) return common.usage(ctx, "--comments cannot be combined with --json, --jq, --template or --csv", .{});
    const ref = common.reference(inv.arg(0).?) orelse return common.usage(ctx, "expected an issue number or URL, got \"{s}\"", .{inv.arg(0).?});
    var t = try target.repository(ctx, inv, ref.repo);
    var item = try t.client.getValue(try t.repo.path(ctx.alloc, "/issues/{d}", .{ref.number}));
    if (try common.web(ctx, inv, shape.text(item, "html_url"))) return 0;
    try dependencies(&p, &t, &item, ref.number);
    const code = try p.one(item, shapes.issue_fields);
    if (inv.on("comments")) try comments(ctx, &t, ref.number);
    return code;
}

/// Servers and repositories without dependencies answer 404.
pub fn dependencies(p: *const common.Printer, t: *target.Place, item: *json.Value, n: u64) !void {
    const ctx = p.ctx;
    for ([_][2][]const u8{ .{ "blocked_by", "dependencies" }, .{ "blocks", "blocks" } }) |pair| {
        if (!p.wants(pair[0])) continue;
        const path = try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, pair[1] });
        const probe = try t.client.raw(.GET, path, .{});
        if (probe.status == 404) continue;
        var list: json.Array = .init(ctx.alloc);
        try list.appendSlice(try t.client.listValues(path, std.math.maxInt(u32), null));
        try item.object.put(ctx.alloc, pair[0], .{ .array = list });
    }
}

fn comments(ctx: *Ctx, t: *target.Place, n: u64) !void {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}/comments", .{n});
    const all = try t.client.getValue(path);
    if (all != .array) return;
    for (all.array.items) |c| try ctx.out.print("\n{s}\t{s}\n{s}\n", .{ shape.text(c, "user.login"), shape.text(c, "created_at"), try term.clean(ctx.alloc, shape.text(c, "body"), true) });
}

const PullFilter = struct {
    merged: bool,
    draft: ?bool,
    author: ?[]const u8,
    assignee: ?[]const u8,
    unassigned: bool,
    base: ?[]const u8,
    head: ?[]const u8,
    milestone: ?[]const u8,
    labels: []const []const u8,
    search: ?[]const u8,

    fn any(f: PullFilter) bool {
        return f.merged or f.draft != null or f.author != null or f.assignee != null or f.unassigned or f.base != null or f.head != null or f.milestone != null or f.labels.len > 0 or f.search != null;
    }

    pub fn keep(f: PullFilter, v: json.Value) !bool {
        const eql = std.ascii.eqlIgnoreCase;
        if (f.merged and !shape.on(v, "merged")) return false;
        if (f.draft) |d| if (shape.on(v, "draft") != d) return false;
        if (f.author) |a| if (!eql(shape.text(v, "user.login"), a)) return false;
        if (f.assignee) |a| if (!has(v, "assignees", "login", a)) return false;
        if (f.unassigned and shape.elements(v, "assignees").len > 0) return false;
        if (f.base) |b| if (!std.mem.eql(u8, shape.text(v, "base.ref"), b)) return false;
        if (f.head) |h| {
            const colon = std.mem.indexOfScalar(u8, h, ':');
            if (!std.mem.eql(u8, shapes.headName(v), if (colon) |c| h[c + 1 ..] else h)) return false;
            const from = shapes.headRepository(v);
            if (colon) |c| if (!eql(from[0 .. std.mem.indexOfScalar(u8, from, '/') orelse from.len], h[0..c])) return false;
        }
        if (f.milestone) |m| {
            const id = std.fmt.parseInt(i64, m, 10) catch null;
            const by_id = if (id) |n| shape.at(v, "milestone") == .object and shape.int(v, "milestone.id") == n else false;
            if (!by_id and !eql(shape.text(v, "milestone.title"), m)) return false;
        }
        for (f.labels) |l| if (!has(v, "labels", "name", l)) return false;
        if (f.search) |s| if (std.ascii.findIgnoreCase(shape.text(v, "title"), s) == null and std.ascii.findIgnoreCase(shape.text(v, "body"), s) == null) return false;
        return true;
    }

    fn has(v: json.Value, list: []const u8, key: []const u8, wanted: []const u8) bool {
        for (shape.elements(v, list)) |item| if (std.ascii.eqlIgnoreCase(shape.text(item, key), wanted)) return true;
        return false;
    }
};

fn pullList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "open", "closed", "merged", "all" });
    const sorts = [_][]const u8{ "", "oldest", "recentupdate", "recentclose", "leastupdate", "mostcomment", "leastcomment", "priority" };
    const sort = try common.choice(ctx, inv, "sort", &sorts);
    if (inv.given("assignee") and inv.on("no-assignee")) return common.usage(ctx, "--assignee cannot be combined with --no-assignee", .{});
    const selecting = try select.asked(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    if (try common.web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/pulls", .{}))) return 0;
    const filter: PullFilter = .{
        .merged = std.mem.eql(u8, state, "merged"),
        .draft = if (inv.given("draft")) inv.on("draft") else null,
        .author = try common.person(ctx, &t.client, inv.get("author")),
        .assignee = try common.person(ctx, &t.client, inv.get("assignee")),
        .unassigned = inv.on("no-assignee"),
        .base = inv.get("base"),
        .head = inv.get("head"),
        .milestone = inv.get("milestone"),
        .labels = try common.listed(ctx, inv, "label"),
        .search = inv.get("search"),
    };
    var q = try common.Query.init(ctx, "/repos/{s}/{s}/pulls", .{ t.repo.owner, t.repo.name });
    try q.add("state", if (filter.merged) "closed" else state);
    if (sort.len > 0) try q.add("sort", sort);
    const items = try ctx.alloc.dupe(json.Value, if (filter.any()) try p.fetch(&t.client, q.path.items, filter) else try p.fetch(&t.client, q.path.items, null));
    if (selecting) return select.run(ctx, inv, .pull, items, try spec(ctx, &t));
    // Lists leave out who merged a pull request and its reviews.
    for (items) |*item| {
        const n: u64 = @intCast(shape.int(item.*, "number"));
        if (p.wants("merged_by") and shape.on(item.*, "merged")) item.* = try t.client.getValue(try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}));
        if (p.wantsReviews()) try withReviews(ctx, &t, item, n);
    }
    return p.list(items, shapes.pull_fields, &.{ "number", "state", "title", "head", "updated_at" });
}

fn pullView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("comments") and p.out != null) return common.usage(ctx, "--comments cannot be combined with --json, --jq, --template or --csv", .{});
    const ref = if (inv.arg(0)) |a| common.reference(a) else null;
    var t = try target.repository(ctx, inv, if (ref) |r| r.repo else null);
    const n = if (ref) |r| r.number else try pullOfBranch(ctx, &t, inv.arg(0));
    var item = try t.client.getValue(try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}));
    if (try common.web(ctx, inv, shape.text(item, "html_url"))) return 0;
    try dependencies(&p, &t, &item, n);
    if (p.out == null or p.wantsReviews()) try withReviews(ctx, &t, &item, n);
    const code = try p.one(item, shapes.pull_fields);
    if (inv.on("comments")) try comments(ctx, &t, n);
    return code;
}

fn pullOfBranch(ctx: *Ctx, t: *target.Place, named: ?[]const u8) !u64 {
    const branch = named orelse try git.currentBranch(ctx) orelse return common.usage(ctx, "not on a branch; name a pull request", .{});
    const filter: PullFilter = .{ .merged = false, .draft = null, .author = null, .assignee = null, .unassigned = false, .base = null, .head = branch, .milestone = null, .labels = &.{}, .search = null };
    const path = try t.repo.path(ctx.alloc, "/pulls", .{});
    for ([_][]const u8{ "?state=open", "?state=closed" }) |state| {
        const found = try t.client.listMatching(try std.mem.concat(ctx.alloc, u8, &.{ path, state }), 2, null, filter);
        if (found.len > 1 and std.mem.eql(u8, state, "?state=open")) return ctx.fail("several open pull requests come from {s}; name one by number", .{branch});
        if (found.len > 0) return @intCast(shape.int(found[0], "number"));
    }
    return ctx.fail("no pull request for branch {s}", .{branch});
}

/// Fills in what gt works out from the reviews: who is still asked, which
/// reviews were submitted, and the decision they add up to.
pub fn withReviews(ctx: *Ctx, t: *target.Place, item: *json.Value, n: u64) !void {
    const alloc = ctx.alloc;
    const all = try alloc.dupe(json.Value, try t.client.listValues(try t.repo.path(alloc, "/pulls/{d}/reviews", .{n}), std.math.maxInt(u32), null));
    var submitted: json.Array = .init(alloc);
    var teams: json.Array = .init(alloc);
    for (all) |r| {
        const state = shape.text(r, "state");
        const author = shape.text(r, "user.login");
        const asked = std.mem.eql(u8, state, "REQUEST_REVIEW");
        if (author.len > 0 and !asked and !std.mem.eql(u8, state, "PENDING")) try submitted.append(r);
        const team = shape.at(r, "team");
        if (author.len == 0 and asked and team == .object) {
            for (teams.items) |seen| {
                if (std.mem.eql(u8, shape.text(seen, "name"), shape.text(team, "name"))) break;
            } else try teams.append(team);
        }
    }
    std.mem.sort(json.Value, all, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return shape.int(a, "id") < shape.int(b, "id");
        }
    }.before);
    const latest = try latestReviews(alloc, all, false);
    const decisive = try latestReviews(alloc, all, true);
    var asked: json.Array = .init(alloc);
    var requested = teams.items.len > 0;
    var approved = false;
    var changes = false;
    var official: i64 = 0;
    var fresh: i64 = 0;
    for (latest) |last| {
        if (std.mem.eql(u8, shape.text(last, "state"), "REQUEST_REVIEW")) try asked.append(shape.at(last, "user"));
        const r = for (decisive) |d| {
            if (std.mem.eql(u8, shape.text(d, "user.login"), shape.text(last, "user.login"))) break d;
        } else last;
        if (shape.on(r, "dismissed")) continue;
        const state = shape.text(r, "state");
        if (std.mem.eql(u8, state, "REQUEST_CHANGES")) changes = true;
        if (std.mem.eql(u8, state, "REQUEST_REVIEW")) requested = true;
        if (std.mem.eql(u8, state, "APPROVED")) {
            approved = true;
            if (shape.on(r, "official")) {
                official += 1;
                if (!shape.on(r, "stale")) fresh += 1;
            }
        }
    }
    var decision: []const u8 = if (changes) "changes_requested" else if (approved) "approved" else if (requested) "review_required" else "";
    if (!changes and !std.mem.eql(u8, decision, "review_required")) if (try shortOfApprovals(ctx, t, shape.text(item.*, "base.ref"), official, fresh)) {
        decision = "review_required";
    };
    try item.object.put(alloc, "gt_reviews", .{ .array = submitted });
    try item.object.put(alloc, "gt_decision", shapes.string(decision));
    try item.object.put(alloc, "requested_reviewers", .{ .array = asked });
    try item.object.put(alloc, "requested_reviewers_teams", .{ .array = teams });
}

/// Each reviewer's last review, in the order they first appeared.
fn latestReviews(alloc: Allocator, reviews: []const json.Value, skip_comments: bool) ![]const json.Value {
    var latest: std.ArrayList(json.Value) = .empty;
    next: for (reviews) |r| {
        const author = shape.text(r, "user.login");
        const state = shape.text(r, "state");
        if (author.len == 0 or std.mem.eql(u8, state, "PENDING")) continue;
        if (skip_comments and std.mem.eql(u8, state, "COMMENT")) continue;
        for (latest.items) |*l| if (std.mem.eql(u8, shape.text(l.*, "user.login"), author)) {
            l.* = r;
            continue :next;
        };
        try latest.append(alloc, r);
    }
    return latest.items;
}

fn shortOfApprovals(ctx: *Ctx, t: *target.Place, base: []const u8, official: i64, fresh: i64) !bool {
    if (base.len == 0) return false;
    const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, base)}), .{});
    if (!r.ok()) return false;
    const branch = try t.client.parseValue(r.body);
    const required = shape.int(branch, "required_approvals");
    if (official < required) return true;
    const rule = shape.text(branch, "effective_branch_protection_name");
    if (fresh >= required or rule.len == 0) return false;
    const protection = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branch_protections/{s}", .{try api.escape(ctx.alloc, rule)}), .{});
    return protection.ok() and shape.on(try t.client.parseValue(protection.body), "ignore_stale_approvals");
}

const ReleaseFilter = struct {
    drafts: bool,
    pre: bool,

    pub fn keep(f: ReleaseFilter, v: json.Value) !bool {
        return (f.drafts or !shape.on(v, "draft")) and (f.pre or !shape.on(v, "prerelease"));
    }
};

fn releasedBefore(_: void, a: json.Value, b: json.Value) bool {
    const x = releasedAt(a);
    const y = releasedAt(b);
    return if (x == y) shape.int(a, "id") < shape.int(b, "id") else x < y;
}

fn releasedAt(r: json.Value) i64 {
    const published = shape.text(r, "published_at");
    return term.parseTime(if (published.len > 0 and !shape.on(r, "draft")) published else shape.text(r, "created_at")) orelse 0;
}

/// Everything at `path` that `filter` keeps, for an order the server lacks.
fn everything(client: *api.Client, path: []const u8, filter: anytype) ![]json.Value {
    return if (@TypeOf(filter) == @TypeOf(null)) client.listValues(path, std.math.maxInt(u32), null) else client.listMatching(path, std.math.maxInt(u32), null, filter);
}

fn spec(ctx: *Ctx, t: *const target.Place) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{s}/{s}/{s}", .{ try t.repo.host.webBase(ctx.alloc), t.repo.owner, t.repo.name });
}

fn releaseList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const order = if (inv.given("order")) try common.choice(ctx, inv, "order", &.{ "asc", "desc" }) else "";
    const selecting = try select.asked(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const path = try t.repo.path(ctx.alloc, "/releases", .{});
    const filter: ReleaseFilter = .{ .drafts = !inv.on("exclude-drafts"), .pre = !inv.on("exclude-pre-releases") };
    var items: []const json.Value = undefined;
    if (order.len > 0) {
        const all = try everything(&t.client, path, filter);
        std.mem.sort(json.Value, all, {}, releasedBefore);
        if (std.mem.eql(u8, order, "desc")) std.mem.reverse(json.Value, all);
        try p.hint(all.len);
        items = p.window(all);
    } else items = if (filter.drafts and filter.pre) try p.fetch(&t.client, path, null) else try p.fetch(&t.client, path, filter);
    if (selecting) return select.run(ctx, inv, .release, items, try spec(ctx, &t));
    return p.list(items, shapes.release_fields, &.{ "tag", "title", "draft", "prerelease", "published_at" });
}

fn releaseView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const path = if (inv.arg(0)) |tag| try t.repo.path(ctx.alloc, "/releases/tags/{s}", .{try api.escape(ctx.alloc, tag)}) else try t.repo.path(ctx.alloc, "/releases/latest", .{});
    const item = try t.client.getValue(path);
    if (try common.web(ctx, inv, shape.text(item, "html_url"))) return 0;
    return p.one(item, shapes.release_fields);
}

const RepoFilter = struct {
    archived: ?bool,
    kind: ?[]const u8,
    language: ?[]const u8,
    topics: []const []const u8,
    visibility: ?[]const u8,

    fn any(f: RepoFilter) bool {
        return f.archived != null or f.kind != null or f.language != null or f.topics.len > 0 or f.visibility != null;
    }

    pub fn keep(f: RepoFilter, v: json.Value) !bool {
        const eql = std.ascii.eqlIgnoreCase;
        if (f.archived) |a| if (shape.on(v, "archived") != a) return false;
        if (f.language) |l| if (!eql(shape.text(v, "language"), l)) return false;
        if (f.kind) |k| {
            const fork = shape.on(v, "fork");
            const mirror = shape.on(v, "mirror");
            if (std.mem.eql(u8, k, "fork") and !fork) return false;
            if (std.mem.eql(u8, k, "mirror") and !mirror) return false;
            if (std.mem.eql(u8, k, "source") and (fork or mirror)) return false;
        }
        if (f.visibility) |wanted| {
            const is = if (shape.on(v, "internal")) "internal" else if (shape.on(v, "private")) "private" else "public";
            if (!std.mem.eql(u8, is, wanted)) return false;
        }
        for (f.topics) |t| {
            for (shape.elements(v, "topics")) |have| {
                if (have == .string and eql(have.string, t)) break;
            } else return false;
        }
        return true;
    }
};

fn repoList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("starred") and inv.on("watched")) return common.usage(ctx, "--starred cannot be combined with --watched", .{});
    if (inv.on("archived") and inv.on("no-archived")) return common.usage(ctx, "--archived cannot be combined with --no-archived", .{});
    const mine = inv.on("starred") or inv.on("watched");
    if (inv.arg(0) != null and mine) return common.usage(ctx, "--starred and --watched list your own; leave out the owner", .{});
    const filter: RepoFilter = .{
        .archived = if (inv.on("archived")) true else if (inv.on("no-archived")) false else null,
        .kind = if (inv.given("type")) try common.choice(ctx, inv, "type", &.{ "fork", "source", "mirror" }) else null,
        .language = inv.get("language"),
        .topics = try common.listed(ctx, inv, "topic"),
        .visibility = if (inv.given("visibility")) try common.choice(ctx, inv, "visibility", &.{ "public", "internal", "private" }) else null,
    };
    const selecting = try select.asked(ctx, inv);
    var client = try target.server(ctx, inv);
    const path = if (inv.arg(0)) |owner| owned: {
        const name = try api.escape(ctx.alloc, owner);
        const org = try client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}", .{name}), .{});
        break :owned try std.fmt.allocPrint(ctx.alloc, "/{s}/{s}/repos", .{ if (org.ok()) "orgs" else "users", name });
    } else if (inv.on("starred")) "/user/starred" else if (inv.on("watched")) "/user/subscriptions" else "/user/repos";
    const items = if (filter.any()) try p.fetch(&client, path, filter) else try p.fetch(&client, path, null);
    if (selecting) return select.run(ctx, inv, .repository, items, "");
    return p.list(items, shapes.repository_fields, &.{ "full_name", "description", "updated_at" });
}

fn repoView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, inv.arg(0));
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const branch = inv.get("branch") orelse "";
    var page = shape.text(item, "html_url");
    if (inv.on("web") and branch.len > 0) {
        _ = try t.client.getValue(try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, branch)}));
        page = try std.fmt.allocPrint(ctx.alloc, "{s}/src/branch/{s}", .{ page, try std.mem.replaceOwned(u8, ctx.alloc, try api.escape(ctx.alloc, branch), "%2F", "/") });
    }
    if (try common.web(ctx, inv, page)) return 0;
    const code = try p.one(item, shapes.repository_fields);
    if (p.out == null and !shape.on(item, "empty")) try readme(ctx, &t, branch);
    return code;
}

fn readme(ctx: *Ctx, t: *target.Place, branch: []const u8) !void {
    const ref = if (branch.len > 0) try std.fmt.allocPrint(ctx.alloc, "?ref={s}", .{try api.escape(ctx.alloc, branch)}) else "";
    const path = try t.repo.path(ctx.alloc, "/contents{s}", .{ref});
    const r = try t.client.raw(.GET, path, .{});
    if (!r.ok()) return if (branch.len > 0 or (r.status != 404 and r.status != 403)) t.client.failStatus(.GET, path, r);
    const root = try t.client.parseValue(r.body);
    if (root != .array) return;
    for (root.array.items) |entry| {
        const name = shape.text(entry, "name");
        const stem = name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse name.len];
        if (!std.mem.eql(u8, shape.text(entry, "type"), "file") or !std.ascii.eqlIgnoreCase(stem, "readme")) continue;
        const raw = try t.client.call(.GET, try t.repo.path(ctx.alloc, "/raw/{s}{s}", .{ try api.escape(ctx.alloc, name), ref }), .{ .accept = "*/*" });
        return ctx.out.print("\n{s}\n", .{std.mem.trimEnd(u8, try term.clean(ctx.alloc, raw.body, true), "\n")});
    }
}

const LabelFilter = struct {
    text: []const u8,

    pub fn keep(f: LabelFilter, v: json.Value) !bool {
        return std.ascii.findIgnoreCase(shape.text(v, "name"), f.text) != null or std.ascii.findIgnoreCase(shape.text(v, "description"), f.text) != null;
    }
};

fn byName(_: void, a: json.Value, b: json.Value) bool {
    return std.ascii.lessThanIgnoreCase(shape.text(a, "name"), shape.text(b, "name"));
}

fn byId(_: void, a: json.Value, b: json.Value) bool {
    return shape.int(a, "id") < shape.int(b, "id");
}

fn labelList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const sort = if (inv.given("sort")) try common.choice(ctx, inv, "sort", &.{ "created", "name" }) else "";
    const reversed = inv.given("order") and std.mem.eql(u8, try common.choice(ctx, inv, "order", &.{ "asc", "desc" }), "desc");
    var client: api.Client = undefined;
    var path: []const u8 = undefined;
    var page: []const u8 = undefined;
    if (inv.get("org")) |org| {
        if (inv.given("repo")) return common.usage(ctx, "--org cannot be combined with --repo", .{});
        client = try target.server(ctx, inv);
        path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{try api.escape(ctx.alloc, org)});
        page = try std.fmt.allocPrint(ctx.alloc, "{s}/org/{s}/settings/labels", .{ try client.host.webBase(ctx.alloc), org });
    } else {
        const t = try target.repository(ctx, inv, null);
        client = t.client;
        path = try t.repo.path(ctx.alloc, "/labels", .{});
        page = try t.repo.webUrl(ctx.alloc, "/labels", .{});
    }
    if (try common.web(ctx, inv, page)) return 0;
    const wanted = std.mem.trim(u8, inv.get("search") orelse "", " \t");
    var items: []const json.Value = undefined;
    if (sort.len > 0 or reversed) {
        const all = try everything(&client, path, LabelFilter{ .text = wanted });
        if (std.mem.eql(u8, sort, "name")) std.mem.sort(json.Value, all, {}, byName);
        if (std.mem.eql(u8, sort, "created")) std.mem.sort(json.Value, all, {}, byId);
        if (reversed) std.mem.reverse(json.Value, all);
        try p.hint(all.len);
        items = p.window(all);
    } else items = if (wanted.len > 0) try p.fetch(&client, path, LabelFilter{ .text = wanted }) else try p.fetch(&client, path, null);
    return p.list(items, shapes.label_fields, &.{ "id", "name", "color", "description" });
}

/// The API leaves out a milestone's page.
fn milestonePage(ctx: *Ctx, t: *const target.Place, item: *json.Value) !void {
    if (item.* != .object) return;
    try item.object.put(ctx.alloc, "gt_url", shapes.string(try t.repo.webUrl(ctx.alloc, "/milestone/{d}", .{shape.int(item.*, "id")})));
}

fn milestoneList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    var t = try target.repository(ctx, inv, null);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&t.client, try t.repo.path(ctx.alloc, "/milestones?state={s}", .{state}), null));
    for (items) |*item| try milestonePage(ctx, &t, item);
    return p.list(items, shapes.milestone_fields, &.{ "id", "title", "state", "open_issues", "closed_issues", "due_date" });
}

fn milestoneView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const wanted = inv.arg(0).?;
    var t = try target.repository(ctx, inv, null);
    var item: json.Value = .null;
    if (!inv.on("by-name")) if (std.fmt.parseInt(u64, wanted, 10)) |id| {
        const path = try t.repo.path(ctx.alloc, "/milestones/{d}", .{id});
        const r = try t.client.raw(.GET, path, .{});
        if (r.ok()) item = try t.client.parseValue(r.body) else if (r.status != 404) return t.client.failStatus(.GET, path, r);
    } else |_| {};
    if (item == .null) {
        for (try t.client.listValues(try t.repo.path(ctx.alloc, "/milestones?state=all", .{}), std.math.maxInt(u32), null)) |m| {
            if (!std.ascii.eqlIgnoreCase(shape.text(m, "title"), wanted)) continue;
            if (item != .null) return ctx.fail("several milestones are titled \"{s}\"; use the ID", .{wanted});
            item = m;
        }
        if (item == .null) return ctx.fail("milestone \"{s}\" was not found", .{wanted});
    }
    try milestonePage(ctx, &t, &item);
    if (try common.web(ctx, inv, shape.text(item, "gt_url"))) return 0;
    return p.one(item, shapes.milestone_fields);
}

const OrgFilter = struct {
    text: []const u8,

    pub fn keep(f: OrgFilter, v: json.Value) !bool {
        return std.ascii.findIgnoreCase(shape.text(v, "name"), f.text) != null or std.ascii.findIgnoreCase(shape.text(v, "full_name"), f.text) != null;
    }
};

fn orgList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("all") and inv.given("username")) return common.usage(ctx, "--all cannot be combined with --username", .{});
    const query = inv.get("query") orelse "";
    if (query.len > 0 and !inv.on("all")) return common.usage(ctx, "--query requires --all", .{});
    var client = try target.server(ctx, inv);
    const path = if (inv.get("username")) |u| try std.fmt.allocPrint(ctx.alloc, "/users/{s}/orgs", .{try api.escape(ctx.alloc, u)}) else if (inv.on("all")) "/orgs" else "/user/orgs";
    const items = if (query.len > 0) try p.fetch(&client, path, OrgFilter{ .text = query }) else try p.fetch(&client, path, null);
    return p.list(items, shapes.organization_fields, &.{ "name", "full_name", "visibility", "description" });
}

fn sshKeyList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/user/keys", null), shapes.ssh_key_fields, &.{ "id", "title", "fingerprint", "created_at" });
}

fn gpgKeyList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/user/gpg_keys", null), shapes.gpg_key_fields, &.{ "id", "key_id", "emails", "created_at", "expires_at" });
}

fn notificationList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const range = try common.range(ctx, inv);
    const given = try common.listed(ctx, inv, "status");
    const statuses: []const []const u8 = if (given.len > 0) given else &.{ "unread", "pinned" };
    for (statuses) |s| if (!surface.contains(&.{ "unread", "read", "pinned" }, s)) return common.usage(ctx, "--status takes unread, read, pinned, not \"{s}\"", .{s});
    const types = try common.listed(ctx, inv, "type");
    for (types) |s| if (!surface.contains(&.{ "issue", "pull", "commit", "repository" }, s)) return common.usage(ctx, "--type takes issue, pull, commit, repository, not \"{s}\"", .{s});
    if (inv.on("all-accounts")) return accountNotifications(ctx, inv, &p, range, statuses, types);
    var client: api.Client = undefined;
    var q: common.Query = undefined;
    if (inv.on("this-repo") or inv.given("repo")) {
        const t = try target.repository(ctx, inv, null);
        client = t.client;
        q = try .init(ctx, "/repos/{s}/{s}/notifications", .{ t.repo.owner, t.repo.name });
    } else {
        client = try target.server(ctx, inv);
        q = try .init(ctx, "/notifications", .{});
    }
    const items = try inbox(ctx, &p, &client, &q, range, statuses, types);
    return p.list(items, shapes.notification_fields, &.{ "id", "repository", "type", "state", "title" });
}

fn inbox(ctx: *Ctx, p: *const common.Printer, client: *api.Client, q: *common.Query, range: common.Range, statuses: []const []const u8, types: []const []const u8) ![]json.Value {
    try q.add("since", range.since);
    try q.add("before", range.until);
    for (statuses) |s| try q.add("status-types", s);
    for (types) |s| try q.add("subject-type", s);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(client, q.path.items, null));
    const host = try client.host.webBase(ctx.alloc);
    const user = try target.me(ctx, client);
    for (items) |*item| if (item.* == .object) {
        try item.object.put(ctx.alloc, "gt_host", shapes.string(host));
        try item.object.put(ctx.alloc, "gt_user", shapes.string(user));
    };
    return items;
}

fn updatedLast(_: void, a: json.Value, b: json.Value) bool {
    return (term.parseTime(shape.text(a, "updated_at")) orelse 0) > (term.parseTime(shape.text(b, "updated_at")) orelse 0);
}

/// Every stored login's inbox. One that fails does not hide the others.
fn accountNotifications(ctx: *Ctx, inv: *const Invocation, p: *const common.Printer, range: common.Range, statuses: []const []const u8, types: []const []const u8) !u8 {
    for ([_][]const u8{ "repo", "this-repo", "page" }) |f| if (inv.given(f)) return common.usage(ctx, "--all-accounts cannot be combined with --{s}", .{f});
    if (ctx.getenv("GITEA_TOKEN")) |token| if (token.len > 0) return common.usage(ctx, "--all-accounts cannot be combined with GITEA_TOKEN", .{});
    const cfg = try config.load(ctx);
    var all: std.ArrayList(json.Value) = .empty;
    var tried: usize = 0;
    var failed: usize = 0;
    for (cfg.hosts) |h| {
        if (target.instance(ctx, inv)) |url| if (!try target.names(ctx, h, url)) continue;
        if (inv.get("user")) |u| if (!std.ascii.eqlIgnoreCase(h.user orelse "", u)) continue;
        tried += 1;
        const items = accountInbox(ctx, p, cfg, h, range, statuses, types) catch |e| switch (e) {
            error.Reported, error.AuthRequired => {
                failed += 1;
                try ctx.err.print("{s} on {s}: failed\n", .{ h.user orelse "", h.name });
                continue;
            },
            else => return e,
        };
        try all.appendSlice(ctx.alloc, items);
    }
    if (tried == 0) {
        try ctx.err.writeAll("no login matches; run `smith auth login`\n");
        return error.AuthRequired;
    }
    if (failed == tried) return 1;
    std.mem.sort(json.Value, all.items, {}, updatedLast);
    if (all.items.len > p.limit) try common.warn(ctx, "More notifications exist; raise --limit to list them", .{});
    const code = try p.list(all.items[0..@min(all.items.len, p.limit)], shapes.notification_fields, &.{ "host", "user", "id", "repository", "type", "state", "title" });
    return if (failed > 0) 1 else code;
}

fn accountInbox(ctx: *Ctx, p: *const common.Printer, cfg: config.Config, stored: config.Host, range: common.Range, statuses: []const []const u8, types: []const []const u8) ![]json.Value {
    const h = try target.withToken(ctx, cfg, stored);
    if (h.token == null) return error.AuthRequired;
    var client = try api.Client.init(ctx, h);
    var q: common.Query = try .init(ctx, "/notifications", .{});
    return inbox(ctx, p, &client, &q, range, statuses, types);
}

fn searchRepos(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.given("order") and !inv.given("sort")) return common.usage(ctx, "--order requires --sort", .{});
    var q = try common.Query.init(ctx, "/repos/search", .{});
    try q.add("q", try std.mem.join(ctx.alloc, " ", inv.positionals));
    try q.add("includeDesc", "true");
    if (inv.on("topic")) try q.add("topic", "true");
    if (inv.given("private")) try q.add("is_private", if (inv.on("private")) "true" else "false");
    if (inv.given("archived")) try q.add("archived", if (inv.on("archived")) "true" else "false");
    if (inv.given("type")) try q.add("mode", try common.choice(ctx, inv, "type", &.{ "fork", "source", "mirror" }));
    if (inv.given("sort")) {
        try q.add("sort", try common.choice(ctx, inv, "sort", &.{ "alpha", "created", "updated", "size", "stars", "forks", "id" }));
        try q.add("order", try common.choice(ctx, inv, "order", &.{ "asc", "desc" }));
    }
    var client = try target.server(ctx, inv);
    if (inv.get("owner")) |owner| {
        const user = try client.getValue(try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{try api.escape(ctx.alloc, owner)}));
        try q.add("uid", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(user, "id")}));
        try q.add("exclusive", "true");
    }
    if (!inv.given("sort")) {
        const user = try client.getValue("/user");
        try q.add("priority_owner_id", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(user, "id")}));
    }
    const upto = (std.math.mul(u32, p.limit, p.page) catch return common.usage(ctx, "--page is too large", .{})) + 1;
    const found = try client.listValues(q.path.items, upto, "data");
    try p.hint(found.len);
    return p.list(p.window(found), shapes.repository_fields, &.{ "full_name", "description", "updated_at" });
}

const Scope = struct { client: api.Client, path: []const u8 };

fn actionsScope(ctx: *Ctx, inv: *const Invocation, comptime what: []const u8) !Scope {
    if (inv.given("org") and inv.given("repo")) return common.usage(ctx, "--org cannot be combined with --repo", .{});
    if (inv.on("global")) return common.usage(ctx, "Forgejo has no variables for the whole server", .{});
    if (inv.on("account")) {
        if (inv.given("org") or inv.given("repo")) return common.usage(ctx, "--account cannot be combined with --org or --repo", .{});
        return .{ .client = try target.server(ctx, inv), .path = "/user/actions/" ++ what };
    }
    if (inv.get("org")) |org| return .{
        .client = try target.server(ctx, inv),
        .path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/actions/" ++ what, .{try api.escape(ctx.alloc, org)}),
    };
    const t = try target.repository(ctx, inv, null);
    return .{ .client = t.client, .path = try t.repo.path(ctx.alloc, "/actions/" ++ what, .{}) };
}

fn secretList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "secrets");
    return p.list(try p.fetch(&s.client, s.path, null), shapes.secret_fields, &.{ "name", "created_at" });
}

fn variableList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "variables");
    return p.list(try p.fetch(&s.client, s.path, null), shapes.variable_fields, &.{ "name", "value" });
}

fn variableGet(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "variables");
    const item = try s.client.getValue(try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ s.path, try api.escape(ctx.alloc, inv.arg(0).?) }));
    if (p.out != null) return p.one(item, shapes.variable_fields);
    try ctx.out.print("{s}\n", .{shape.text(item, "data")});
    return 0;
}

/// Compile-time check that every field gt prints for a command has a source.
fn covers(comptime path: []const u8, comptime fields: []const Field) void {
    @setEvalBranchQuota(200_000);
    const recorded: surface.Surface = @import("gt.zon");
    for (recorded.find(path).?.json) |name| if (!shape.has(fields, name)) @compileError(path ++ " lacks " ++ name);
}

comptime {
    covers("issue list", shapes.issue_fields);
    covers("issue view", shapes.issue_fields);
    covers("pr list", shapes.pull_fields);
    covers("pr view", shapes.pull_fields);
    covers("release list", shapes.release_fields);
    covers("release view", shapes.release_fields);
    covers("repo list", shapes.repository_fields);
    covers("repo view", shapes.repository_fields);
    covers("label list", shapes.label_fields);
    covers("milestone list", shapes.milestone_fields);
    covers("milestone view", shapes.milestone_fields);
    covers("org list", shapes.organization_fields);
    covers("ssh-key list", shapes.ssh_key_fields);
    covers("gpg-key list", shapes.gpg_key_fields);
    covers("notification list", shapes.notification_fields);
    covers("search repo", shapes.repository_fields);
    covers("secret list", shapes.secret_fields);
    covers("variable list", shapes.variable_fields);
    covers("variable get", shapes.variable_fields);
}
