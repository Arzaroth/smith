//! fj's pull requests.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const common = @import("fj_common.zig");
const form = @import("fj_form.zig");
const issue = @import("fj_issue.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const base_flags = [_][]const u8{ "host", "remote" };

pub const answers = [_]Tool.Answer{
    .{ .path = "pr assign", .takes = &(base_flags ++ .{"pr"}), .run = assign },
    .{ .path = "pr block add", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr block list", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr block remove", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr browse", .takes = &base_flags, .run = browse },
    .{ .path = "pr checkout", .takes = &(base_flags ++ .{ "branch-name", "ssh", "identity-file" }), .run = checkout },
    .{ .path = "pr close", .takes = &(base_flags ++ .{"with-msg"}), .run = close },
    .{ .path = "pr comment", .takes = &(base_flags ++ .{"body-file"}), .run = comment },
    .{ .path = "pr create", .takes = &(base_flags ++ .{ "repo", "base", "head", "body", "body-file", "autofill", "fill", "web", "agit", "milestone" }), .run = create },
    .{ .path = "pr depend add", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr depend list", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr depend remove", .takes = &(base_flags ++ .{"pr"}), .run = link },
    .{ .path = "pr edit body", .takes = &base_flags, .run = editBody },
    .{ .path = "pr edit comment", .takes = &base_flags, .run = editComment },
    .{ .path = "pr edit labels", .takes = &(base_flags ++ .{ "add", "rm" }), .run = editLabels },
    .{ .path = "pr edit milestone", .takes = &(base_flags ++ .{"unset"}), .run = editMilestone },
    .{ .path = "pr edit title", .takes = &base_flags, .run = editTitle },
    .{ .path = "pr merge", .takes = &(base_flags ++ .{ "method", "delete", "title", "message" }), .run = merge },
    .{ .path = "pr review", .takes = &base_flags, .run = reviews },
    .{ .path = "pr review list", .takes = &(base_flags ++ .{ "comments", "all" }), .run = reviews },
    .{ .path = "pr review request", .takes = &(base_flags ++ .{"team"}), .run = requestReview },
    .{ .path = "pr search", .takes = &(base_flags ++ issue.search_flags), .run = search },
    .{ .path = "pr status", .takes = &(base_flags ++ .{"wait"}), .run = status },
    .{ .path = "pr unassign", .takes = &(base_flags ++ .{"pr"}), .run = unassign },
    .{ .path = "pr view", .takes = &base_flags, .run = view },
    .{ .path = "pr view assignees", .takes = &base_flags, .run = viewAssignees },
    .{ .path = "pr view body", .takes = &base_flags, .run = view },
    .{ .path = "pr view comment", .takes = &base_flags, .run = viewComment },
    .{ .path = "pr view comments", .takes = &base_flags, .run = viewComments },
    .{ .path = "pr view commits", .takes = &(base_flags ++ .{"oneline"}), .run = viewCommits },
    .{ .path = "pr view diff", .takes = &(base_flags ++ .{ "patch", "editor" }), .run = viewDiff },
    .{ .path = "pr view files", .takes = &base_flags, .run = viewFiles },
    .{ .path = "pr view labels", .takes = &base_flags, .run = viewLabels },
};

pub const refusals = [_]Tool.Refusal{};

const max = std.math.maxInt(u32);

/// The pull request an invocation names before its subcommand, or first; the
/// clone's own when it names none.
fn named(ctx: *Ctx, inv: *const Invocation) !common.Issue {
    return numbered(ctx, inv, lead(inv));
}

/// Commands below one that takes a pull request have it in `leads`.
fn lead(inv: *const Invocation) ?[]const u8 {
    if (inv.leads.len > 0) return inv.leads[0];
    for ([_][]const u8{ "pr edit ", "pr view ", "pr review " }) |group| if (std.mem.startsWith(u8, inv.path(), group)) return null;
    return inv.arg(0);
}

fn numbered(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !common.Issue {
    if (arg) |a| return common.issue(ctx, inv, a);
    var t = try common.repository(ctx, inv, null);
    const pr = try guess(ctx, &t.client, t.repo) orelse return ctx.fail("could not guess pull request number, please specify", .{});
    const n = shape.int(pr, "number");
    if (n <= 0) return ctx.fail("invalid pull request number", .{});
    return .{ .client = t.client, .repo = baseRepo(t.repo, pr), .number = @intCast(n) };
}

const Pull = struct { at: common.Issue, item: json.Value };

fn fetched(ctx: *Ctx, inv: *const Invocation) !Pull {
    var at = try named(ctx, inv);
    return fetch(ctx, &at);
}

fn fetch(ctx: *Ctx, at: *common.Issue) !Pull {
    const item = try at.client.getValue(try pullPath(at, ctx, "", .{}));
    at.repo = baseRepo(at.repo, item);
    return .{ .at = at.*, .item = item };
}

fn pullPath(at: *const common.Issue, ctx: *Ctx, comptime suffix: []const u8, args: anytype) ![]const u8 {
    return at.repo.path(ctx.alloc, "/pulls/{d}" ++ suffix, .{at.number} ++ args);
}

/// The repository a pull request is in, which a clone of a fork is not.
fn baseRepo(r: repo.Repo, pr: json.Value) repo.Repo {
    return sameServer(r, shape.at(pr, "base.repo")) orelse r;
}

fn sameServer(r: repo.Repo, repository: json.Value) ?repo.Repo {
    const owner = shape.text(repository, "owner.login");
    const name = shape.text(repository, "name");
    if (!common.segment(owner) or !common.segment(name)) return null;
    return .{ .host = r.host, .owner = owner, .name = name, .remote = r.remote };
}

/// The pull request of the branch the current one is pushed to: into the
/// default branch, here or upstream, then into any other.
fn guess(ctx: *Ctx, client: *api.Client, r: repo.Repo) !?json.Value {
    const branch = try git.currentBranch(ctx) orelse return null;
    const merges = try git.capture(ctx, &.{ "config", "--get", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.merge", .{branch}) }) orelse return null;
    if (std.mem.startsWith(u8, merges, "refs/for/")) {
        const topic = merges["refs/for/".len..];
        const slash = std.mem.indexOfScalar(u8, topic, '/') orelse return null;
        const user = try std.ascii.allocLowerString(ctx.alloc, shape.text(try client.getValue("/user"), "login"));
        return between(ctx, client, r, topic[0..slash], try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ user, topic[slash + 1 ..] }));
    }
    if (!std.mem.startsWith(u8, merges, "refs/heads/")) return null;
    const head = merges["refs/heads/".len..];
    const here = try client.getValue(try r.path(ctx.alloc, "", .{}));
    const default = shape.text(here, "default_branch");
    if (try between(ctx, client, r, default, head)) |pr| return pr;
    const upstream = sameServer(r, shape.at(here, "parent"));
    const from_fork = try std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ shape.text(here, "full_name"), head });
    if (upstream) |up| if (try between(ctx, client, up, default, from_fork)) |pr| return pr;
    if (try intoAnyBranch(ctx, client, r, head)) |pr| return pr;
    return if (upstream) |up| intoAnyBranch(ctx, client, up, from_fork) else null;
}

fn intoAnyBranch(ctx: *Ctx, client: *api.Client, r: repo.Repo, head: []const u8) !?json.Value {
    for (try client.listValues(try r.path(ctx.alloc, "/branches", .{}), max, null)) |b|
        if (try between(ctx, client, r, shape.text(b, "name"), head)) |pr| return pr;
    return null;
}

fn between(ctx: *Ctx, client: *api.Client, r: repo.Repo, base: []const u8, head: []const u8) !?json.Value {
    const path = try r.path(ctx.alloc, "/pulls/{s}/{s}", .{ try api.escape(ctx.alloc, base), try api.escape(ctx.alloc, head) });
    const answer = try client.raw(.GET, path, .{});
    if (answer.status == 404) return null;
    if (!answer.ok()) return client.failStatus(.GET, path, answer);
    return try client.parseValue(answer.body);
}

fn search(ctx: *Ctx, inv: *const Invocation) !u8 {
    return issue.search(ctx, inv, "pulls", "pull request");
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return show(ctx, &at);
}

pub fn show(ctx: *Ctx, given: *common.Issue) !u8 {
    var p = try fetch(ctx, given);
    const repository = try p.at.client.getValue(try p.at.repo.path(ctx.alloc, "", .{}));
    var added: i64 = 0;
    var deleted: i64 = 0;
    for (try p.at.client.listValues(try pullPath(&p.at, ctx, "/files", .{}), max, null)) |f| {
        added += shape.int(f, "additions");
        deleted += shape.int(f, "deletions");
    }

    const title = try render.line(ctx, p.item, "title");
    const plain = undrafted(title);
    const state = if (!std.mem.eql(u8, shape.text(p.item, "state"), "closed"))
        (if (plain.len < title.len) "Draft" else "Open")
    else if (shape.on(p.item, "merged")) "Merged" else "Closed";
    try ctx.out.print("{s} #{d}\nBy {s} \u{2014} {s} \u{2014} +{d} -{d}\n", .{ plain, shape.int(p.item, "number"), try render.line(ctx, p.item, "user.login"), state, added, deleted });
    const base = try render.line(ctx, p.item, "base.label");
    const label = try render.line(ctx, p.item, "head.label");
    const head_repo = try render.line(ctx, p.item, "head.repo.full_name");
    if (label.len == 0 or head_repo.len == 0) {
        try ctx.out.print("Into `{s}`\n", .{base});
    } else if (std.mem.eql(u8, head_repo, shape.text(p.item, "base.repo.full_name"))) {
        try ctx.out.print("From `{s}` into `{s}`\n", .{ label, base });
    } else try ctx.out.print("From `{s}:{s}` into `{s}`\n", .{ head_repo, label, base });
    try render.labels(ctx, p.item);
    const body = shape.text(p.item, "body");
    if (std.mem.trim(u8, body, " \t\r\n").len > 0) {
        try ctx.out.writeByte('\n');
        try issue.quoted(ctx, body);
    }
    try ctx.out.writeByte('\n');
    try render.archived(ctx, repository);
    try ctx.out.print("{d} comments\n", .{shape.int(p.item, "comments")});
    return 0;
}

fn undrafted(title: []const u8) []const u8 {
    for ([_][]const u8{ "WIP: ", "WIP:" }) |prefix| if (std.mem.startsWith(u8, title, prefix)) return title[prefix.len..];
    return title;
}

fn viewLabels(ctx: *Ctx, inv: *const Invocation) !u8 {
    try render.labels(ctx, (try fetched(ctx, inv)).item);
    return 0;
}

fn viewAssignees(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return issue.viewAssignees(ctx, &at);
}

fn viewComments(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return issue.viewComments(ctx, &at);
}

fn viewComment(ctx: *Ctx, inv: *const Invocation) !u8 {
    const n = try issue.index(ctx, inv.arg(0).?);
    var at = try named(ctx, inv);
    return issue.viewComment(ctx, &at, n);
}

fn viewDiff(ctx: *Ctx, inv: *const Invocation) !u8 {
    var p = try fetched(ctx, inv);
    const ext = if (inv.given("patch")) "patch" else "diff";
    const diff = (try p.at.client.call(.GET, try pullPath(&p.at, ctx, ".{s}", .{ext}), .{ .accept = "*/*" })).body;
    if (inv.given("editor")) {
        const left = try issue.edit(ctx, try std.mem.concat(ctx.alloc, u8, &.{ "fj.", ext }), diff);
        if (!std.mem.eql(u8, left, diff)) try ctx.err.writeAll("changes made to the diff will not persist\n");
        return 0;
    }
    try ctx.out.print("{s}\n", .{if (ctx.stdout_tty) try term.clean(ctx.alloc, diff, true) else diff});
    return 0;
}

const Changes = struct { added: usize = 1, deleted: usize = 1 };

/// How wide the counts of a list are.
fn widths(items: []const json.Value, comptime prefix: []const u8) Changes {
    var out: Changes = .{};
    for (items) |i| {
        out.added = @max(out.added, std.fmt.count("{d}", .{shape.int(i, prefix ++ "additions")}));
        out.deleted = @max(out.deleted, std.fmt.count("{d}", .{shape.int(i, prefix ++ "deletions")}));
    }
    return out;
}

fn counts(ctx: *Ctx, item: json.Value, comptime prefix: []const u8, w: Changes) !void {
    try ctx.out.print("+{[a]d: <[aw]} -{[d]d: <[dw]} ", .{
        .a = @as(u64, @intCast(@max(shape.int(item, prefix ++ "additions"), 0))),
        .aw = w.added,
        .d = @as(u64, @intCast(@max(shape.int(item, prefix ++ "deletions"), 0))),
        .dw = w.deleted,
    });
}

fn viewFiles(ctx: *Ctx, inv: *const Invocation) !u8 {
    var p = try fetched(ctx, inv);
    const files = try p.at.client.listValues(try pullPath(&p.at, ctx, "/files", .{}), max, null);
    const w = widths(files, "");
    for (files) |f| {
        try counts(ctx, f, "", w);
        try ctx.out.print("{s}\n", .{try render.line(ctx, f, "filename")});
    }
    return 0;
}

fn viewCommits(ctx: *Ctx, inv: *const Invocation) !u8 {
    var p = try fetched(ctx, inv);
    const commits = try p.at.client.listValues(try pullPath(&p.at, ctx, "/commits?files=false", .{}), max, null);
    const w = widths(commits, "stats.");
    for (commits) |c| {
        const sha = shape.text(c, "sha");
        const message = try term.clean(ctx.alloc, try std.mem.replaceOwned(u8, ctx.alloc, shape.text(c, "commit.message"), "\r\n", "\n"), true);
        var lines = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, message, "\n")) message[0 .. message.len - 1] else message, '\n');
        if (inv.on("oneline")) {
            try ctx.out.print("{s} ", .{sha[0..@min(7, sha.len)]});
            try counts(ctx, c, "stats.", w);
            try ctx.out.print("{s}\n", .{lines.first()});
            continue;
        }
        const at = shape.text(c, "created");
        const month = try issue.shortMonth(ctx, at);
        const zone = at[std.mem.lastIndexOfAny(u8, at, "Zz+-").?..];
        const offset = if (zone.len == 6) try std.mem.concat(ctx.alloc, u8, &.{ zone[0..3], zone[4..6] }) else "+0000";
        try ctx.out.print("commit {s} (+{d}, -{d})\nAuthor: {s} <{s}>\nDate:   {s} {s} {s} {s} {s} {s}\n\n", .{
            sha,                                           shape.int(c, "stats.additions"),                shape.int(c, "stats.deletions"),
            try render.line(ctx, c, "commit.author.name"), try render.line(ctx, c, "commit.author.email"), weekday(at),
            month,                                         at[8..10],                                      at[11..19],
            at[0..4],                                      offset,
        });
        while (lines.next()) |line| try ctx.out.print("    {s}\n", .{line});
        try ctx.out.writeByte('\n');
    }
    return 0;
}

