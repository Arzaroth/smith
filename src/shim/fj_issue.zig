//! fj's issues and milestones, and what its pull requests share with them.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const common = @import("fj_common.zig");
const form = @import("fj_form.zig");
const pull = @import("fj_pull.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "issue assign", .takes = &.{ "host", "remote" }, .run = issueAssign },
    .{ .path = "issue block add", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue block list", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue block remove", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue browse", .takes = &.{ "host", "remote" }, .run = issueBrowse },
    .{ .path = "issue close", .takes = &.{ "host", "remote", "with-msg" }, .run = issueClose },
    .{ .path = "issue comment", .takes = &.{ "host", "remote", "body-file" }, .run = issueComment },
    .{ .path = "issue create", .takes = &.{ "host", "remote", "repo", "body", "body-file", "template", "no-template", "milestone", "web" }, .run = create },
    .{ .path = "issue depend add", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue depend list", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue depend remove", .takes = &.{ "host", "remote" }, .run = issueLink },
    .{ .path = "issue edit body", .takes = &.{ "host", "remote" }, .run = issueEditBody },
    .{ .path = "issue edit comment", .takes = &.{ "host", "remote" }, .run = issueEditComment },
    .{ .path = "issue edit labels", .takes = &.{ "host", "remote", "add", "rm" }, .run = issueEditLabels },
    .{ .path = "issue edit milestone", .takes = &.{ "host", "remote", "unset" }, .run = issueEditMilestone },
    .{ .path = "issue edit title", .takes = &.{ "host", "remote" }, .run = issueEditTitle },
    .{ .path = "issue search", .takes = &(.{ "host", "remote" } ++ search_flags), .run = issueSearch },
    .{ .path = "issue templates", .takes = &.{ "host", "remote", "repo" }, .run = templates },
    .{ .path = "issue unassign", .takes = &.{ "host", "remote" }, .run = issueUnassign },
    .{ .path = "issue view", .takes = &.{ "host", "remote" }, .run = view },
    .{ .path = "issue view assignees", .takes = &.{ "host", "remote" }, .run = issueAssignees },
    .{ .path = "issue view body", .takes = &.{ "host", "remote" }, .run = view },
    .{ .path = "issue view comment", .takes = &.{ "host", "remote" }, .run = issueViewComment },
    .{ .path = "issue view comments", .takes = &.{ "host", "remote" }, .run = issueComments },
    .{ .path = "milestone create", .takes = &.{ "host", "remote", "repo", "description", "state" }, .run = milestoneCreate },
    .{ .path = "milestone delete", .takes = &.{ "host", "remote", "repo" }, .run = milestoneDelete },
    .{ .path = "milestone edit", .takes = &.{ "host", "remote", "repo", "description", "state", "new-title" }, .run = milestoneEdit },
    .{ .path = "milestone search", .takes = &.{ "host", "remote", "repo", "state", "title" }, .run = milestoneSearch },
    .{ .path = "milestone view", .takes = &.{ "host", "remote", "repo" }, .run = milestoneView },
};

pub const refusals = [_]Tool.Refusal{};

/// The issue an invocation names: before the subcommand, or first.
fn named(ctx: *Ctx, inv: *const Invocation) !common.Issue {
    return common.issue(ctx, inv, if (inv.leads.len > 0) inv.leads[0] else inv.arg(0).?);
}

pub fn issuePath(at: *const common.Issue, ctx: *Ctx, comptime suffix: []const u8, args: anytype) ![]const u8 {
    return at.repo.path(ctx.alloc, "/issues/{d}" ++ suffix, .{at.number} ++ args);
}

/// Opens `initial` in the editor fj would: git's `core.editor`, then the
/// environment's, though what smith is configured with comes first.
pub fn edit(ctx: *Ctx, name: []const u8, initial: []const u8) ![]const u8 {
    const chosen = ctx.editor;
    defer ctx.editor = chosen;
    if (ctx.getenv("SMITH_EDITOR") == null and ctx.editor == null) {
        ctx.editor = try git.capture(ctx, &.{ "config", "--get", "core.editor" });
        if (ctx.editor == null and ctx.getenv("VISUAL") == null and ctx.getenv("EDITOR") == null and !ctx.interactive())
            return ctx.fail("unable to locate editor", .{});
        const found = ctx.editor orelse ctx.getenv("VISUAL") orelse ctx.getenv("EDITOR");
        if (found) |editor| if (surface.contains(&.{ "code", "code-oss", "codium", "zed", "gram" }, std.fs.path.stem(editor))) {
            ctx.editor = try std.fmt.allocPrint(ctx.alloc, "{s} --wait", .{editor});
        };
    }
    return ctx.editText(name, initial);
}

/// A flag's text, or the editor's when it is given with none.
pub fn typed(ctx: *Ctx, inv: *const Invocation, flag: []const u8, initial: []const u8) !?[]const u8 {
    const text = inv.get(flag) orelse return null;
    return if (inv.bare(flag)) try edit(ctx, "fj.md", initial) else text;
}

/// Every value a repeated flag was given.
pub fn all(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, flag)) try out.append(ctx.alloc, v);
    return out.items;
}

