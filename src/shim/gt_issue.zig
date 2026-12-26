//! gt's issues, other than reading them.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const common = @import("gt_common.zig");
const discussion = @import("gt_discussion.zig");
const metadata = @import("gt_metadata.zig");
const read = @import("gt_read.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const state_flags = &common.write_flags ++ &[_][]const u8{"comment"};

pub const answers = [_]Tool.Answer{
    .{ .path = "issue close", .takes = state_flags, .run = close },
    .{ .path = "issue reopen", .takes = state_flags, .run = reopen },
    .{ .path = "issue create", .takes = &(common.write_flags ++ [_][]const u8{ "assignee", "attachment", "blocked-by", "blocking", "body", "body-file", "deadline", "editor", "label", "milestone", "project", "ref", "title", "web" }), .run = create },
    .{ .path = "issue edit", .takes = &(common.write_flags ++ own_edit_flags), .run = edit },
    .{ .path = "issue delete", .takes = &(common.repo_flags ++ [_][]const u8{ "host", "user", "yes" }), .run = delete },
};

const own_edit_flags = [_][]const u8{ "add-assignee", "add-blocked-by", "add-blocking", "add-label", "add-project", "body", "body-file", "deadline", "editor", "milestone", "ref", "remove-assignee", "remove-blocked-by", "remove-blocking", "remove-label", "remove-milestone", "remove-project", "set-assignees", "set-labels", "title" };

pub const refusals = [_]Tool.Refusal{};

fn close(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "closed", "Closed");
}

fn reopen(ctx: *Ctx, inv: *const Invocation) !u8 {
    return setState(ctx, inv, "open", "Reopened");
}

fn setState(ctx: *Ctx, inv: *const Invocation, state: []const u8, past: []const u8) !u8 {
    var chosen = try common.references(ctx, inv, inv.positionals);
    var batch = try common.Batch.init(ctx, inv, chosen.numbers.len);
    for (chosen.numbers) |n| {
        const label = try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n});
        try batch.add(label, changeState(ctx, inv, &chosen.place, n, state, past));
    }
    return batch.finish(shapes.issue_fields);
}

fn changeState(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64, state: []const u8, past: []const u8) !json.Value {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}", .{n});
    const current = try t.client.getValue(path);
    const noun = common.noun(current);
    const title = try common.titled(ctx, t.repo, n, current);
    const merged = shape.on(current, "pull_request.merged");
    const now = if (merged) "merged" else shape.text(current, "state");
    if (std.mem.eql(u8, now, state) or (merged and std.mem.eql(u8, state, "closed"))) {
        try common.warn(ctx, "{c}{s} {s} is already {s}", .{ std.ascii.toUpper(noun[0]), noun[1..], title, now });
        return current;
    }
    if (merged) return ctx.fail("pull request {s} is already merged; it cannot be reopened", .{title});
    const posted = try common.leaveComment(ctx, inv, t, n);
    const item = t.client.sendValue(.PATCH, path, .{ .state = state }) catch |e| {
        try posted.withdraw(ctx, t);
        return e;
    };
    try common.done(ctx, inv, "{s} {s} {s}", .{ past, noun, title });
    return item;
}

/// The values of a flag that takes a list; a blank one among them is a mistake.
pub fn names(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (try discussion.repeated(ctx, inv, flag)) |value| {
        if (value.len == 0) continue;
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |name| {
            if (discussion.blank(name)) return common.usage(ctx, "--{s} takes names, not a blank one", .{flag});
            try all.append(ctx.alloc, name);
        }
    }
    return all.items;
}

/// `--milestone`: null when absent, "0" for none.
pub fn milestoneName(ctx: *Ctx, inv: *const Invocation) !?[]const u8 {
    const name = std.mem.trim(u8, inv.get("milestone") orelse return if (inv.on("remove-milestone")) "0" else null, " \t");
    if (inv.on("remove-milestone")) return common.usage(ctx, "--milestone cannot be combined with --remove-milestone", .{});
    if (name.len == 0) return common.usage(ctx, "--milestone takes a title or ID, or 0 for none", .{});
    return name;
}

pub fn milestoneId(ctx: *Ctx, t: *target.Place, name: ?[]const u8) !?i64 {
    const n = name orelse return null;
    return if (std.mem.eql(u8, n, "0")) 0 else shape.int(try metadata.milestone(ctx, t, n, false), "id");
}