/// The day a time that parses falls on in its own zone.
fn weekday(at: []const u8) []const u8 {
    var buf: [20]u8 = undefined;
    const day = @divFloor(term.parseTime(std.fmt.bufPrint(&buf, "{s}T00:00:00Z", .{at[0..10]}) catch unreachable).?, std.time.s_per_day);
    return ([_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" })[@intCast(@mod(day, 7))];
}

/// How long `pr status --wait` sleeps first; each wait is half as long again.
pub var first_wait_ms: i64 = 5000;

fn status(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    var wait = first_wait_ms;
    while (true) {
        const p = try fetch(ctx, &at);
        const merged = shape.on(p.item, "merged");
        const checks: []json.Value = if (merged) &.{} else try at.client.listValues(try at.repo.path(ctx.alloc, "/commits/{s}/status", .{shape.text(p.item, "head.sha")}), max, "statuses");
        std.mem.sort(json.Value, checks, {}, struct {
            fn before(_: void, a: json.Value, b: json.Value) bool {
                return std.mem.lessThan(u8, shape.text(a, "context"), shape.text(b, "context"));
            }
        }.before);
        const pending = for (checks) |c| {
            if (std.mem.eql(u8, shape.text(c, "status"), "pending")) break true;
        } else false;
        if (inv.given("wait")) {
            try ctx.out.writeByte('.');
            try ctx.out.flush();
            if (pending) {
                try ctx.io.sleep(.fromMilliseconds(wait), .awake);
                wait = @divTrunc(wait * 3, 2);
                continue;
            }
        }
        try showStatus(ctx, p.item, checks);
        return 0;
    }
}

fn showStatus(ctx: *Ctx, pr: json.Value, checks: []const json.Value) !void {
    if (shape.on(pr, "merged")) return ctx.out.print("Merged by {s} on {s}\n", .{ try render.line(ctx, pr, "merged_by.login"), try issue.longTime(ctx, shape.text(pr, "merged_at"), true) });
    try ctx.out.writeAll(if (std.mem.eql(u8, shape.text(pr, "state"), "closed"))
        "Closed \u{2014} Reopen to merge\n"
    else if (std.mem.startsWith(u8, shape.text(pr, "title"), "WIP:"))
        "Draft \u{2014} Can't merge draft PR\n"
    else if (shape.on(pr, "mergeable")) "Open \u{2014} Can be merged\n" else "Open \u{2014} Merge conflicts\n");
    for (checks) |c| {
        const state = try render.line(ctx, c, "status");
        const name = if (state.len == 0) "Unknown" else try std.fmt.allocPrint(ctx.alloc, "{c}{s}", .{ std.ascii.toUpper(state[0]), state[1..] });
        try ctx.out.print("- {s} \u{2014} {s}\n", .{ name, try render.line(ctx, c, "context") });
    }
}

fn forIssueWrite(ctx: *Ctx, inv: *const Invocation, arg: ?[]const u8) !common.Issue {
    var at = try numbered(ctx, inv, arg);
    if (arg != null) {
        const item = try at.client.getValue(try pullPath(&at, ctx, "", .{}));
        if (shape.int(item, "number") != at.number) return ctx.fail("the server did not return the selected pull request", .{});
    }
    return at;
}

fn assign(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try forIssueWrite(ctx, inv, inv.get("pr"));
    return issue.assign(ctx, &at, inv.positionals);
}

fn unassign(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try forIssueWrite(ctx, inv, inv.get("pr"));
    return issue.unassign(ctx, &at, inv.positionals);
}

fn link(ctx: *Ctx, inv: *const Invocation) !u8 {
    const targets = try issue.readTargets(ctx, inv.positionals);
    var at = try forIssueWrite(ctx, inv, inv.get("pr"));
    return issue.link(ctx, inv, &at, targets);
}

fn editTitle(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try forIssueWrite(ctx, inv, lead(inv));
    return issue.editTitle(ctx, inv, &at);
}

fn editBody(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try forIssueWrite(ctx, inv, lead(inv));
    return issue.editBody(ctx, inv, &at);
}

fn editComment(ctx: *Ctx, inv: *const Invocation) !u8 {
    _ = try issue.index(ctx, inv.arg(0).?);
    var at = try forIssueWrite(ctx, inv, lead(inv));
    return issue.editComment(ctx, inv, &at);
}

fn editLabels(ctx: *Ctx, inv: *const Invocation) !u8 {
    var p = try fetched(ctx, inv);
    return issue.editLabels(ctx, inv, &p.at);
}

fn editMilestone(ctx: *Ctx, inv: *const Invocation) !u8 {
    try issue.milestoneOrUnset(ctx, inv);
    var p = try fetched(ctx, inv);
    return issue.editMilestone(ctx, inv, &p.at, "pulls");
}

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try forIssueWrite(ctx, inv, lead(inv));
    return issue.close(ctx, inv, &at);
}

fn comment(ctx: *Ctx, inv: *const Invocation) !u8 {
    try issue.exclusive(ctx, "a comment", inv.arg(1) != null, "--body-file", inv.given("body-file"));
    var at = try forIssueWrite(ctx, inv, lead(inv));
    return issue.comment(ctx, inv, &at);
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    try ctx.openBrowser(shape.text((try fetched(ctx, inv)).item, "html_url"));
    return 0;
}

const Method = struct { given: []const u8, sent: []const u8, titled: bool = true };
const methods = [_]Method{
    .{ .given = "merge", .sent = "merge" },
    .{ .given = "rebase", .sent = "rebase", .titled = false },
    .{ .given = "rebase-merge", .sent = "rebase-merge" },
    .{ .given = "squash", .sent = "squash" },
    .{ .given = "manual", .sent = "manually-merged", .titled = false },
    .{ .given = "fast-forward-only", .sent = "fast-forward-only", .titled = false },
};

fn merge(ctx: *Ctx, inv: *const Invocation) !u8 {
    const wanted = try issue.choice(ctx, inv, "method", &.{ "merge", "rebase", "rebase-merge", "squash", "manual", "fast-forward-only" });
    var p = try fetched(ctx, inv);
    const name = wanted orelse default: {
        const style = shape.text(try p.at.client.getValue(try p.at.repo.path(ctx.alloc, "", .{})), "default_merge_style");
        break :default if (style.len > 0) style else "merge";
    };
    const method: Method = for (methods) |m| {
        if (std.mem.eql(u8, m.given, name)) break m;
    } else .{ .given = name, .sent = name };
    if (inv.given("title") and !method.titled) return ctx.fail("{s} does not support commit title", .{method.given});
    const message = try std.fmt.allocPrint(ctx.alloc, "Reviewed-on: {s}", .{shape.text(p.item, "html_url")});
    try p.at.client.sendNoContent(.POST, try pullPath(&p.at, ctx, "/merge", .{}), .{
        .Do = method.sent,
        .MergeMessageField = try issue.typed(ctx, inv, "message", message) orelse message,
        .MergeTitleField = inv.get("title"),
        .delete_branch_after_merge = inv.given("delete"),
    });
    try ctx.out.print("Merged PR #{d} \\\"{s}\\\" into `{s}`\n", .{ p.at.number, try render.line(ctx, p.item, "title"), try render.line(ctx, p.item, "base.label") });
    return 0;
}

fn reviews(ctx: *Ctx, inv: *const Invocation) !u8 {
    var p = try fetched(ctx, inv);
    const items = try p.at.client.listValues(try pullPath(&p.at, ctx, "/reviews", .{}), max, null);
    if (items.len == 0) {
        try ctx.out.writeAll("No reviews.\n");
        return 0;
    }
    var first = true;
    for (items) |r| {
        const outdated = shape.on(r, "stale") or shape.on(r, "dismissed");
        if ((outdated and !inv.given("all")) or std.mem.eql(u8, shape.text(r, "state"), "REQUEST_REVIEW")) continue;
        if (!first) try ctx.out.writeByte('\n');
        first = false;
        try showReview(ctx, r);
        if (inv.given("comments")) try reviewComments(ctx, &p.at, shape.int(r, "id"));
    }
    if (first) try ctx.out.writeAll("Only stale or dismissed reviews, use --all to display them.\n");
    return 0;
}

fn showReview(ctx: *Ctx, r: json.Value) !void {
    const kinds = [_][2][]const u8{ .{ "APPROVED", "Approved" }, .{ "REQUEST_CHANGES", "Changes requested" }, .{ "COMMENT", "Comment" }, .{ "PENDING", "Pending Review" } };
    const kind = for (kinds) |k| {
        if (std.mem.eql(u8, k[0], shape.text(r, "state"))) break k[1];
    } else "Unknown";
    const login = try render.line(ctx, r, "user.login");
    const team = try render.line(ctx, r, "team.name");
    const updated = shape.text(r, "updated_at");
    const n = shape.int(r, "comments_count");
    try ctx.out.print("{s} by {s}\n{d} comment{s}, made on {s} {s}\n", .{
        kind,
        if (login.len > 0) login else if (team.len > 0) team else "???",
        n,
        if (n == 1) "" else "s",
        try issue.longTime(ctx, if (updated.len > 0) updated else shape.text(r, "submitted_at"), false),
        if (shape.on(r, "stale")) "(stale)" else if (shape.on(r, "dismissed")) "(dismissed)" else "",
    });
    const body = shape.text(r, "body");
    if (std.mem.trim(u8, body, " \t\r\n").len > 0) try issue.quoted(ctx, body);
}

const Line = struct {
    path: []const u8,
    position: i64,
    item: json.Value,

    fn before(_: void, a: Line, b: Line) bool {
        return switch (std.mem.order(u8, a.path, b.path)) {
            .lt => true,
            .gt => false,
            .eq => a.position < b.position,
        };
    }

    fn same(a: Line, b: Line) bool {
        return a.position == b.position and std.mem.eql(u8, a.path, b.path);
    }
};

/// A review's comments by the line they are on.
fn reviewComments(ctx: *Ctx, at: *common.Issue, review: i64) !void {
    const found = try at.client.getValue(try pullPath(at, ctx, "/reviews/{d}/comments", .{review}));
    if (found != .array) return;
    var lines: std.ArrayList(Line) = .empty;
    for (found.array.items) |c| {
        if (std.mem.trim(u8, shape.text(c, "body"), " \t\r\n").len == 0) continue;
        const path = try render.line(ctx, c, "path");
        const position = if (shape.at(c, "position") == .integer) shape.int(c, "position") else shape.int(c, "original_position");
        try lines.append(ctx.alloc, .{ .path = if (path.len > 0) path else "???", .position = if (path.len > 0) position else 0, .item = c });
    }
    std.mem.sort(Line, lines.items, {}, Line.before);
    for (lines.items, 0..) |l, i| {
        if (i == 0 or !Line.same(lines.items[i - 1], l)) {
            try ctx.out.print("\nIn {s}:{d}:\n", .{ l.path, l.position });
            if (shape.at(l.item, "diff_hunk") == .string) try ctx.out.print("{s}\n", .{try term.clean(ctx.alloc, shape.text(l.item, "diff_hunk"), true)});
        }
        const login = try render.line(ctx, l.item, "user.login");
        const resolver = try render.line(ctx, l.item, "resolver.login");
        try ctx.out.print("{s} commented ", .{if (login.len > 0) login else "???"});
        if (resolver.len > 0) try ctx.out.print("(resolved by {s})", .{resolver});
        try ctx.out.writeAll(":\n");
        try issue.quoted(ctx, std.mem.trim(u8, shape.text(l.item, "body"), " \t\r\n"));
    }
}

fn requestReview(ctx: *Ctx, inv: *const Invocation) !u8 {
    const teams = try issue.all(ctx, inv, "team");
    if (inv.positionals.len + teams.len == 0) return common.usage(ctx, "pr review request needs a reviewer or --team", .{});
    var p = try fetched(ctx, inv);
    _ = try p.at.client.sendValue(.POST, try pullPath(&p.at, ctx, "/requested_reviewers", .{}), .{
        .reviewers = if (inv.positionals.len > 0) inv.positionals else null,
        .team_reviewers = if (teams.len > 0) teams else null,
    });
    try ctx.out.print("Requested reviews on #{d}\n", .{p.at.number});
    return 0;
}

const Message = struct { title: []const u8, body: []const u8 };

fn splitMessage(message: []const u8) Message {
    const end = std.mem.indexOfScalar(u8, message, '\n') orelse return .{ .title = message, .body = "" };
    return .{ .title = message[0..end], .body = std.mem.trimStart(u8, message[end..], "\r\n") };
}

/// A title and body from the commits of a branch: the only one's, or the
/// branch's name and every message.
fn guessText(ctx: *Ctx, messages: []const Message, branch: []const u8) !Message {
    if (messages.len == 1) return messages[0];
    var out: std.ArrayList(u8) = .empty;
    for (messages) |m| {
        try out.print(ctx.alloc, "{s}\n", .{m.title});
        var lines = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, m.body, "\n")) m.body[0 .. m.body.len - 1] else m.body, '\n');
        var first = true;
        while (lines.next()) |line| {
            if (m.body.len == 0) break;
            try out.print(ctx.alloc, "{s}{s}\n", .{ if (first) ": " else "  ", std.mem.trimEnd(u8, line, "\r") });
            first = false;
        }
        try out.append(ctx.alloc, '\n');
    }
    return .{ .title = branch, .body = out.items };
}