pub fn exclusive(ctx: *Ctx, a: []const u8, has_a: bool, b: []const u8, has_b: bool) !void {
    if (has_a and has_b) return common.usage(ctx, "{s} cannot be used with {s}", .{ a, b });
}

pub fn choice(ctx: *Ctx, inv: *const Invocation, flag: []const u8, options: []const []const u8) !?[]const u8 {
    const v = inv.get(flag) orelse return null;
    if (!surface.contains(options, v)) return common.usage(ctx, "invalid value \"{s}\" for --{s}: use {s}", .{ v, flag, try std.mem.join(ctx.alloc, ", ", options) });
    return v;
}

/// The text of `--body-file`, standard input for `-`.
pub fn bodyFile(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    const given = inv.get("body-file") orelse return null;
    if (std.mem.eql(u8, given, "-")) return try ctx.readStdin();
    const path = if (ctx.cwd) |dir| try std.fs.path.resolve(ctx.alloc, &.{ dir, given }) else given;
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(16 * 1024 * 1024)) catch |e|
        ctx.fail("Error reading file `{s}`: {t}", .{ given, e });
}

fn plural(n: usize) []const u8 {
    return if (n == 1) "" else "s";
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    const item = try at.client.getValue(try issuePath(&at, ctx, "", .{}));
    if (shape.at(item, "pull_request") == .object) return pull.show(ctx, &at);
    const repository = try at.client.getValue(try at.repo.path(ctx.alloc, "", .{}));
    // The quote after the number is fj's own slip.
    try ctx.out.print("{s} #{d}\"\nBy {s} \u{2014} {s}\n", .{
        try render.line(ctx, item, "title"),
        at.number,
        try render.line(ctx, item, "user.login"),
        if (std.mem.eql(u8, shape.text(item, "state"), "closed")) "Closed" else "Open",
    });
    try render.labels(ctx, item);
    if (shape.text(item, "body").len > 0) {
        try ctx.out.writeByte('\n');
        try quoted(ctx, shape.text(item, "body"));
    }
    try ctx.out.writeByte('\n');
    try render.archived(ctx, repository);
    try ctx.out.print("{d} comments\n", .{shape.int(item, "comments")});
    return 0;
}

/// A quoted text with the empty line fj leaves after one.
pub fn quoted(ctx: *Ctx, text: []const u8) !void {
    try render.quote(ctx, text);
    try ctx.out.writeByte('\n');
}

fn issueComments(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return viewComments(ctx, &at);
}

fn comments(ctx: *Ctx, at: *common.Issue) ![]const json.Value {
    return at.client.listValues(try issuePath(at, ctx, "/comments", .{}), std.math.maxInt(u32), null);
}

pub fn viewComments(ctx: *Ctx, at: *common.Issue) !u8 {
    for (try comments(ctx, at)) |c| {
        try showComment(ctx, c);
        try ctx.out.writeByte('\n');
    }
    return 0;
}

pub fn index(ctx: *Ctx, text: []const u8) !usize {
    return std.fmt.parseInt(usize, text, 10) catch common.usage(ctx, "invalid comment \"{s}\": use its position, from 0", .{text});
}

fn issueViewComment(ctx: *Ctx, inv: *const Invocation) !u8 {
    const n = try index(ctx, inv.arg(0).?);
    var at = try named(ctx, inv);
    return viewComment(ctx, &at, n);
}

pub fn viewComment(ctx: *Ctx, at: *common.Issue, n: usize) !u8 {
    const list = try comments(ctx, at);
    if (n >= list.len) return ctx.fail("comment {d} doesn't exist", .{n});
    try showComment(ctx, list[n]);
    return 0;
}

fn showComment(ctx: *Ctx, item: json.Value) !void {
    const login = try render.line(ctx, item, "user.login");
    const name = try render.line(ctx, item, "user.full_name");
    if (name.len > 0) try ctx.out.print("{s} ({s}) said:\n", .{ name, login }) else try ctx.out.print("{s} said:\n", .{login});
    try quoted(ctx, shape.text(item, "body"));
    const files = shape.elements(item, "assets").len;
    if (files > 0) try ctx.out.print("{d} attachment{s}\n", .{ files, plural(files) });
}

fn issueAssignees(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return viewAssignees(ctx, &at);
}