/// Forgejo keeps projects out of its API.
pub fn refuseProjects(ctx: *Ctx, inv: *const Invocation, flags: []const []const u8) !void {
    for (flags) |flag| for (try discussion.repeated(ctx, inv, flag)) |name| {
        if (discussion.blank(name)) return common.usage(ctx, "--{s} takes a title or ID", .{flag});
        return ctx.fail("--{s} cannot work here: Forgejo has no API for projects", .{flag});
    };
}

/// A dependency to add or remove between the issue at hand and another.
pub const Dependency = struct {
    flag: []const u8,
    raw: []const u8,
    /// As given, until `resolve` settles it.
    selected: ?[]const u8,
    owner: []const u8 = "",
    name: []const u8 = "",
    n: u64,
    add: bool,
    /// Whether the issue at hand blocks the other, and not the reverse.
    blocks: bool,

    pub const Flag = struct { name: []const u8, add: bool, blocks: bool };

    pub const creating = [_]Flag{
        .{ .name = "blocked-by", .add = true, .blocks = false },
        .{ .name = "blocking", .add = true, .blocks = true },
    };

    /// Removals come first: turning a dependency around would otherwise be
    /// refused as a circle.
    pub const editing = [_]Flag{
        .{ .name = "remove-blocked-by", .add = false, .blocks = false },
        .{ .name = "remove-blocking", .add = false, .blocks = true },
        .{ .name = "add-blocked-by", .add = true, .blocks = false },
        .{ .name = "add-blocking", .add = true, .blocks = true },
    };

    pub fn parse(ctx: *Ctx, inv: *const Invocation, flags: []const Flag) ![]Dependency {
        var all: std.ArrayList(Dependency) = .empty;
        for (flags) |flag| for (try names(ctx, inv, flag.name)) |raw| {
            const ref = common.reference(std.mem.trim(u8, raw, " ")) orelse return common.usage(ctx, "--{s} takes N, #N, OWNER/REPO#N or a URL, not \"{s}\"", .{ flag.name, raw });
            try all.append(ctx.alloc, .{ .flag = flag.name, .raw = raw, .selected = ref.repo, .n = ref.number, .add = flag.add, .blocks = flag.blocks });
        };
        return all.items;
    }

    /// Settles the repositories and refuses changes at odds with each other
    /// or with `numbers`, the issues being edited.
    pub fn resolve(ctx: *Ctx, t: *const target.Place, numbers: []const u64, all: []Dependency) ![]const Dependency {
        var kept: std.ArrayList(Dependency) = .empty;
        next: for (all) |*d| {
            d.owner = t.repo.owner;
            d.name = t.repo.name;
            if (d.selected) |s| {
                const spec = repo.parseSpec(s) orelse return common.usage(ctx, "--{s} {s} names no repository", .{ d.flag, d.raw });
                if (spec.host) |h| if (!std.ascii.eqlIgnoreCase(h, t.client.host.name)) return common.usage(ctx, "--{s} {s} is on another server than {s}/{s}", .{ d.flag, d.raw, t.repo.owner, t.repo.name });
                d.owner = spec.owner;
                d.name = spec.name;
            }
            const here = std.ascii.eqlIgnoreCase(d.owner, t.repo.owner) and std.ascii.eqlIgnoreCase(d.name, t.repo.name);
            if (here and std.mem.indexOfScalar(u64, numbers, d.n) != null) return common.usage(ctx, "--{s} {s}: an issue cannot block itself", .{ d.flag, d.raw });
            for (kept.items) |k| {
                if (k.n != d.n or !std.ascii.eqlIgnoreCase(k.owner, d.owner) or !std.ascii.eqlIgnoreCase(k.name, d.name)) continue;
                if (k.blocks == d.blocks and k.add == d.add) continue :next;
                if (k.blocks == d.blocks or (k.add and d.add)) return common.usage(ctx, "--{s} {s} cannot be combined with --{s} {s}", .{ k.flag, k.raw, d.flag, d.raw });
            }
            try kept.append(ctx.alloc, d.*);
        }
        return kept.items;
    }

    /// Fails when the other issue cannot be read, ahead of creating anything.
    pub fn check(d: *const Dependency, ctx: *Ctx, client: *api.Client) !void {
        const path = try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/{s}/issues/{d}", .{ d.owner, d.name, d.n });
        const r = try client.raw(.GET, path, .{});
        if (r.status == 404) return common.usage(ctx, "--{s} {s}: no such issue", .{ d.flag, d.raw });
        if (!r.ok()) return client.failStatus(.GET, path, r);
    }

    pub fn apply(d: *const Dependency, ctx: *Ctx, t: *target.Place, n: u64) !void {
        const path = try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, if (d.blocks) "blocks" else "dependencies" });
        const method: api.Client.Method = if (d.add) .POST else .DELETE;
        const r = try t.client.raw(method, path, .{ .body = try json.Stringify.valueAlloc(ctx.alloc, .{ .index = d.n, .owner = d.owner, .repo = d.name }, .{}) });
        if (r.ok()) return;
        // The server fails when there is nothing to change.
        const said = api.errorMessage(ctx.alloc, r.body) orelse "";
        for ([_][]const u8{ "issue dependency does already exist", "issue dependency does not exist" }) |same| if (std.ascii.findIgnoreCase(said, same) != null) return;
        return t.client.failStatus(method, path, r);
    }
};