/// The branch the current one is pushed to, on the server of the repository.
fn pushedBranch(ctx: *Ctx, repository: json.Value) ![]const u8 {
    const branch = try git.currentBranch(ctx) orelse return ctx.fail("HEAD is not on branch, can't guess head branch", .{});
    const remote = try git.capture(ctx, &.{ "config", "--get", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch}) }) orelse
        return ctx.fail("branch {s} is not pushed anywhere; push it with `git push -u` or name it with --head", .{branch});
    const url = for (try git.remotes(ctx)) |r| {
        if (std.mem.eql(u8, r.name, remote)) break r.parse() orelse return ctx.fail("cannot read the URL of remote {s}", .{remote});
    } else return ctx.fail("no remote named {s}", .{remote});
    const web = hostOf(shape.text(repository, "clone_url"));
    const ssh = hostOf(shape.text(repository, "ssh_url"));
    if (!std.ascii.eqlIgnoreCase(url.host, web) and !std.ascii.eqlIgnoreCase(hostName(url.host), hostName(ssh)))
        return ctx.fail("cannot create pull request across instances; base is on {s}, while head is tracking {s}", .{ web, url.host });
    const merges = try git.capture(ctx, &.{ "config", "--get", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.merge", .{branch}) }) orelse
        return ctx.fail("branch {s} tracks no branch; push it with `git push -u` or name it with --head", .{branch});
    return if (std.mem.startsWith(u8, merges, "refs/heads/")) merges["refs/heads/".len..] else merges;
}

fn hostOf(url: []const u8) []const u8 {
    return if (git.parseRemoteUrl(url)) |u| u.host else "";
}

fn hostName(host: []const u8) []const u8 {
    return host[0 .. std.mem.lastIndexOfScalar(u8, host, ':') orelse host.len];
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const agit = inv.given("agit");
    try issue.exclusive(ctx, "a title", inv.arg(0) != null, "--web", inv.given("web"));
    try issue.exclusive(ctx, "--head", inv.given("head"), "--agit", agit);
    try issue.exclusive(ctx, "--web", inv.given("web"), "--agit", agit);
    try issue.exclusive(ctx, "--body", inv.given("body"), "--body-file", inv.given("body-file"));
    if (agit and inv.given("milestone")) return common.usage(ctx, "--milestone cannot be used with --agit: a push cannot carry it", .{});
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const here = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const branch = if (agit) "" else inv.get("head") orelse try pushedBranch(ctx, here);

    const wanted = inv.get("base") orelse "";
    const upstream = std.mem.startsWith(u8, wanted, "^");
    const target = if (upstream) shape.at(here, "parent") else here;
    const into = if (!upstream) t.repo else sameServer(t.repo, target) orelse return ctx.fail("cannot create pull request upstream, there is no upstream", .{});
    const named_base = if (upstream) wanted[1..] else wanted;
    const base = if (named_base.len > 0) named_base else shape.text(target, "default_branch");
    const head = if (upstream) try std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ t.repo.owner, branch }) else branch;

    if (inv.given("web")) {
        const url = std.mem.trimEnd(u8, shape.text(target, "html_url"), "/");
        try ctx.openBrowser(try std.fmt.allocPrint(ctx.alloc, "{s}/compare/{s}", .{ url, try comparison(ctx, base, head) }));
        return 0;
    }
    const given = inv.get("body") orelse try issue.bodyFile(ctx, inv);
    if (agit) return pushForReview(ctx, inv, &t, into, if (upstream) null else t.repo.remote, shape.text(target, "ssh_url"), base, given);

    const milestone = if (inv.get("milestone")) |m| try issue.milestoneId(ctx, &t.client, into, m) else null;
    const text = try describe(ctx, inv, &t, given, .{ .compare = .{ .into = into, .base = base, .head = head, .branch = branch } });
    const made = try t.client.sendValue(.POST, try into.path(ctx.alloc, "/pulls", .{}), .{
        .base = base,
        .head = head,
        .title = text.title,
        .body = text.body,
        .labels = try issue.labelsOf(ctx, &t.client, into, text.labels),
        .milestone = milestone,
    });
    try ctx.out.print("created pull request #{d}: {s}\n", .{ shape.int(made, "number"), try render.line(ctx, made, "title") });
    return 0;
}

