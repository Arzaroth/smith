//! `gt pr edit`.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const repo = @import("../repo.zig");
const common = @import("gt_common.zig");
const metadata = @import("gt_pull_metadata.zig");
const pulls = @import("gt_pull_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const eql = std.mem.eql;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

pub const flags = [_][]const u8{
    "add-assignee",          "add-blocked-by",  "add-blocking",      "add-label",    "add-project",
    "add-reviewer",          "base",            "body",              "body-file",    "deadline",
    "allow-maintainer-edit", "draft",           "editor",            "milestone",    "ready",
    "remove-assignee",       "remove-blocking", "remove-blocked-by", "remove-label", "remove-milestone",
    "remove-project",        "remove-reviewer", "set-assignees",     "set-labels",   "title",
};

/// The numbers stand in the order the server can take them: a dependency
/// turned around is circular until the old one is gone.
const dependency_flags = [_]Dependency{
    .{ .flag = "remove-blocked-by", .add = false, .path = "dependencies" },
    .{ .flag = "remove-blocking", .add = false, .path = "blocks" },
    .{ .flag = "add-blocked-by", .add = true, .path = "dependencies" },
    .{ .flag = "add-blocking", .add = true, .path = "blocks" },
};

const Dependency = struct {
    flag: []const u8,
    add: bool,
    path: []const u8,
    raw: []const u8 = "",
    on: common.Reference = .{ .number = 0 },
    owner: []const u8 = "",
    name: []const u8 = "",

    fn same(a: Dependency, b: Dependency) bool {
        return a.on.number == b.on.number and eqlIgnoreCase(a.owner, b.owner) and eqlIgnoreCase(a.name, b.name);
    }
};

fn readDependencies(ctx: *Ctx, inv: *const Invocation) ![]Dependency {
    var all: std.ArrayList(Dependency) = .empty;
    inline for (dependency_flags) |kind| for (inv.names, inv.values) |given, value| {
        if (!eql(u8, given, kind.flag) or value.len == 0) continue;
        var parts = std.mem.splitScalar(u8, value, ',');
        while (parts.next()) |raw| {
            var d = kind;
            d.raw = raw;
            d.on = common.reference(raw) orelse return common.usage(ctx, "--{s} takes N, #N, OWNER/REPO#N or a URL, not \"{s}\"", .{ kind.flag, raw });
            if (d.on.number == 0) return common.usage(ctx, "--{s} takes N, #N, OWNER/REPO#N or a URL, not \"{s}\"", .{ kind.flag, raw });
            try all.append(ctx.alloc, d);
        }
    };
    return all.items;
}

/// Finds each repository, and refuses changes that contradict each other.
fn resolveDependencies(ctx: *Ctx, t: *target.Place, n: u64, given: []Dependency) ![]const Dependency {
    var out: std.ArrayList(Dependency) = .empty;
    next: for (given) |*d| {
        d.owner, d.name = .{ t.repo.owner, t.repo.name };
        if (d.on.repo) |raw| {
            const spec = repo.parseSpec(raw) orelse return common.usage(ctx, "--{s} {s}: invalid repository", .{ d.flag, d.raw });
            if (spec.host) |h| if (!t.client.host.matches(h)) return common.usage(ctx, "--{s} {s} is on {s}, not on {s} with {s}/{s}", .{ d.flag, d.raw, h, t.client.host.name, t.repo.owner, t.repo.name });
            d.owner, d.name = .{ spec.owner, spec.name };
        }
        if (d.on.number == n and eqlIgnoreCase(d.owner, t.repo.owner) and eqlIgnoreCase(d.name, t.repo.name))
            return common.usage(ctx, "--{s} {s} names the edited pull request, which cannot block itself", .{ d.flag, d.raw });
        for (out.items) |seen| {
            if (!seen.same(d.*)) continue;
            if (eql(u8, seen.path, d.path)) {
                if (seen.add != d.add) return common.usage(ctx, "{s}/{s}#{d} is both added and removed", .{ d.owner, d.name, d.on.number });
                continue :next;
            }
            if (seen.add and d.add) return common.usage(ctx, "--{s} {s} cannot be combined with --{s} {s}", .{ seen.flag, seen.raw, d.flag, d.raw });
        }
        try out.append(ctx.alloc, d.*);
    }
    return out.items;
}

/// What a request has already changed when a later one fails.
const Saved = struct {
    ctx: *Ctx,
    any: bool = false,

    fn check(s: *Saved, result: anyerror!void) !void {
        result catch |e| {
            if (s.any) try s.ctx.err.writeAll("the changes sent before this one were saved\n");
            return e;
        };
        s.any = true;
    }
};

/// Labels or people as `--set-*`, `--add-*` and `--remove-*` name them.
fn Changes(comptime T: type) type {
    return struct {
        set: ?[]const T = null,
        add: []const T = &.{},
        remove: []const T = &.{},

        fn any(c: @This()) bool {
            return c.set != null or c.add.len > 0 or c.remove.len > 0;
        }
    };
}

fn readChanges(ctx: *Ctx, inv: *const Invocation, comptime kind: []const u8) !Changes([]const u8) {
    const set = "set-" ++ kind ++ "s";
    for ([_][]const u8{ "add-" ++ kind, "remove-" ++ kind }) |other| if (inv.given(set) and inv.given(other)) return common.usage(ctx, "--" ++ set ++ " cannot be combined with --{s}", .{other});
    const c: Changes([]const u8) = .{
        .set = if (inv.given(set)) try metadata.names(ctx, inv, set, kind) else null,
        .add = try metadata.names(ctx, inv, "add-" ++ kind, kind),
        .remove = try metadata.names(ctx, inv, "remove-" ++ kind, kind),
    };
    for (c.add) |name| if (metadata.hasName(c.remove, name)) return common.usage(ctx, "{s} {s} is both added and removed", .{ kind, name });
    return c;
}

/// The logins assigned after `changes`.
fn assigned(ctx: *Ctx, item: json.Value, changes: Changes([]const u8)) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (changes.set) |all| {
        for (all) |name| if (!metadata.hasName(out.items, name)) try out.append(ctx.alloc, name);
        return out.items;
    }
    for (shape.elements(item, "assignees")) |user| {
        const name = shape.text(user, "login");
        if (!metadata.hasName(changes.remove, name)) try out.append(ctx.alloc, name);
    }
    for (changes.add) |name| if (!metadata.hasName(out.items, name)) try out.append(ctx.alloc, name);
    return out.items;
}