pub fn viewAssignees(ctx: *Ctx, at: *common.Issue) !u8 {
    const users = shape.elements(try at.client.getValue(try issuePath(at, ctx, "", .{})), "assignees");
    if (users.len == 0) {
        try ctx.out.writeAll("No one is assigned.\n");
        return 0;
    }
    try ctx.out.print("Assigned to ({d} user{s}):\n", .{ users.len, plural(users.len) });
    for (users) |u| {
        const login = try render.line(ctx, u, "login");
        const name = try render.line(ctx, u, "full_name");
        if (name.len > 0) try ctx.out.print("\u{2022} {s} ({s})\n", .{ name, login }) else try ctx.out.print("\u{2022} {s}\n", .{login});
    }
    return 0;
}

pub const search_flags = [_][]const u8{ "repo", "labels", "creator", "assignee", "state", "page", "all", "milestones" };

fn issueSearch(ctx: *Ctx, inv: *const Invocation) !u8 {
    return search(ctx, inv, "issues", "issue");
}

/// Lists issues or pull requests, a page of 25 or all of them.
pub fn search(ctx: *Ctx, inv: *const Invocation, kind: []const u8, noun: []const u8) !u8 {
    const state = try choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    try exclusive(ctx, "--all", inv.given("all"), "--page", inv.given("page"));
    const page = std.fmt.parseInt(u32, inv.get("page") orelse "1", 10) catch 0;
    if (page == 0) return common.usage(ctx, "invalid value \"{s}\" for --page: expected a positive integer", .{inv.get("page").?});

    var t = try common.repository(ctx, inv, inv.get("repo"));
    var query: std.ArrayList(u8) = .empty;
    try query.print(ctx.alloc, "?type={s}", .{kind});
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "q", inv.arg(0) },
        .{ "labels", inv.get("labels") },
        .{ "created_by", inv.get("creator") },
        .{ "assigned_by", inv.get("assignee") },
        .{ "state", state },
        .{ "milestones", inv.get("milestones") },
    }) |part| if (part[1]) |v| try query.print(ctx.alloc, "&{s}={s}", .{ part[0], try api.escape(ctx.alloc, v) });
    const path = try t.repo.path(ctx.alloc, "/issues{s}", .{query.items});

    var pages: usize = 1;
    const items = if (inv.given("all")) try t.client.listValues(path, std.math.maxInt(u32), null) else one: {
        const r = try t.client.call(.GET, try std.fmt.allocPrint(ctx.alloc, "{s}&page={d}&limit={d}", .{ path, page, page_size }), .{});
        const total = totalCount(r.head) orelse return ctx.fail("the server did not say how many results there are", .{});
        pages = std.math.divCeil(usize, total, page_size) catch unreachable;
        const v = try t.client.parseValue(r.body);
        break :one if (v == .array) v.array.items else &.{};
    };
    if (pages == 1) {
        try ctx.out.print("{d} {s}{s}\n", .{ items.len, noun, plural(items.len) });
    } else try ctx.out.print("Page {d} out of {d} pages in total ({d} {s}{s})\n", .{ page, pages, items.len, noun, plural(items.len) });
    for (items) |item| try ctx.out.print("#{d}: {s} (by {s})\n", .{ shape.int(item, "number"), try render.line(ctx, item, "title"), try render.line(ctx, item, "user.login") });
    return 0;
}

const page_size = 25;

fn totalCount(head: []const u8) ?usize {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(line[0..colon], "x-total-count")) return std.fmt.parseInt(usize, std.mem.trim(u8, line[colon + 1 ..], " "), 10) catch null;
    }
    return null;
}

fn issueBrowse(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    try ctx.openBrowser(shape.text(try at.client.getValue(try issuePath(&at, ctx, "", .{})), "html_url"));
    return 0;
}

fn issueComment(ctx: *Ctx, inv: *const Invocation) !u8 {
    try exclusive(ctx, "a comment", inv.arg(1) != null, "--body-file", inv.given("body-file"));
    var at = try named(ctx, inv);
    return comment(ctx, inv, &at);
}

pub fn comment(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    const body = inv.arg(1) orelse try bodyFile(ctx, inv) orelse try edit(ctx, "fj.md", "");
    _ = try at.client.sendValue(.POST, try issuePath(at, ctx, "/comments", .{}), .{ .body = body });
    return 0;
}

fn issueClose(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return close(ctx, inv, &at);
}

pub fn close(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    if (try typed(ctx, inv, "with-msg", "")) |body|
        _ = try at.client.sendValue(.POST, try issuePath(at, ctx, "/comments", .{}), .{ .body = body });
    const closed = try at.client.sendValue(.PATCH, try issuePath(at, ctx, "", .{}), .{ .state = "closed" });
    try ctx.out.print("Closed issue #{d}: \"{s}\"\n", .{ at.number, try render.line(ctx, closed, "title") });
    return 0;
}

fn issueEditTitle(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return editTitle(ctx, inv, &at);
}