fn comparison(ctx: *Ctx, base: []const u8, head: []const u8) ![]const u8 {
    return api.escape(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "{s}...{s}", .{ base, head }));
}

const Commits = union(enum) {
    compare: struct { into: repo.Repo, base: []const u8, head: []const u8, branch: []const u8 },
    local: struct { range: []const u8, branch: []const u8 },
};

const Described = struct { title: []const u8, body: []const u8, labels: ?[]const []const u8 = null };

/// The title and body of a new pull request, from the arguments, the
/// repository's template, the commits and the editor, in that order.
fn describe(ctx: *Ctx, inv: *const Invocation, t: *common.Target, given: ?[]const u8, commits: Commits) !Described {
    if (try issue.templateFile(ctx, &t.client, t.repo, &.{ "pull_request_template", "PULL_REQUEST_TEMPLATE" }, null)) |file| {
        const title = inv.arg(0) orelse return ctx.fail("title is required", .{});
        const filled = try form.fill(ctx, file, given);
        return .{ .title = title, .body = filled.body, .labels = filled.labels };
    }
    var messages: std.ArrayList(Message) = .empty;
    const branch = switch (commits) {
        .compare => |c| from: {
            const answer = try t.client.getValue(try c.into.path(ctx.alloc, "/compare/{s}", .{try comparison(ctx, c.base, c.head)}));
            for (shape.elements(answer, "commits")) |commit| try messages.append(ctx.alloc, splitMessage(shape.text(commit, "commit.message")));
            break :from c.branch;
        },
        .local => |l| from: {
            const log = try git.capture(ctx, &.{ "log", "--reverse", "--topo-order", "--format=%B%x00", l.range }) orelse return ctx.fail("cannot read the commits of {s}", .{l.range});
            var each = std.mem.splitScalar(u8, log, 0);
            while (each.next()) |m| {
                const message = std.mem.trim(u8, m, "\n");
                if (message.len > 0) try messages.append(ctx.alloc, splitMessage(message));
            }
            break :from l.branch;
        },
    };
    const fill = inv.given("autofill") or inv.given("fill");
    const guessed = try guessText(ctx, messages.items, branch);
    const title = inv.arg(0) orelse if (fill) guessed.title else return ctx.fail("title is required", .{});
    return .{ .title = title, .body = given orelse if (fill) guessed.body else try issue.edit(ctx, "fj.md", guessed.body) };
}