/// The people among `logins`, `@me` spelled out and each once.
pub fn people(ctx: *Ctx, client: *api.Client, logins: []const []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (logins) |login| {
        const name = if (std.mem.eql(u8, std.mem.trim(u8, login, " "), "@me")) try target.me(ctx, client) else login;
        if (!holds(all.items, name)) try all.append(ctx.alloc, name);
    }
    return all.items;
}

fn holds(logins: []const []const u8, login: []const u8) bool {
    for (logins) |l| if (std.ascii.eqlIgnoreCase(l, login)) return true;
    return false;
}

/// What was asked of an issue and must be found on it afterwards: Forgejo
/// drops what the author of an issue may not set without saying so.
pub const Asked = struct {
    labels: []const i64 = &.{},
    milestone: ?i64 = null,
    assigned: []const []const u8 = &.{},
    unassigned: []const []const u8 = &.{},
    /// Of nobody else.
    only_assigned: bool = false,
    /// "" for none.
    deadline: ?[]const u8 = null,

    /// Whether all of it is there; says what is not.
    pub fn granted(a: Asked, ctx: *Ctx, item: json.Value) !bool {
        if (ctx.dry_run != null) return true;
        var missing: std.ArrayList([]const u8) = .empty;
        for (a.labels) |id| {
            for (shape.elements(item, "labels")) |l| {
                if (shape.int(l, "id") == id) break;
            } else {
                try missing.append(ctx.alloc, "the labels");
                break;
            }
        }
        if (a.milestone) |m| if (shape.int(item, "milestone.id") != m) try missing.append(ctx.alloc, "the milestone");
        var now: std.ArrayList([]const u8) = .empty;
        for (shape.elements(item, "assignees")) |u| try now.append(ctx.alloc, shape.text(u, "login"));
        const differs = for (a.assigned) |login| {
            if (!holds(now.items, login)) break true;
        } else for (now.items) |login| {
            if (holds(a.unassigned, login) or (a.only_assigned and !holds(a.assigned, login))) break true;
        } else false;
        if (differs) try missing.append(ctx.alloc, "the assignees");
        if (a.deadline) |d| {
            const due = term.parseTime(shape.text(item, "due_date"));
            // The server ends the day in its own time zone.
            const close_enough = if (term.parseTime(d)) |want| due != null and @abs(@as(i128, due.?) - want) <= 14 * 3600 else due == null;
            if (!close_enough) try missing.append(ctx.alloc, "the due date");
        }
        if (missing.items.len == 0) return true;
        try ctx.err.print("#{d} was saved without {s}: the server leaves out what you may not change\n", .{ shape.int(item, "number"), try std.mem.join(ctx.alloc, ", ", missing.items) });
        return false;
    }
};

/// `issue create --template` names an issue template, not an output format.
fn withoutTemplate(ctx: *Ctx, inv: *const Invocation) !Invocation {
    var kept: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (!std.mem.eql(u8, n, "template")) {
        try kept.append(ctx.alloc, n);
        try values.append(ctx.alloc, v);
    };
    var other = inv.*;
    other.names = kept.items;
    other.values = values.items;
    return other;
}