pub fn editTitle(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    const path = try issuePath(at, ctx, "", .{});
    const text = inv.arg(0) orelse try edit(ctx, "fj.md", shape.text(try at.client.getValue(path), "title"));
    const title = std.mem.trim(u8, text, " \t\r\n");
    if (title.len == 0) return ctx.fail("title cannot be empty", .{});
    if (std.mem.indexOfScalar(u8, title, '\n') != null) return ctx.fail("title cannot contain newlines", .{});
    _ = try at.client.sendValue(.PATCH, path, .{ .title = title });
    return 0;
}

fn issueEditBody(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return editBody(ctx, inv, &at);
}

pub fn editBody(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    const path = try issuePath(at, ctx, "", .{});
    const body = inv.arg(0) orelse try edit(ctx, "fj.md", shape.text(try at.client.getValue(path), "body"));
    _ = try at.client.sendValue(.PATCH, path, .{ .body = body });
    return 0;
}

fn issueEditComment(ctx: *Ctx, inv: *const Invocation) !u8 {
    _ = try index(ctx, inv.arg(0).?);
    var at = try named(ctx, inv);
    return editComment(ctx, inv, &at);
}

pub fn editComment(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    const n = try index(ctx, inv.arg(0).?);
    const list = try comments(ctx, at);
    if (n >= list.len) return ctx.fail("comment not found", .{});
    const body = inv.arg(1) orelse try edit(ctx, "fj.md", shape.text(list[n], "body"));
    _ = try at.client.sendValue(.PATCH, try at.repo.path(ctx.alloc, "/issues/comments/{d}", .{shape.int(list[n], "id")}), .{ .body = body });
    return 0;
}

fn issueEditLabels(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return editLabels(ctx, inv, &at);
}

pub fn editLabels(ctx: *Ctx, inv: *const Invocation, at: *common.Issue) !u8 {
    const max = std.math.maxInt(u32);
    var ids: std.ArrayList(i64) = .empty;
    var unknown: std.ArrayList([]const u8) = .empty;
    const wanted = try all(ctx, inv, "add");
    if (wanted.len > 0) {
        const own = try at.client.listValues(try at.repo.path(ctx.alloc, "/labels", .{}), max, null);
        const org = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{at.repo.owner});
        const shared: []const json.Value = if ((try at.client.raw(.GET, org, .{})).ok()) try at.client.listValues(org, max, null) else &.{};
        for (wanted) |name| {
            if (labelId(own, name) orelse labelId(shared, name)) |id| try ids.append(ctx.alloc, id) else try unknown.append(ctx.alloc, name);
        }
    }
    if (ids.items.len > 0) _ = try at.client.sendValue(.POST, try issuePath(at, ctx, "/labels", .{}), .{ .labels = ids.items });
    for (try all(ctx, inv, "rm")) |name| _ = try at.client.call(.DELETE, try issuePath(at, ctx, "/labels/{s}", .{try api.escape(ctx.alloc, name)}), .{ .body = "{}" });
    if (unknown.items.len == 1) try ctx.out.print("'{s}' doesn't exist\n", .{unknown.items[0]});
    if (unknown.items.len > 1) {
        try ctx.out.writeAll("The following labels don't exist:\n");
        for (unknown.items) |name| try ctx.out.print("- {s}\n", .{name});
    }
    return 0;
}

fn labelId(labels: []const json.Value, name: []const u8) ?i64 {
    for (labels) |l| if (std.mem.eql(u8, shape.text(l, "name"), name)) return shape.int(l, "id");
    return null;
}

/// The IDs of a template's labels, without those the repository lacks.
fn templateLabels(ctx: *Ctx, client: *api.Client, r: repo.Repo, names: ?[]const []const u8) !?[]const i64 {
    const wanted = names orelse return null;
    if (wanted.len == 0) return &.{};
    const known = try client.listValues(try r.path(ctx.alloc, "/labels", .{}), std.math.maxInt(u32), null);
    var out: std.ArrayList(i64) = .empty;
    for (wanted) |name| if (labelId(known, name)) |id| try out.append(ctx.alloc, id);
    return out.items;
}

fn issueEditMilestone(ctx: *Ctx, inv: *const Invocation) !u8 {
    try milestoneOrUnset(ctx, inv);
    var at = try named(ctx, inv);
    return editMilestone(ctx, inv, &at, "issues");
}

pub fn milestoneOrUnset(ctx: *Ctx, inv: *const Invocation) !void {
    try exclusive(ctx, "a milestone", inv.arg(0) != null, "--unset", inv.given("unset"));
    if (inv.arg(0) == null and !inv.given("unset")) return common.usage(ctx, "{s} needs a milestone or --unset", .{inv.path()});
}