fn checkDestination(ctx: *Ctx, into: repo.Repo, ssh_url: []const u8, url: []const u8) !void {
    try common.checkPath(ctx, url, false);
    const parsed = git.parseRemoteUrl(url) orelse return ctx.fail("cannot verify Git destination", .{});
    const matches = if (parsed.ssh) blk: {
        const trusted = git.parseRemoteUrl(ssh_url) orelse break :blk false;
        break :blk trusted.ssh and git.rootRemote(ssh_url) and into.host.matches(parsed.host) and
            std.ascii.eqlIgnoreCase(trusted.host, parsed.host) and trusted.ssh_port == parsed.ssh_port and
            std.ascii.eqlIgnoreCase(trusted.owner, parsed.owner) and std.ascii.eqlIgnoreCase(trusted.repo, parsed.repo);
    } else std.ascii.eqlIgnoreCase(into.host.name, parsed.host) and std.mem.eql(u8, into.host.scheme, parsed.scheme);
    if (!matches or !std.ascii.eqlIgnoreCase(into.owner, parsed.owner) or !std.ascii.eqlIgnoreCase(into.name, parsed.repo))
        return ctx.fail("Git destination does not match the selected repository", .{});
}

fn checkRemote(ctx: *Ctx, into: repo.Repo, remote: []const u8, ssh_url: []const u8, is_named: bool) !void {
    if (!is_named) {
        try git.checkLiteral(ctx, remote);
        return checkDestination(ctx, into, ssh_url, remote);
    }
    const fetch_url = try git.capture(ctx, &.{ "remote", "get-url", "--", remote }) orelse return ctx.fail("cannot verify fetch URL", .{});
    try checkDestination(ctx, into, ssh_url, fetch_url);
    const push = try git.capture(ctx, &.{ "remote", "get-url", "--push", "--all", "--", remote }) orelse return ctx.fail("cannot verify push URL", .{});
    if (push.len == 0) return ctx.fail("missing push URL", .{});
    var lines = std.mem.splitScalar(u8, push, '\n');
    while (lines.next()) |url| try checkDestination(ctx, into, ssh_url, url);
}