const nothing = "nothing to edit; pass a flag such as --title";

const IssueEdit = struct {
    assignees: ?[]const []const u8 = null,
    body: ?[]const u8 = null,
    due_date: ?[]const u8 = null,
    milestone: ?i64 = null,
    title: ?[]const u8 = null,
    unset_due_date: ?bool = null,
};

const PullEdit = struct {
    allow_maintainer_edit: ?bool = null,
    base: ?[]const u8 = null,
    body: ?[]const u8 = null,
    due_date: ?[]const u8 = null,
    /// gt always sends it; 0 leaves the milestone as it is here.
    milestone: i64 = 0,
    title: ?[]const u8 = null,
    unset_due_date: ?bool = null,
};

pub fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const asks = for (flags) |name| {
        if (inv.given(name)) break false;
    } else true;
    if (asks and !ctx.interactive()) return common.usage(ctx, nothing, .{});
    const draft = inv.on("draft");
    const ready = inv.on("ready");
    if (draft and ready) return common.usage(ctx, "--draft cannot be combined with --ready", .{});
    if (inv.on("editor")) for ([_][]const u8{ "body", "body-file" }) |name| if (inv.given(name)) return common.usage(ctx, "--editor cannot be combined with --{s}", .{name});
    if (inv.on("remove-milestone") and inv.given("milestone")) return common.usage(ctx, "--milestone cannot be combined with --remove-milestone", .{});
    try metadata.checkMilestone(ctx, inv);
    const due = try common.deadline(ctx, inv);
    var asked = try metadata.Reviewers.read(ctx, inv, "add-reviewer");
    var withdrawn = try metadata.Reviewers.read(ctx, inv, "remove-reviewer");
    if ((inv.given("add-reviewer") or inv.given("remove-reviewer")) and asked.none() and withdrawn.none()) return common.usage(ctx, "supply at least one reviewer or team", .{});
    for ([_][2][]const []const u8{ .{ asked.people(), withdrawn.people() }, .{ asked.team_reviewers orelse &.{}, withdrawn.team_reviewers orelse &.{} } }) |pair| {
        for (pair[0]) |name| if (metadata.hasName(pair[1], name)) return common.usage(ctx, "reviewer {s} is both added and removed", .{name});
    }
    var people = try readChanges(ctx, inv, "assignee");
    const label_names = try readChanges(ctx, inv, "label");
    var title = inv.get("title");
    if (title) |s| if (std.mem.trim(u8, s, " \t\r\n").len == 0) return common.usage(ctx, "pull request title cannot be empty", .{});
    var body = try common.written(ctx, inv, "body", "body-file");
    var base = inv.get("base");
    if (base) |s| if (std.mem.trim(u8, s, " \t").len == 0) return common.usage(ctx, "--base cannot be empty", .{});
    const maintainer: ?bool = if (inv.given("allow-maintainer-edit")) inv.on("allow-maintainer-edit") else null;
    const named_dependencies = try readDependencies(ctx, inv);
    const projects = inv.given("add-project") or inv.given("remove-project");
    if (!asks and !projects and title == null and body == null and base == null and maintainer == null and due == null and !draft and !ready and
        !inv.on("editor") and !inv.given("milestone") and !inv.on("remove-milestone") and asked.none() and withdrawn.none() and
        !people.any() and !label_names.any() and named_dependencies.len == 0) return common.usage(ctx, nothing, .{});

    var chosen = try pulls.select(ctx, inv, inv.arg(0), true);
    const t = &chosen.place;
    const n = chosen.number;
    try asked.localTeams(ctx, t, "add-reviewer");
    try withdrawn.localTeams(ctx, t, "remove-reviewer");
    const dependencies = try resolveDependencies(ctx, t, n, named_dependencies);
    try metadata.refuseProjects(ctx, inv, &.{ "add-project", "remove-project" });
    const wanted = inv.get("milestone") orelse "";
    const milestone: ?i64 = if (inv.on("remove-milestone") or (inv.given("milestone") and (wanted.len == 0 or eql(u8, wanted, "0")))) 0 else if (wanted.len > 0) try metadata.milestone(ctx, t, wanted) else null;
    const reviewers_change = !asked.none() or !withdrawn.none();
    if (asked.reviewers) |r| asked.reviewers = try metadata.expandMe(ctx, &t.client, r);
    if (withdrawn.reviewers) |r| withdrawn.reviewers = try metadata.expandMe(ctx, &t.client, r);
    if (people.set) |all| people.set = try metadata.expandMe(ctx, &t.client, all);
    people.add = try metadata.expandMe(ctx, &t.client, people.add);
    people.remove = try metadata.expandMe(ctx, &t.client, people.remove);
    for (people.add) |name| if (metadata.hasName(people.remove, name)) return common.usage(ctx, "assignee {s} is both added and removed", .{name});
    for (asked.people()) |name| if (metadata.hasName(withdrawn.people(), name)) return common.usage(ctx, "reviewer {s} is both added and removed", .{name});
    for ([_][]const []const u8{ asked.people(), withdrawn.people() }) |names| {
        for (names, 0..) |name, i| if (metadata.hasName(names[0..i], name)) return common.usage(ctx, "reviewer {s} is repeated", .{name});
    }
    const labels: Changes(i64) = .{
        .set = if (label_names.set) |all| try metadata.labels(ctx, t, all) else null,
        .add = try metadata.labels(ctx, t, label_names.add),
        .remove = try metadata.labels(ctx, t, label_names.remove),
    };

    try @import("gt_metadata.zig").checkLabelChanges(ctx, labels.add, labels.remove);
    const before = try pulls.view(ctx, t, n);
    if (metadata.hasName(asked.people(), shape.text(before, "user.login"))) if (asked.reviewers != null and eqlIgnoreCase(try target.me(ctx, &t.client), shape.text(before, "user.login")))
        return common.usage(ctx, "--add-reviewer cannot include @me; the author of a pull request does not review it", .{});
    if (asks) try interview(ctx, before, &title, &base, &body);
    if (base) |b| if (eql(u8, b, shapes.headName(before)) and eqlIgnoreCase(shapes.headRepository(before), try t.repo.fullName(ctx.alloc)))
        return common.usage(ctx, "--base cannot be the head branch \"{s}\"", .{b});
    if (title != null or draft or ready) {
        const marked = if (draft or ready) draft else shape.on(before, "draft");
        const text = title orelse shape.text(before, "title");
        title = if (marked or ready) try pulls.draftTitle(ctx.alloc, text, marked) else text;
        if (std.mem.trim(u8, title.?, " \t").len == 0) return common.usage(ctx, "removing the draft marker leaves an empty title; pass --title", .{});
    }
    if (inv.on("editor")) body = std.mem.trimEnd(u8, try ctx.editText("PULL_REQUEST.md", shape.text(before, "body")), " \t\r\n");
    if (asks and title == null and base == null and body == null) {
        try common.warn(ctx, "No changes to pull request {s}", .{try common.titled(ctx, t.repo, n, before)});
        return pulls.result(&p, t, before);
    }
    try metadata.checkUsers(ctx, &t.client, try std.mem.concat(ctx.alloc, []const u8, &.{ asked.people(), withdrawn.people() }));
    if (asked.team_reviewers != null) try asked.checkTeams(ctx, t);
    if (withdrawn.team_reviewers != null) try withdrawn.checkTeams(ctx, t);

    var saved: Saved = .{ .ctx = ctx };
    for (dependencies) |d| try saved.check(t.client.sendNoContent(if (d.add) .POST else .DELETE, try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, d.path }), .{ .index = d.on.number, .owner = d.owner, .repo = d.name }));
    if (!withdrawn.none()) try saved.check(withdrawn.send(ctx, t, .DELETE, n));
    if (!asked.none()) try saved.check(asked.send(ctx, t, .POST, n));

    const due_date: ?[]const u8 = if (due) |d| (if (d.len > 0) d else null) else null;
    const unset: ?bool = if (due) |d| (if (d.len == 0) true else null) else null;
    var after: ?json.Value = null;
    if (labels.any() or people.any() or milestone != null) {
        const change: IssueEdit = .{ .title = title, .body = body, .due_date = due_date, .unset_due_date = unset, .milestone = milestone, .assignees = if (people.any()) try assigned(ctx, before, people) else null };
        if (title != null or body != null or due != null or milestone != null or people.any()) try saved.check(send(t, .PATCH, try t.repo.path(ctx.alloc, "/issues/{d}", .{n}), change));
        if (base != null or maintainer != null) after = try editPull(ctx, t, n, &saved, .{ .base = base, .allow_maintainer_edit = maintainer });
        try sendLabels(ctx, t, n, &saved, labels);
        after = try pulls.view(ctx, t, n);
    } else if (title != null or body != null or base != null or maintainer != null or due != null) {
        after = try editPull(ctx, t, n, &saved, .{ .title = title, .body = body, .base = base, .allow_maintainer_edit = maintainer, .due_date = due_date, .unset_due_date = unset });
    } else if (reviewers_change) after = try pulls.view(ctx, t, n);
    var item = after orelse before;
    try common.done(ctx, inv, "Edited pull request {s}", .{try common.titled(ctx, t.repo, n, item)});
    const left_out = try leftOut(ctx, inv, item, milestone, if (people.any()) try assigned(ctx, before, people) else null, due);
    try pulls.dependencies(&p, t, &item, n);
    _ = try pulls.result(&p, t, item);
    if (left_out.len == 0) return 0;
    try ctx.err.print("pull request #{d} was edited without {s}: the server leaves out what needs write access to the pull requests of {s}/{s}\n", .{ n, left_out, t.repo.owner, t.repo.name });
    return 1;
}