pub fn editMilestone(ctx: *Ctx, inv: *const Invocation, at: *common.Issue, kind: []const u8) !u8 {
    const id = if (inv.arg(0)) |name| try milestoneId(ctx, &at.client, at.repo, name) else 0;
    _ = try at.client.sendValue(.PATCH, try at.repo.path(ctx.alloc, "/{s}/{d}", .{ kind, at.number }), .{ .milestone = id });
    return 0;
}

fn issueAssign(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return assign(ctx, &at, inv.positionals[1..]);
}

pub fn assign(ctx: *Ctx, at: *common.Issue, users: []const []const u8) !u8 {
    const path = try issuePath(at, ctx, "", .{});
    var names: std.ArrayList([]const u8) = .empty;
    for (shape.elements(try at.client.getValue(path), "assignees")) |u| try names.append(ctx.alloc, shape.text(u, "login"));
    const before = names.items.len;
    for (users) |u| if (!containsName(names.items, u)) try names.append(ctx.alloc, u);
    _ = try at.client.sendValue(.PATCH, path, .{ .assignees = names.items });
    try sayAssigned(ctx, at, names.items.len - before, users.len, "", "to", "already assigned");
    return 0;
}

fn issueUnassign(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try named(ctx, inv);
    return unassign(ctx, &at, inv.positionals[1..]);
}

pub fn unassign(ctx: *Ctx, at: *common.Issue, users: []const []const u8) !u8 {
    const path = try issuePath(at, ctx, "", .{});
    const now = shape.elements(try at.client.getValue(path), "assignees");
    var names: std.ArrayList([]const u8) = .empty;
    for (now) |u| if (!containsName(users, shape.text(u, "login"))) try names.append(ctx.alloc, shape.text(u, "login"));
    _ = try at.client.sendValue(.PATCH, path, .{ .assignees = names.items });
    try sayAssigned(ctx, at, now.len - names.items.len, users.len, "un", "from", "already not assigned");
    return 0;
}

fn containsName(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}

fn sayAssigned(ctx: *Ctx, at: *const common.Issue, changed: usize, asked: usize, prefix: []const u8, to: []const u8, already: []const u8) !void {
    try ctx.out.print("{s}assigned {d} user{s} {s} {s}/{s}#{d} ", .{ prefix, changed, plural(changed), to, at.repo.owner, at.repo.name, at.number });
    const rest = asked - changed;
    if (rest == 1) try ctx.out.print("({s} {s})", .{ if (changed == 0) "user was" else "1 user was", already });
    if (rest > 1 and changed == 0) try ctx.out.print("(all users were {s})", .{already});
    if (rest > 1 and changed > 0) try ctx.out.print("({d} users were {s})", .{ rest, already });
    try ctx.out.writeByte('\n');
}

const Meta = struct { index: u64, owner: []const u8, repo: []const u8 };

fn issueLink(ctx: *Ctx, inv: *const Invocation) !u8 {
    const targets = try readTargets(ctx, inv.positionals[1..]);
    var at = try named(ctx, inv);
    return link(ctx, inv, &at, targets);
}

const Target = struct { spec: ?repo.Spec, number: u64 };

pub fn readTargets(ctx: *Ctx, args: []const []const u8) ![]const Target {
    const out = try ctx.alloc.alloc(Target, args.len);
    for (args, out) |arg, *t| {
        const hash = std.mem.lastIndexOfScalar(u8, arg, '#');
        const number = std.fmt.parseInt(u64, if (hash) |h| arg[h + 1 ..] else arg, 10) catch return common.usage(ctx, "invalid issue \"{s}\": use [OWNER/NAME#]NUMBER", .{arg});
        const spec: ?repo.Spec = if (hash != null and hash.? > 0) repo.parseSpec(arg[0..hash.?]) orelse return common.usage(ctx, "invalid issue \"{s}\": use [OWNER/NAME#]NUMBER", .{arg}) else null;
        t.* = .{ .spec = spec, .number = number };
    }
    return out;
}

/// Adds, removes or lists what `at` depends on or blocks, as the command's
/// last two words say.
pub fn link(ctx: *Ctx, inv: *const Invocation, at: *common.Issue, targets: []const Target) !u8 {
    const blocks = std.mem.indexOf(u8, inv.path(), " block ") != null;
    const path = if (blocks) try issuePath(at, ctx, "/blocks", .{}) else try issuePath(at, ctx, "/dependencies", .{});
    if (std.mem.endsWith(u8, inv.path(), " list")) return listLinks(ctx, at, path, blocks);
    const adding = std.mem.endsWith(u8, inv.path(), " add");
    if (targets.len == 0) return ctx.fail("at least one target issue is required", .{});
    for (targets) |t| if (t.spec) |s| if (s.host) |h| if (!std.ascii.eqlIgnoreCase(h, at.repo.host.name))
        return ctx.fail("{s}/{s}#{d} is on {s}, not on {s}", .{ s.owner, s.name, t.number, h, at.repo.host.name });
    for (targets) |t| _ = try at.client.sendValue(if (adding) .POST else .DELETE, path, Meta{
        .index = t.number,
        .owner = if (t.spec) |s| s.owner else at.repo.owner,
        .repo = if (t.spec) |s| s.name else at.repo.name,
    });
    const nouns: [2][]const u8 = if (blocks) .{ "blocking relationship", "blocking relationships" } else .{ "dependency", "dependencies" };
    try ctx.out.print("{s} {d} {s} {s} #{d}\n", .{ if (adding) "Added" else "Removed", targets.len, nouns[@intFromBool(targets.len != 1)], if (adding and !blocks) "to" else "from", at.number });
    return 0;
}