fn refuseEditorWithBody(ctx: *Ctx, inv: *const Invocation) !void {
    if (inv.on("editor")) for ([_][]const u8{ "body", "body-file" }) |flag| if (inv.given(flag)) return common.usage(ctx, "--editor cannot be combined with --{s}", .{flag});
    if (inv.given("body") and inv.given("body-file")) return common.usage(ctx, "--body cannot be combined with --body-file", .{});
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, &try withoutTemplate(ctx, inv));
    try refuseEditorWithBody(ctx, inv);
    const milestone = try milestoneName(ctx, inv);
    const labels = try names(ctx, inv, "label");
    const logins = try names(ctx, inv, "assignee");
    const template_name = std.mem.trim(u8, inv.get("template") orelse "", " ");
    if (inv.given("template") and template_name.len == 0) return common.usage(ctx, "--template cannot be empty", .{});
    const blockers = try Dependency.parse(ctx, inv, &Dependency.creating);
    try refuseProjects(ctx, inv, &.{"project"});
    const files = try discussion.openFiles(ctx, try discussion.repeated(ctx, inv, "attachment"));
    defer discussion.closeFiles(ctx, files);
    const due = try common.deadline(ctx, inv);
    if (due) |d| if (d.len == 0) return common.usage(ctx, "--deadline cannot be empty", .{});
    const web = inv.on("web");
    const elsewhere = [_][]const u8{ "assignee", "attachment", "blocked-by", "blocking", "deadline", "editor", "label", "milestone", "ref" };
    var bare = !web and !inv.given("title") and !inv.given("body") and !inv.given("body-file");
    for (elsewhere) |flag| if (inv.given(flag)) {
        if (web) return common.usage(ctx, "--{s} cannot be combined with --web: the browser only receives the title and body", .{flag});
        bare = false;
    };
    var title = inv.get("title") orelse "";
    if (!web and title.len == 0) {
        if (std.mem.eql(u8, inv.get("body-file") orelse "", "-")) return common.usage(ctx, "--body-file - requires --title", .{});
        if (!ctx.interactive()) return common.usage(ctx, "issue create requires --title", .{});
    } else if (!web and discussion.blank(title)) return common.usage(ctx, "the title cannot be empty", .{});
    var body = try common.written(ctx, inv, "body", "body-file");

    var t = try target.repository(ctx, inv, null);
    const dependencies = try Dependency.resolve(ctx, &t, &.{}, blockers);
    const template: json.Value = if (template_name.len > 0) try issueTemplate(ctx, &t, template_name) else .null;
    if (web) {
        var q = try common.Query.init(ctx, "{s}", .{try t.repo.webUrl(ctx.alloc, "/issues/new", .{})});
        if (template != .null) try q.add("template", shape.text(template, "file_name"));
        if (title.len > 0) try q.add("title", title);
        if (body) |b| if (b.len > 0) try q.add("body", b);
        try ctx.openBrowser(q.path.items);
        return 0;
    }
    if (title.len == 0) {
        title = try ctx.prompt("Title:");
        if (discussion.blank(title)) return common.usage(ctx, "the title cannot be empty", .{});
    }
    if (inv.on("editor") or bare) body = try ctx.editText("ISSUE.md", shape.text(template, "content"));
    const milestone_id = try milestoneId(ctx, &t, milestone);
    const suggested = if (inv.given("label")) &.{} else shape.elements(template, "labels");
    const known: metadata.Labels = if (labels.len + suggested.len > 0) try .load(ctx, &t, suggested.len > 0 or metadata.Labels.needsShared(labels)) else .{ .own = &.{}, .shared = &.{} };
    const label_ids = try known.ids(ctx, labels);
    const from_template = try templateLabels(ctx, &known, suggested);
    for (dependencies) |d| try d.check(ctx, &t.client);
    const assignees = try people(ctx, &t.client, logins);
    const ref = inv.get("ref") orelse shape.text(template, "ref");

    const New = struct { title: []const u8, body: []const u8, ref: ?[]const u8, assignees: ?[]const []const u8, due_date: ?[]const u8, milestone: ?i64, labels: ?[]const i64 };
    const item = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/issues", .{}), New{
        .title = title,
        .body = body orelse shape.text(template, "content"),
        .ref = if (ref.len > 0) ref else null,
        .assignees = if (assignees.len > 0) assignees else null,
        .due_date = due,
        .milestone = if (milestone_id orelse 0 > 0) milestone_id else null,
        .labels = if (label_ids.len > 0) label_ids else if (from_template.len > 0) from_template else null,
    });
    const number = shape.int(item, "number");
    if (ctx.dry_run == null and number <= 0) return ctx.fail("the server did not return a valid issue number", .{});
    const n: u64 = @intCast(@max(0, number));
    try common.done(ctx, inv, "Created issue {s}", .{try common.titled(ctx, t.repo, n, item)});
    var complete = try (Asked{ .labels = label_ids, .milestone = milestone_id, .assigned = assignees, .deadline = due }).granted(ctx, item);
    if (!try discussion.attach(ctx, &t.client, try t.repo.path(ctx.alloc, "/issues/{d}/assets", .{n}), files, "the issue")) complete = false;
    for (dependencies) |d| d.apply(ctx, &t, n) catch |e| switch (e) {
        error.Reported, error.AuthRequired => {
            try ctx.err.print("issue #{d} was created, but --{s} {s} failed; set it with `gt issue edit {d} --add-{s} {s}`\n", .{ n, d.flag, d.raw, n, d.flag, d.raw });
            complete = false;
        },
        else => return e,
    };
    try discussion.created(ctx, &p, item, shapes.issue_fields, shape.text(item, "html_url"));
    return if (complete) 0 else 1;
}