fn send(t: *target.Place, method: api.Client.Method, path: []const u8, payload: anytype) !void {
    _ = try t.client.sendValue(method, path, payload);
}

fn editPull(ctx: *Ctx, t: *target.Place, n: u64, saved: *Saved, change: PullEdit) !json.Value {
    const r = t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}), change);
    try saved.check(if (r) |_| {} else |e| e);
    return r;
}

/// Last, as an author who may not set labels may still make the other
/// changes.
fn sendLabels(ctx: *Ctx, t: *target.Place, n: u64, saved: *Saved, labels: Changes(i64)) !void {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}/labels", .{n});
    for (labels.remove) |id| {
        const r = t.client.call(.DELETE, try std.fmt.allocPrint(ctx.alloc, "{s}/{d}", .{ path, id }), .{});
        try saved.check(if (r) |_| {} else |e| e);
    }
    if (labels.set) |ids| return saved.check(t.client.sendNoContent(.PUT, path, .{ .labels = ids }));
    if (labels.add.len > 0) try saved.check(t.client.sendNoContent(.POST, path, .{ .labels = labels.add }));
}

/// Forgejo drops these changes without an error when the account may not make
/// them.
fn leftOut(ctx: *Ctx, inv: *const Invocation, item: json.Value, milestone: ?i64, people: ?[]const []const u8, due: ?[]const u8) ![]const u8 {
    if (ctx.dry_run != null) return "";
    var missing: std.ArrayList([]const u8) = .empty;
    if (milestone) |id| if (id != shape.int(item, "milestone.id")) try missing.append(ctx.alloc, if (inv.given("milestone")) "--milestone" else "--remove-milestone");
    if (people) |wanted| {
        const have = shape.elements(item, "assignees");
        const same = have.len == wanted.len and for (have) |user| {
            if (!metadata.hasName(wanted, shape.text(user, "login"))) break false;
        } else true;
        if (!same) for ([_][]const u8{ "set-assignees", "add-assignee", "remove-assignee" }) |name| {
            if (inv.given(name)) try missing.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "--{s}", .{name}));
        };
    }
    if (due) |d| {
        const now = shape.text(item, "due_date");
        if (d.len == 0 and now.len > 0 or d.len > 0 and term.parseTime(now) != term.parseTime(d)) try missing.append(ctx.alloc, "--deadline");
    }
    return std.mem.join(ctx.alloc, ", ", missing.items);
}

/// Asks for what is edited most; just Enter keeps a value.
fn interview(ctx: *Ctx, item: json.Value, title: *?[]const u8, base: *?[]const u8, body: *?[]const u8) !void {
    const current = try pulls.draftTitle(ctx.alloc, shape.text(item, "title"), false);
    const new_title = try ctx.promptOrEnd(try std.fmt.allocPrint(ctx.alloc, "Title ({s}):", .{try term.clean(ctx.alloc, current, false)})) orelse return error.Canceled;
    if (new_title.len > 0 and !eql(u8, new_title, current)) title.* = new_title;
    const onto = shape.text(item, "base.ref");
    const new_base = try ctx.promptOrEnd(try std.fmt.allocPrint(ctx.alloc, "Base branch ({s}):", .{onto})) orelse return error.Canceled;
    if (new_base.len > 0 and !eql(u8, new_base, onto)) base.* = new_base;
    if (!try ctx.confirm("Edit the body in your editor?", false)) return;
    const text = std.mem.trimEnd(u8, try ctx.editText("PULL_REQUEST.md", shape.text(item, "body")), " \t\r\n");
    if (!eql(u8, text, shape.text(item, "body"))) body.* = text;
}