/// Opens a pull request by pushing to `refs/for/<base>`, with no branch.
fn pushForReview(ctx: *Ctx, inv: *const Invocation, t: *common.Target, into: repo.Repo, known: ?[]const u8, ssh_url: []const u8, base: []const u8, given: ?[]const u8) !u8 {
    const branch = try git.currentBranch(ctx) orelse return ctx.fail("HEAD is not on a branch", .{});
    const remote = known orelse try into.webUrl(ctx.alloc, ".git", .{});
    try checkRemote(ctx, into, remote, ssh_url, known != null);
    _ = try git.safeName(ctx, "base branch", base);
    try git.run(ctx, &.{ "fetch", "-q", "--", remote, base });
    const from = try git.capture(ctx, &.{ "merge-base", "FETCH_HEAD", "HEAD" }) orelse return ctx.fail("{s} and {s} have no commit in common", .{ base, branch });
    const text = try describe(ctx, inv, t, given, .{ .local = .{ .range = try std.fmt.allocPrint(ctx.alloc, "{s}..HEAD", .{from}), .branch = branch } });
    try checkRemote(ctx, into, remote, ssh_url, known != null);
    try git.run(ctx, &.{
        "push",
        "-q",
        "-o",
        try std.fmt.allocPrint(ctx.alloc, "topic={s}", .{branch}),
        "-o",
        try pushOption(ctx, "title", text.title),
        "-o",
        try pushOption(ctx, "description", text.body),
        "--",
        remote,
        try std.fmt.allocPrint(ctx.alloc, "HEAD:refs/for/{s}", .{base}),
    });
    try ctx.out.print("created pull request: {s}\n", .{text.title});
    try offerPushConfig(ctx, branch, remote, try std.fmt.allocPrint(ctx.alloc, "refs/for/{s}/{s}", .{ base, branch }));
    return 0;
}