fn issueTemplate(ctx: *Ctx, t: *target.Place, name: []const u8) !json.Value {
    const all = try t.client.getValue(try t.repo.path(ctx.alloc, "/issue_templates", .{}));
    var known: std.ArrayList([]const u8) = .empty;
    if (all == .array) for (all.array.items) |template| {
        if (std.ascii.eqlIgnoreCase(shape.text(template, "name"), name)) return template;
        try known.append(ctx.alloc, shape.text(template, "name"));
    };
    if (known.items.len == 0) return ctx.fail("there is no issue template \"{s}\": {s}/{s} has none", .{ name, t.repo.owner, t.repo.name });
    return ctx.fail("there is no issue template \"{s}\", only {s}", .{ name, try std.mem.join(ctx.alloc, ", ", known.items) });
}

/// A template may name labels the repository lacks: they are left out, as on
/// the page for a new issue.
fn templateLabels(ctx: *Ctx, known: *const metadata.Labels, wanted: []const json.Value) ![]const i64 {
    var ids: std.ArrayList(i64) = .empty;
    for (wanted) |w| {
        if (w != .string or discussion.blank(w.string)) continue;
        const found = known.match(w.string);
        switch (if (found == .several) known.match(try std.mem.concat(ctx.alloc, u8, &.{ "repo:", w.string })) else found) {
            .one => |id| if (std.mem.indexOfScalar(i64, ids.items, id) == null) try ids.append(ctx.alloc, id),
            else => try common.warn(ctx, "the label \"{s}\" of the issue template was left out: the repository has no such label", .{w.string}),
        }
    }
    return ids.items;
}

const Edit = struct {
    title: ?[]const u8 = null,
    body: ?[]const u8 = null,
    ref: ?[]const u8 = null,
    milestone: ?i64 = null,
    due_date: ?[]const u8 = null,
    unset_due_date: ?bool = null,
    assignees: ?[]const []const u8 = null,

    fn empty(e: Edit) bool {
        inline for (comptime std.meta.fieldNames(Edit)) |name| if (@field(e, name) != null) return false;
        return true;
    }
};

const LabelEdit = struct { set: ?[]const i64 = null, add: []const i64 = &.{}, remove: []const i64 = &.{} };