fn listLinks(ctx: *Ctx, at: *common.Issue, path: []const u8, blocks: bool) !u8 {
    const items = try at.client.listValues(path, std.math.maxInt(u32), null);
    try ctx.out.print("{s} {s}/{s} \u{2014} #{d}\n", .{ if (blocks) "Issues blocked by" else "Dependencies of", at.repo.owner, at.repo.name, at.number });
    if (items.len == 0) try ctx.out.writeAll(if (blocks) "No blockers.\n" else "No dependencies.\n");
    for (items) |item| {
        const state = if (!std.mem.eql(u8, shape.text(item, "state"), "closed"))
            (if (shape.on(item, "pull_request.draft")) "draft" else "open")
        else if (shape.on(item, "pull_request.merged")) "merged" else "closed";
        try ctx.out.print("  #{d} {s} ({s})\n", .{ shape.int(item, "number"), try render.line(ctx, item, "title"), state });
    }
    return 0;
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    try exclusive(ctx, "a title", inv.arg(0) != null, "--web", inv.given("web"));
    try exclusive(ctx, "--body", inv.given("body"), "--body-file", inv.given("body-file"));
    try exclusive(ctx, "--body", inv.given("body"), "--template", inv.given("template"));
    try exclusive(ctx, "--no-template", inv.given("no-template"), "--template", inv.given("template"));
    if (inv.arg(0) == null and !inv.given("web")) return common.usage(ctx, "issue create needs a title or --web", .{});
    var t = try common.repository(ctx, inv, inv.get("repo"));
    if (inv.given("web")) {
        const url = shape.text(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "html_url");
        try ctx.openBrowser(try std.fmt.allocPrint(ctx.alloc, "{s}/issues/new", .{std.mem.trimEnd(u8, url, "/")}));
        return 0;
    }

    const given = inv.get("body") orelse try bodyFile(ctx, inv);
    const listed = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/issue_templates", .{}), .{});
    const known: json.Value = if (listed.ok()) try t.client.parseValue(listed.body) else .null;
    const has_templates = known == .array and known.array.items.len > 0;
    const config = try t.client.getValue(try t.repo.path(ctx.alloc, "/issue_config", .{}));
    var filled: form.Filled = undefined;
    if (inv.get("template")) |name| {
        if (!has_templates) return ctx.fail("{s}/{s} does not have any issue templates", .{ t.repo.owner, t.repo.name });
        const file = try templateFile(ctx, &t.client, t.repo, &.{ "issue_template", "ISSUE_TEMPLATE" }, name) orelse return ctx.fail("Could not find template '{s}'", .{name});
        filled = try form.fill(ctx, file, given);
    } else {
        if (shape.at(config, "blank_issues_enabled") == .bool and !shape.on(config, "blank_issues_enabled"))
            return ctx.fail("{s}/{s} requires using a template.\nPlease choose one with `--template <NAME>`.", .{ t.repo.owner, t.repo.name });
        if (has_templates and !inv.given("no-template"))
            return ctx.fail("{s}/{s} uses issue templates.\nPlease choose one with `--template <NAME>`,\nor use `--no-template` to write one from scratch.", .{ t.repo.owner, t.repo.name });
        filled = .{ .body = given orelse try edit(ctx, "fj.md", "") };
    }
    const milestone = if (inv.get("milestone")) |m| try milestoneId(ctx, &t.client, t.repo, m) else null;
    const made = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/issues", .{}), .{
        .title = inv.arg(0).?,
        .body = filled.body,
        .milestone = milestone,
        .labels = try templateLabels(ctx, &t.client, t.repo, filled.labels),
        .ref = filled.ref,
    });
    try ctx.err.print("created issue #{d}: {s}\n", .{ shape.int(made, "number"), try render.line(ctx, made, "title") });
    return 0;
}