/// git refuses an option with a line break in it, so such a one is encoded.
fn pushOption(ctx: *Ctx, name: []const u8, text: []const u8) ![]const u8 {
    const value = if (std.mem.endsWith(u8, text, "\n")) text[0 .. text.len - 1] else text;
    if (std.mem.indexOfAny(u8, value, "\r\n") == null) return std.fmt.allocPrint(ctx.alloc, "{s}={s}", .{ name, value });
    const encoder = std.base64.standard.Encoder;
    return std.fmt.allocPrint(ctx.alloc, "{s}={{base64}}{s}", .{ name, encoder.encode(try ctx.alloc.alloc(u8, encoder.calcSize(value.len)), value) });
}

fn offerPushConfig(ctx: *Ctx, branch: []const u8, remote: []const u8, topic: []const u8) !void {
    const merge_key = try std.fmt.allocPrint(ctx.alloc, "branch.{s}.merge", .{branch});
    while (true) {
        try ctx.out.writeAll("(y/N/?)");
        try ctx.out.flush();
        const answer = try readLine(ctx) orelse "";
        if (surface.contains(&.{ "Yes", "yes", "Y", "y" }, answer)) {
            try git.run(ctx, &.{ "config", "push.default", "upstream" });
            try git.run(ctx, &.{ "config", merge_key, topic });
            try git.run(ctx, &.{ "config", try std.fmt.allocPrint(ctx.alloc, "branch.{s}.remote", .{branch}), remote });
            return ctx.out.writeAll("Note:\n  `git push --force[-with-lease]` is not supported for AGit PRs.\n  You can use `git push -o force=true` instead.\n");
        }
        if (!surface.contains(&.{ "Help", "help", "H", "h", "?" }, answer)) return;
        try ctx.out.print("This would set the following config options:\n  push.default = upstream\n  {s} = {s}\n", .{ merge_key, topic });
    }
}