const Changes = struct {
    fields: Edit = .{},
    labels: LabelEdit = .{},
    dependencies: []const Dependency = &.{},
    add_assignees: []const []const u8 = &.{},
    remove_assignees: []const []const u8 = &.{},
    asked: Asked = .{},
};

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    try refuseEditorWithBody(ctx, inv);
    const touched = for (own_edit_flags) |flag| {
        if (inv.given(flag)) break true;
    } else false;
    if (!touched and !ctx.interactive()) return common.usage(ctx, "nothing to edit; pass a flag such as --title or --add-label", .{});
    if (inv.on("editor") and inv.positionals.len != 1) return common.usage(ctx, "--editor edits one issue", .{});
    const milestone = try milestoneName(ctx, inv);
    const due = try common.deadline(ctx, inv);
    var c: Changes = .{ .fields = .{ .title = inv.get("title"), .ref = inv.get("ref") } };
    if (c.fields.title) |title| if (discussion.blank(title)) return common.usage(ctx, "the title cannot be empty", .{});
    c.fields.body = try common.written(ctx, inv, "body", "body-file");
    if (due) |d| if (d.len > 0) {
        c.fields.due_date = d;
    } else {
        c.fields.unset_due_date = true;
    };
    for ([_][]const u8{ "assignee", "label" }) |kind| {
        const set = try std.fmt.allocPrint(ctx.alloc, "set-{s}s", .{kind});
        for ([_][]const u8{ "add", "remove" }) |verb| {
            const flag = try std.fmt.allocPrint(ctx.alloc, "{s}-{s}", .{ verb, kind });
            if (inv.given(set) and inv.given(flag)) return common.usage(ctx, "--{s} cannot be combined with --{s}", .{ set, flag });
        }
    }
    const set_logins = try names(ctx, inv, "set-assignees");
    const add_logins = try names(ctx, inv, "add-assignee");
    const remove_logins = try names(ctx, inv, "remove-assignee");
    const set_labels = try names(ctx, inv, "set-labels");
    const add_labels = try names(ctx, inv, "add-label");
    const remove_labels = try names(ctx, inv, "remove-label");
    try refuseBoth(ctx, "label", add_labels, remove_labels);
    try refuseBoth(ctx, "assignee", add_logins, remove_logins);
    const dependencies = try Dependency.parse(ctx, inv, &Dependency.editing);
    try refuseProjects(ctx, inv, &.{ "add-project", "remove-project" });
    const editing = !c.fields.empty() or inv.on("editor") or milestone != null or inv.given("set-labels") or inv.given("set-assignees") or
        add_logins.len + remove_logins.len + add_labels.len + remove_labels.len > 0;
    if (touched and !editing and dependencies.len == 0) return common.usage(ctx, "nothing to edit; pass a flag such as --title or --add-label", .{});

    var chosen = try common.references(ctx, inv, inv.positionals);
    const t = &chosen.place;
    var batch = try common.Batch.init(ctx, inv, chosen.numbers.len);
    c.dependencies = try Dependency.resolve(ctx, t, chosen.numbers, dependencies);
    c.fields.milestone = try milestoneId(ctx, t, milestone);
    if (set_labels.len + add_labels.len + remove_labels.len > 0) {
        const known: metadata.Labels = try .load(ctx, t, metadata.Labels.needsShared(set_labels) or metadata.Labels.needsShared(add_labels) or metadata.Labels.needsShared(remove_labels));
        c.labels = .{ .set = if (inv.given("set-labels")) try known.ids(ctx, set_labels) else null, .add = try known.ids(ctx, add_labels), .remove = try known.ids(ctx, remove_labels) };
    } else if (inv.given("set-labels")) c.labels.set = &.{};
    c.add_assignees = try people(ctx, &t.client, add_logins);
    c.remove_assignees = try people(ctx, &t.client, remove_logins);
    try refuseBoth(ctx, "assignee", c.add_assignees, c.remove_assignees);
    try metadata.checkLabelChanges(ctx, c.labels.add, c.labels.remove);
    if (inv.given("set-assignees")) c.fields.assignees = try people(ctx, &t.client, set_logins);
    if (inv.on("editor")) {
        const current = try t.client.getValue(try t.repo.path(ctx.alloc, "/issues/{d}", .{chosen.numbers[0]}));
        c.fields.body = try ctx.editText("ISSUE.md", shape.text(current, "body"));
    }
    c.asked = .{
        .milestone = c.fields.milestone,
        .assigned = c.fields.assignees orelse c.add_assignees,
        .unassigned = c.remove_assignees,
        .only_assigned = c.fields.assignees != null,
        .deadline = due,
    };

    var complete = true;
    for (chosen.numbers) |n| {
        if (!touched) try askForEdits(ctx, t, n, &c.fields);
        try batch.add(try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n}), editOne(ctx, inv, &batch.printer, t, n, c, &complete));
    }
    const code = try batch.finish(shapes.issue_fields);
    return if (code != 0 or complete) code else 1;
}

fn refuseBoth(ctx: *Ctx, kind: []const u8, add: []const []const u8, remove: []const []const u8) !void {
    for (add) |a| for (remove) |r| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, a, " "), std.mem.trim(u8, r, " "))) {
        return common.usage(ctx, "--add-{s} \"{s}\" cannot be combined with --remove-{s} \"{s}\"", .{ kind, a, kind, r });
    };
}