/// The first file among the places Forgejo keeps templates: `folders` below
/// each of its directories, or with no name those paths themselves.
pub fn templateFile(ctx: *Ctx, client: *api.Client, r: repo.Repo, folders: []const []const u8, name: ?[]const u8) !?form.File {
    for ([_][]const u8{ ".forgejo", ".gitea", ".github", "docs" }) |dir| for (folders) |folder| for ([_][]const u8{ "md", "yml", "yaml" }) |ext| {
        const file = if (name) |n| try std.fmt.allocPrint(ctx.alloc, "{s}/{s}/{s}.{s}", .{ dir, folder, n, ext }) else try std.fmt.allocPrint(ctx.alloc, "{s}/{s}.{s}", .{ dir, folder, ext });
        const path = try r.path(ctx.alloc, "/raw/{s}", .{try api.escape(ctx.alloc, file)});
        const got = try client.raw(.GET, path, .{ .accept = "*/*" });
        if (got.ok()) return .{ .text = got.body, .form = !std.mem.eql(u8, ext, "md") };
        if (got.status != 404) return client.failStatus(.GET, path, got);
    };
    return null;
}

pub const labelsOf = templateLabels;

fn templates(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const listed = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/issue_templates", .{}), .{});
    const v: json.Value = if (listed.ok()) try t.client.parseValue(listed.body) else .null;
    const list: []const json.Value = if (v == .array) v.array.items else &.{};
    for (list) |item| {
        const file = std.fs.path.basenamePosix(try render.line(ctx, item, "file_name"));
        try ctx.out.writeAll(file[0 .. std.mem.lastIndexOfScalar(u8, file, '.') orelse file.len]);
        const name = try render.line(ctx, item, "name");
        if (name.len > 0) try ctx.out.print(" - {s}", .{name});
        try ctx.out.writeByte('\n');
        try wrapped(ctx, shape.text(item, "about"));
        try ctx.out.writeByte('\n');
    }
    const config = try t.client.getValue(try t.repo.path(ctx.alloc, "/issue_config", .{}));
    const links = shape.elements(config, "contact_links");
    for (links) |l| {
        try ctx.out.print("{s} - {s}\n", .{ try render.line(ctx, l, "url"), try render.line(ctx, l, "name") });
        try wrapped(ctx, shape.text(l, "about"));
        try ctx.out.writeByte('\n');
    }
    if (list.len + links.len == 0) try ctx.err.writeAll("No issue templates or contact info.\n");
    const blank = shape.at(config, "blank_issues_enabled") != .bool or shape.on(config, "blank_issues_enabled");
    try ctx.err.print("'--no-template' is {s}allowed\n", .{if (blank) "" else "not "});
    return 0;
}

/// A description, quoted and broken to 78 columns between words.
fn wrapped(ctx: *Ctx, text: []const u8) !void {
    if (text.len == 0) return;
    const clean = try term.clean(ctx.alloc, try std.mem.replaceOwned(u8, ctx.alloc, text, "\r\n", "\n"), true);
    var lines = std.mem.splitScalar(u8, if (std.mem.endsWith(u8, clean, "\n")) clean[0 .. clean.len - 1] else clean, '\n');
    while (lines.next()) |line| {
        var rest = line;
        while (rest.len > 4 * 78 or (std.unicode.utf8CountCodepoints(rest) catch break) > 78) {
            var at: usize = 78;
            while (at > 0 and rest[at] & 0xc0 == 0x80) at -= 1;
            if (at == 0) break;
            if (std.mem.lastIndexOfAny(u8, rest[0..at], " \t")) |space| at = space;
            try ctx.out.print("> {s}\n", .{rest[0..at]});
            rest = std.mem.trimStart(u8, rest[at..], " \t");
        }
        try ctx.out.print("> {s}\n", .{rest});
    }
}

const months = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

/// A time in the zone the server wrote it in: `12/26/26`.
fn shortDate(ctx: *Ctx, at: []const u8) ![]const u8 {
    const month, const day = try monthAndDay(ctx, at);
    return std.fmt.allocPrint(ctx.alloc, "{d}/{d}/{s}", .{ month, day, at[2..4] });
}

/// `December 26, 2026 at 12:02 AM`, with the seconds and a zone when asked.
pub fn longTime(ctx: *Ctx, at: []const u8, seconds: bool) ![]const u8 {
    const month, const day = try monthAndDay(ctx, at);
    const hour = std.fmt.parseInt(u8, at[11..13], 10) catch unreachable;
    const zone = if (!seconds) "" else if (std.mem.indexOfAnyPos(u8, at, 19, "+-")) |i| blk: {
        const offset = at[i..];
        if (std.mem.eql(u8, offset[1..], "00:00")) break :blk " GMT+0";
        break :blk try std.fmt.allocPrint(ctx.alloc, " GMT{s}", .{offset});
    } else " GMT+0";
    return std.fmt.allocPrint(ctx.alloc, "{s} {d}, {s} at {d}:{s}\u{202f}{s}{s}", .{
        months[month - 1],
        day,
        at[0..4],
        if (hour % 12 == 0) 12 else hour % 12,
        if (seconds) at[14..19] else at[14..16],
        if (hour < 12) "AM" else "PM",
        zone,
    });
}