/// A line of standard input, without the question `prompt` puts on stderr.
fn readLine(ctx: *Ctx) !?[]const u8 {
    var nowhere: std.Io.Writer.Discarding = .init(&.{});
    const err = ctx.err;
    ctx.err = &nowhere.writer;
    defer ctx.err = err;
    return ctx.promptOrEnd("");
}

fn checkout(ctx: *Ctx, inv: *const Invocation) !u8 {
    const arg = inv.arg(0).?;
    const upstream = std.mem.startsWith(u8, arg, "^");
    const number = std.fmt.parseInt(u64, if (upstream) arg[1..] else arg, 10) catch return common.usage(ctx, "invalid pull request \"{s}\": use NUMBER, or ^NUMBER for the parent repository's", .{arg});
    const over_ssh = try issue.choice(ctx, inv, "ssh", &.{ "", "true", "false" });
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return ctx.fail("pr checkout only works if the current directory is a git repo", .{});
    var t = try common.repository(ctx, inv, null);
    const dirty = try git.capture(ctx, &.{ "status", "--porcelain", "--untracked-files=no" }) orelse return ctx.fail("cannot read the state of the working directory", .{});
    if (dirty.len > 0) return ctx.fail("Cannot checkout PR; working directory has uncommitted changes", .{});

    const here = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const source = if (upstream) shape.at(here, "parent") else here;
    const from = if (!upstream) t.repo else sameServer(t.repo, source) orelse return ctx.fail("cannot get parent repo, {s} is not a fork", .{shape.text(here, "full_name")});
    const pr = try t.client.getValue(try from.path(ctx.alloc, "/pulls/{d}", .{number}));
    const ssh = if (over_ssh) |v| !std.mem.eql(u8, v, "false") else t.client.host.git_protocol == .ssh;
    const url = shape.text(source, if (ssh) "ssh_url" else "clone_url");
    if (url.len == 0) return ctx.fail("the repository has no {s} URL", .{if (ssh) "ssh" else "clone"});
    const branch = try git.safeName(ctx, "branch", inv.get("branch-name") orelse try std.fmt.allocPrint(ctx.alloc, "pr-{s}-{s}-{d}", .{ hostName(hostOf(url)), from.owner, number }));

    const ref = try std.fmt.allocPrint(ctx.alloc, "refs/pull/{d}/head", .{number});
    if (inv.get("identity-file")) |file| {
        const quoted = try std.mem.replaceOwned(u8, ctx.alloc, file, "'", "'\\''");
        const command = try std.fmt.allocPrint(ctx.alloc, "core.sshCommand=ssh -o IdentitiesOnly=yes -i '{s}'", .{quoted});
        try git.run(ctx, &.{ "-c", command, "fetch", "-q", "--", url, ref });
    } else try git.run(ctx, &.{ "fetch", "-q", "--", url, ref });
    const dest = try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{branch});
    const existed = try git.capture(ctx, &.{ "rev-parse", "--verify", "--quiet", dest }) != null;
    if (existed) {
        if (try git.capture(ctx, &.{ "merge-base", "--is-ancestor", dest, "FETCH_HEAD" }) == null)
            return ctx.fail("branch {s} has commits outside the pull request; choose a different --branch-name", .{branch});
        try git.run(ctx, &.{ "switch", "-q", "--no-overwrite-ignore", "--", branch });
        try git.run(ctx, &.{ "merge", "--ff-only", "--no-overwrite-ignore", "--quiet", "FETCH_HEAD" });
    } else try git.run(ctx, &.{ "checkout", "-q", "--no-overwrite-ignore", "--no-track", "-b", branch, "FETCH_HEAD" });

    try ctx.out.print("Checked out PR #{d}: {s}\n", .{ number, try render.line(ctx, pr, "title") });
    if (existed) try ctx.out.writeAll("Updated branch to latest commit\n") else try ctx.out.print("On new branch {s}\n", .{branch});
    return 0;
}