/// On a terminal, `issue edit` without flags asks for the title and body.
fn askForEdits(ctx: *Ctx, t: *target.Place, n: u64, fields: *Edit) !void {
    const current = try t.client.getValue(try t.repo.path(ctx.alloc, "/issues/{d}", .{n}));
    const title = shape.text(current, "title");
    const body = shape.text(current, "body");
    fields.* = .{};
    const asked = try ctx.prompt(try std.fmt.allocPrint(ctx.alloc, "Title ({s}):", .{try term.clean(ctx.alloc, title, false)}));
    if (!discussion.blank(asked) and !std.mem.eql(u8, asked, title)) fields.title = asked;
    if (!try ctx.confirm("Edit the body?", false)) return;
    const written = try ctx.editText("ISSUE.md", body);
    if (!std.mem.eql(u8, written, body)) fields.body = written;
}

fn editOne(ctx: *Ctx, inv: *const Invocation, p: *const common.Printer, t: *target.Place, n: u64, c: Changes, complete: *bool) !json.Value {
    for (c.dependencies) |d| try d.apply(ctx, t, n);
    const path = try t.repo.path(ctx.alloc, "/issues/{d}", .{n});
    var fields = c.fields;
    var item: json.Value = .null;
    if (c.add_assignees.len + c.remove_assignees.len > 0) {
        // Forgejo has no endpoint to add or remove one, only to set them all.
        item = try t.client.getValue(path);
        var logins: std.ArrayList([]const u8) = .empty;
        for (shape.elements(item, "assignees")) |u| if (!holds(c.remove_assignees, shape.text(u, "login"))) try logins.append(ctx.alloc, shape.text(u, "login"));
        for (c.add_assignees) |login| if (!holds(logins.items, login)) try logins.append(ctx.alloc, login);
        fields.assignees = logins.items;
    }
    if (!fields.empty()) item = try t.client.sendValue(.PATCH, path, fields);
    const labels = try t.repo.path(ctx.alloc, "/issues/{d}/labels", .{n});
    const relabeled = c.labels.set != null or c.labels.add.len + c.labels.remove.len > 0;
    for (c.labels.remove) |id| _ = try t.client.call(.DELETE, try std.fmt.allocPrint(ctx.alloc, "{s}/{d}", .{ labels, id }), .{});
    if (c.labels.add.len > 0) _ = try t.client.sendValue(.POST, labels, .{ .labels = c.labels.add });
    if (c.labels.set) |ids| _ = try t.client.sendValue(.PUT, labels, .{ .labels = ids });
    if (item == .null or relabeled) item = try t.client.getValue(path);
    try common.done(ctx, inv, "Edited {s} {s}", .{ common.noun(item), try common.titled(ctx, t.repo, n, item) });
    if (!try c.asked.granted(ctx, item)) complete.* = false;
    try read.dependencies(p, t, &item, n);
    return item;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    var chosen = try common.references(ctx, inv, inv.positionals);
    const t = &chosen.place;
    const titles = try ctx.alloc.alloc([]const u8, chosen.numbers.len);
    for (chosen.numbers, titles) |n, *title| {
        const item = try t.client.getValue(try t.repo.path(ctx.alloc, "/issues/{d}", .{n}));
        title.* = try common.titled(ctx, t.repo, n, item);
        if (shape.at(item, "pull_request") == .object) return ctx.fail("{s} is a pull request; use `gt pr delete {d}`", .{ title.*, n });
    }
    if (titles.len == 1) {
        try common.confirm(ctx, inv, "Delete issue {s}?", .{titles[0]});
    } else try common.confirm(ctx, inv, "Delete {d} issues of {s}/{s}, {s}?", .{ titles.len, t.repo.owner, t.repo.name, try std.mem.join(ctx.alloc, ", ", titles) });
    var batch = try common.Batch.init(ctx, inv, titles.len);
    for (chosen.numbers, titles) |n, title| {
        try batch.add(try std.fmt.allocPrint(ctx.alloc, "#{d}", .{n}), deleteOne(ctx, inv, t, n, title));
    }
    return batch.finish(shapes.issue_fields);
}

fn deleteOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, n: u64, title: []const u8) !json.Value {
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/issues/{d}", .{n}), .{});
    try common.done(ctx, inv, "Deleted issue {s}", .{title});
    return .null;
}