/// `Dec`, for a commit's date.
pub fn shortMonth(ctx: *Ctx, at: []const u8) ![]const u8 {
    return months[(try monthAndDay(ctx, at))[0] - 1][0..3];
}

fn monthAndDay(ctx: *Ctx, at: []const u8) !struct { usize, u8 } {
    if (term.parseTime(at) == null) return ctx.fail("the server sent a time that is not one: {s}", .{try term.clean(ctx.alloc, at, false)});
    return .{ std.fmt.parseInt(usize, at[5..7], 10) catch unreachable, std.fmt.parseInt(u8, at[8..10], 10) catch unreachable };
}

fn milestoneSearch(ctx: *Ctx, inv: *const Invocation) !u8 {
    const state = try choice(ctx, inv, "state", &.{ "open", "closed", "all" }) orelse "open";
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const path = try t.repo.path(ctx.alloc, "/milestones?state={s}&name={s}", .{ state, try api.escape(ctx.alloc, inv.get("title") orelse "") });
    const items = try t.client.listValues(path, std.math.maxInt(u32), null);
    try ctx.out.print("{d} milestone{s}\n", .{ items.len, plural(items.len) });
    for (items) |m| try ctx.out.print("{s} ({s}) {d} open, {d} closed\n", .{ try render.line(ctx, m, "title"), stateOf(m), shape.int(m, "open_issues"), shape.int(m, "closed_issues") });
    return 0;
}

fn stateOf(item: json.Value) []const u8 {
    return if (std.mem.eql(u8, shape.text(item, "state"), "closed")) "closed" else "open";
}

fn showMilestone(ctx: *Ctx, m: json.Value) !void {
    try ctx.out.print("{s} ({s})\n{d} open, {d} closed\ncreated {s}, updated {s}\n", .{
        try render.line(ctx, m, "title"),
        stateOf(m),
        shape.int(m, "open_issues"),
        shape.int(m, "closed_issues"),
        try shortDate(ctx, shape.text(m, "created_at")),
        try shortDate(ctx, shape.text(m, "updated_at")),
    });
    const due = shape.text(m, "due_on");
    if (due.len > 0) try ctx.out.print("due: {s}\n", .{try shortDate(ctx, due)}) else try ctx.out.writeAll("no due date\n");
    const description = try term.clean(ctx.alloc, shape.text(m, "description"), true);
    if (description.len > 0) try ctx.out.print("\n{s}\n", .{description});
}

/// The open milestone with this title. The server's filter also matches part
/// of a title, too loose for a command that changes what it finds.
fn findMilestone(ctx: *Ctx, client: *api.Client, r: repo.Repo, title: []const u8) !json.Value {
    const items = try client.listValues(try r.path(ctx.alloc, "/milestones?name={s}", .{try api.escape(ctx.alloc, title)}), std.math.maxInt(u32), null);
    for (items) |m| if (std.mem.eql(u8, shape.text(m, "title"), title)) return m;
    for (items) |m| if (std.ascii.eqlIgnoreCase(shape.text(m, "title"), title)) return m;
    return ctx.fail("Could not find the specified milestone", .{});
}

/// A milestone given as its ID or its title.
pub fn milestoneId(ctx: *Ctx, client: *api.Client, r: repo.Repo, name: []const u8) !i64 {
    return std.fmt.parseInt(i64, name, 10) catch shape.int(try findMilestone(ctx, client, r, name), "id");
}

fn milestoneView(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const id = std.fmt.parseInt(i64, inv.arg(0).?, 10) catch {
        try showMilestone(ctx, try findMilestone(ctx, &t.client, t.repo, inv.arg(0).?));
        return 0;
    };
    try showMilestone(ctx, try t.client.getValue(try t.repo.path(ctx.alloc, "/milestones/{d}", .{id})));
    return 0;
}

fn milestoneCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const state = try choice(ctx, inv, "state", &.{ "open", "closed" });
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const made = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/milestones", .{}), .{
        .title = inv.arg(0).?,
        .description = try typed(ctx, inv, "description", ""),
        .state = state,
    });
    try showMilestone(ctx, made);
    return 0;
}

fn milestoneEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const state = try choice(ctx, inv, "state", &.{ "open", "closed" });
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const id = try milestoneId(ctx, &t.client, t.repo, inv.arg(0).?);
    const changed = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/milestones/{d}", .{id}), .{
        .title = inv.get("new-title"),
        .description = inv.get("description"),
        .state = state,
    });
    try showMilestone(ctx, changed);
    return 0;
}

fn milestoneDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try common.repository(ctx, inv, inv.get("repo"));
    const id = try milestoneId(ctx, &t.client, t.repo, inv.arg(0).?);
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/milestones/{d}", .{id}), .{});
    try ctx.out.writeAll("Milestone deleted\n");
    return 0;
}
