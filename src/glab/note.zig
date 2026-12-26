const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const mr = @import("mr.zig");
const available = @import("../capabilities.zig").available;
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const smith_common = @import("../cmd/common.zig");
const surface = @import("../shim/surface.zig");
const term = @import("../term.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;

pub const answers = [_]Tool.Answer{
    .{ .path = "mr note", .takes = &.{ "repo", "message", "unique" }, .run = create },
    .{ .path = "mr note create", .takes = &.{ "repo", "attach", "message", "unique", "file", "line", "old-line", "reply" }, .run = create },
    .{ .path = "mr note list", .takes = &(common.read_flags ++ [_][]const u8{ "file", "state", "type" }), .run = list },
    .{ .path = "mr note update", .takes = &.{ "repo", "attach", "message" }, .run = update },
    .{ .path = "mr note delete", .takes = &.{ "repo", "yes" }, .run = delete },
    .{ .path = "mr note resolve", .takes = &.{"repo"}, .run = resolve },
    .{ .path = "mr note reopen", .takes = &.{"repo"}, .run = resolve },
} ++ @import("draft.zig").answers;

pub const Thread = struct {
    id: []const u8,
    on_line: bool,
    notes: []const json.Value,
    summary: bool = false,

    fn resolved(t: Thread) bool {
        return shape.at(t.notes[0], "resolver") == .object;
    }

    fn at(t: Thread) []const u8 {
        return shape.text(t.notes[0], "created_at");
    }
};

pub const Filter = struct {
    resolved: ?bool = null,
    path: ?[]const u8 = null,
    on_line: ?bool = null,
};

pub fn threads(ctx: *Ctx, m: mr.Mr, filter: Filter) ![]const Thread {
    var all: std.ArrayList(Thread) = .empty;
    const alloc = ctx.alloc;
    if (filter.resolved == null and filter.path == null and filter.on_line != true) {
        for (try comments(m.at, m.number)) |c| try all.append(alloc, .{ .id = try std.fmt.allocPrint(alloc, "{d}", .{shape.int(c, "id")}), .on_line = false, .notes = try alloc.dupe(json.Value, &.{c}) });
    }
    if (filter.on_line != false or filter.resolved == null) {
        var lines: std.StringArrayHashMapUnmanaged(std.ArrayList(json.Value)) = .empty;
        for (try m.at.client.listValues(try m.at.path("/pulls/{d}/reviews", .{m.number}), 10_000, null)) |r| {
            if (shape.text(r, "body").len > 0 and filter.resolved == null and filter.path == null and filter.on_line != true) {
                var summary = try shapes.build(ctx, &.{.{ .name = "body" }}, r);
                try shapes.put(ctx, &summary, "user", shape.at(r, "user"));
                try shapes.put(ctx, &summary, "created_at", shape.text(r, "submitted_at"));
                try shapes.put(ctx, &summary, "updated_at", shape.text(r, "updated_at"));
                try all.append(alloc, .{ .id = try std.fmt.allocPrint(alloc, "review-{d}", .{shape.int(r, "id")}), .on_line = false, .summary = true, .notes = try alloc.dupe(json.Value, &.{summary}) });
            }
            if (filter.on_line == false or shape.int(r, "comments_count") == 0) continue;
            const found = try m.at.get("/pulls/{d}/reviews/{d}/comments", .{ m.number, shape.int(r, "id") });
            if (found != .array) continue;
            for (found.array.items) |c| {
                const key = try std.fmt.allocPrint(alloc, "{s}\x00{d}\x00{d}", .{ shape.text(c, "path"), shape.int(c, "position"), shape.int(c, "original_position") });
                const slot = try lines.getOrPutValue(alloc, key, .empty);
                try slot.value_ptr.append(alloc, c);
            }
        }
        for (lines.values()) |l| {
            std.mem.sort(json.Value, l.items, {}, olderNote);
            const t: Thread = .{ .id = try std.fmt.allocPrint(alloc, "{d}", .{shape.int(l.items[0], "id")}), .on_line = true, .notes = l.items };
            if (filter.resolved) |want| if (t.resolved() != want) continue;
            if (filter.path) |p| if (!std.mem.eql(u8, p, shape.text(t.notes[0], "path"))) continue;
            try all.append(alloc, t);
        }
    }
    std.mem.sort(Thread, all.items, {}, olderThread);
    return all.items;
}

fn seconds(text: []const u8) i64 {
    return term.parseTime(text) orelse 0;
}

fn olderNote(_: void, a: json.Value, b: json.Value) bool {
    return seconds(shape.text(a, "created_at")) < seconds(shape.text(b, "created_at"));
}

fn olderThread(_: void, a: Thread, b: Thread) bool {
    return seconds(a.at()) < seconds(b.at());
}

pub fn comments(at: *Place, n: i64) ![]const json.Value {
    return at.client.listValues(try at.path("/issues/{d}/comments", .{n}), 10_000, null);
}

pub fn noteJson(ctx: *Ctx, c: json.Value) !json.Value {
    var out = try shapes.build(ctx, &shapes.note_fields, c);
    if (shape.at(c, "id") != .integer) _ = out.object.orderedRemove("id");
    try shapes.put(ctx, &out, "system", false);
    return out;
}

pub fn asJson(ctx: *Ctx, all: []const Thread) !json.Value {
    var out: json.Array = .init(ctx.alloc);
    for (all) |t| {
        var notes: json.Array = .init(ctx.alloc);
        for (t.notes) |c| {
            var n = try noteJson(ctx, c);
            if (t.on_line) try shapes.put(ctx, &n, "type", "DiffNote") else try shapes.put(ctx, &n, "type", null);
            try shapes.put(ctx, &n, "resolvable", t.on_line);
            if (t.on_line) {
                try shapes.put(ctx, &n, "resolved", t.resolved());
                var where: json.Value = .{ .object = .empty };
                try shapes.put(ctx, &where, "position_type", "text");
                try shapes.put(ctx, &where, "head_sha", shape.text(c, "commit_id"));
                for ([_][]const u8{ "new_path", "old_path" }) |k| try shapes.put(ctx, &where, k, shape.text(c, "path"));
                if (shape.int(c, "position") > 0) try shapes.put(ctx, &where, "new_line", shape.int(c, "position"));
                if (shape.int(c, "original_position") > 0) try shapes.put(ctx, &where, "old_line", shape.int(c, "original_position"));
                try shapes.put(ctx, &n, "position", where);
            }
            try notes.append(n);
        }
        var item: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &item, "id", t.id);
        try shapes.put(ctx, &item, "individual_note", !t.on_line);
        try shapes.put(ctx, &item, "notes", json.Value{ .array = notes });
        try out.append(item);
    }
    return .{ .array = out };
}

pub fn print(ctx: *Ctx, all: []const Thread) !void {
    const w = ctx.out;
    for (all) |t| {
        for (t.notes, 0..) |c, i| {
            const indent = if (i > 0) "    " else "";
            try w.print("{s}@{s} {s} {s}", .{ indent, try common.clean(ctx, shape.text(c, "user.login")), if (i > 0) "replied" else "commented", try term.when(ctx, shape.text(c, "created_at")) });
            if (!t.summary) try w.print(" [note #{d}]", .{shape.int(c, "id")});
            if (i == 0 and t.on_line) {
                const new = shape.int(c, "position");
                try w.print(" on {s}:{d}{s}", .{ try common.clean(ctx, shape.text(c, "path")), if (new > 0) new else shape.int(c, "original_position"), if (t.resolved()) " (resolved)" else " (unresolved)" });
            }
            try w.writeByte('\n');
            var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, shape.text(c, "body"), "\r\n"), '\n');
            while (lines.next()) |l| try w.print("{s} {s}\n", .{ indent, try common.clean(ctx, l) });
            try w.writeByte('\n');
        }
    }
}

pub fn post(ctx: *Ctx, inv: *const Invocation, at: *Place, n: i64, body: []const u8) !u8 {
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    if (inv.on("unique")) for (try comments(at, n)) |c| {
        if (!std.mem.eql(u8, std.mem.trim(u8, shape.text(c, "body"), " \r\n"), std.mem.trim(u8, body, " \r\n"))) continue;
        try ctx.out.print("{s}\n", .{shape.text(c, "html_url")});
        return 0;
    };
    const made = try at.send(.POST, "/issues/{d}/comments", .{n}, .{ .body = body });
    try files.send(at, shape.int(made, "id"), .comment);
    try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
    return 0;
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.get("reply")) |raw| {
        try common.exclusive(ctx, inv, &.{ "reply", "file", "line", "old-line", "attach", "unique" });
        const id = try common.id(ctx, raw, "review comment id");
        const m = try mr.find(ctx, inv, inv.arg(0));
        if (!try available(&m.at.client, "/repos/{owner}/{repo}/pulls/{index}/comments/{id}/replies", "post")) return ctx.fail("threaded replies require Forgejo 18 or later", .{});
        const path = try m.at.path("/pulls/{d}/comments/{d}/replies", .{ m.number, id });
        const made = try discussion(ctx, m, path, try common.message(ctx, inv, ""));
        try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
        return 0;
    }
    const path = inv.get("file") orelse {
        if (inv.given("line") or inv.given("old-line")) return common.usage(ctx, "--line and --old-line need --file", .{});
        const m = try mr.find(ctx, inv, inv.arg(0));
        return post(ctx, inv, m.at, m.number, try common.message(ctx, inv, ""));
    };
    try common.exclusive(ctx, inv, &.{ "line", "old-line" });
    try common.exclusive(ctx, inv, &.{ "file", "unique", "attach" });
    const text = inv.get("line") orelse inv.get("old-line") orelse return common.usage(ctx, "Forgejo comments on a line, not on a file; pass --line or --old-line", .{});
    const at_line = try common.id(ctx, text, "line number");
    const m = try mr.find(ctx, inv, inv.arg(0));
    const body = try common.message(ctx, inv, "");
    const made = try m.at.send(.POST, "/pulls/{d}/reviews", .{m.number}, .{
        .event = "COMMENT",
        .commit_id = m.head(),
        .comments = .{.{ .path = path, .body = body, .new_position = if (inv.given("line")) at_line else 0, .old_position = if (inv.given("line")) 0 else at_line }},
    });
    const posted = if (ctx.dry_run != null) json.Value.null else try m.at.get("/pulls/{d}/reviews/{d}/comments", .{ m.number, shape.int(made, "id") });
    const first = if (posted == .array and posted.array.items.len > 0) posted.array.items[0] else made;
    try ctx.out.print("{s}\n", .{shape.text(first, "html_url")});
    return 0;
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "all", "resolved", "unresolved" });
    const kind = try common.choice(ctx, inv, "type", &.{ "all", "general", "diff" });
    const m = try mr.find(ctx, inv, inv.arg(0));
    const all = try threads(ctx, m, .{
        .resolved = if (std.mem.eql(u8, state, "all")) null else std.mem.eql(u8, state, "resolved"),
        .path = inv.get("file"),
        .on_line = if (std.mem.eql(u8, kind, "all")) null else std.mem.eql(u8, kind, "diff"),
    });
    if (as_json) return common.printJson(ctx, try asJson(ctx, all));
    if (all.len == 0) try ctx.out.writeAll("No discussions found.\n");
    try print(ctx, all);
    return 0;
}

const Chosen = struct { m: mr.Mr, id: i64, note: json.Value };

fn chosen(ctx: *Ctx, inv: *const Invocation) !Chosen {
    const id = try common.id(ctx, inv.positionals[inv.positionals.len - 1], "note id");
    const m = try mr.find(ctx, inv, if (inv.positionals.len > 1) inv.arg(0) else null);
    for (try threads(ctx, m, .{})) |t| for (t.notes) |c| if (!t.summary and shape.int(c, "id") == id) return .{ .m = m, .id = id, .note = c };
    return ctx.fail("!{d} has no note {d}", .{ m.number, id });
}

fn update(ctx: *Ctx, inv: *const Invocation) !u8 {
    const c = try chosen(ctx, inv);
    const files = try common.Attachments.open(ctx, inv);
    defer files.close();
    const made = try c.m.at.send(.PATCH, "/issues/comments/{d}", .{c.id}, .{ .body = try common.message(ctx, inv, shape.text(c.note, "body")) });
    try files.send(c.m.at, c.id, .comment);
    const url = shape.text(made, "html_url");
    try ctx.out.print("{s}\n", .{if (url.len > 0) url else shape.text(c.note, "html_url")});
    return 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const c = try chosen(ctx, inv);
    if (!inv.on("yes") and !ctx.interactive()) return common.usage(ctx, "--yes is needed to delete a note when not running interactively", .{});
    if (!try common.confirmed(ctx, inv, "Delete note {d} from !{d}?", .{ c.id, c.m.number })) return error.Canceled;
    try c.m.at.delete("/issues/comments/{d}", .{c.id});
    try ctx.out.print("✓ Deleted note {d} from !{d}\n", .{ c.id, c.m.number });
    return 0;
}

pub fn subscription(at: *Place, n: i64, method: api.Client.Method) !bool {
    const who = try common.me(at.ctx, &at.client);
    const r = try at.client.call(method, try at.path("/issues/{d}/subscriptions/{s}", .{ n, try api.escape(at.ctx.alloc, who) }), .{});
    return r.status == 201;
}

pub const Extras = struct {
    labels: []const i64,
    unlabels: []const i64,
    assignees: ?[]const []const u8,
    milestone: ?i64,
    lock: ?bool,

    pub fn init(ctx: *Ctx, inv: *const Invocation, at: *Place, item: json.Value, said: *std.ArrayList([]const u8)) !Extras {
        const alloc = ctx.alloc;
        const labels = try common.listed(ctx, inv, "label");
        const unlabels = try common.listed(ctx, inv, "unlabel");
        if (labels.len > 0) try said.append(alloc, try std.fmt.allocPrint(alloc, "added labels {s}", .{try std.mem.join(alloc, ", ", labels)}));
        if (unlabels.len > 0) try said.append(alloc, try std.fmt.allocPrint(alloc, "removed labels {s}", .{try std.mem.join(alloc, ", ", unlabels)}));
        var assignees: ?[]const []const u8 = null;
        if (inv.on("unassign")) {
            assignees = &.{};
            try said.append(alloc, "unassigned all users");
        } else if (inv.given("assignee")) {
            assignees = try common.people(ctx, &at.client, "assignee", try common.listed(ctx, inv, "assignee"), shape.elements(item, "assignees"));
            try said.append(alloc, try std.fmt.allocPrint(alloc, "assigned to {s}", .{if (assignees.?.len > 0) try std.mem.join(alloc, ", ", assignees.?) else "no one"}));
        }
        var milestone: ?i64 = null;
        if (inv.get("milestone")) |name| {
            const none = name.len == 0 or std.mem.eql(u8, name, "0");
            milestone = if (none) 0 else try smith_common.milestoneId(ctx, &at.client, at.repo, name);
            try said.append(alloc, if (none) "removed milestone" else try std.fmt.allocPrint(alloc, "added milestone \"{s}\"", .{name}));
        }
        const lock: ?bool = if (inv.on("lock-discussion")) true else if (inv.on("unlock-discussion")) false else null;
        if (lock) |l| try said.append(alloc, if (l) "locked discussion" else "unlocked discussion");
        return .{
            .labels = try smith_common.labelIds(ctx, &at.client, at.repo, labels),
            .unlabels = try smith_common.labelIds(ctx, &at.client, at.repo, unlabels),
            .assignees = assignees,
            .milestone = milestone,
            .lock = lock,
        };
    }

    pub fn apply(e: *const Extras, ctx: *Ctx, at: *Place, n: i64) !void {
        if (e.labels.len > 0) _ = try at.send(.POST, "/issues/{d}/labels", .{n}, .{ .labels = e.labels });
        for (e.unlabels) |id| try at.delete("/issues/{d}/labels/{d}", .{ n, id });
        var change: json.Value = .{ .object = .empty };
        if (e.assignees) |names| {
            var list_: json.Array = .init(ctx.alloc);
            for (names) |name| try list_.append(common.string(name));
            try shapes.put(ctx, &change, "assignees", json.Value{ .array = list_ });
        }
        if (e.milestone) |id| try shapes.put(ctx, &change, "milestone", id);
        if (change.object.count() > 0) _ = try at.send(.PATCH, "/issues/{d}", .{n}, change);
        if (e.lock) |l| if (l) {
            _ = try at.send(.PUT, "/issues/{d}/lock", .{n}, .{});
        } else try at.delete("/issues/{d}/lock", .{n});
    }
};

fn discussion(ctx: *Ctx, m: mr.Mr, path: []const u8, text: ?[]const u8) !json.Value {
    const body = if (text) |b| try json.Stringify.valueAlloc(ctx.alloc, .{ .body = b }, .{}) else null;
    const r = try m.at.client.raw(.POST, path, .{ .body = body });
    if (r.status == 404) return ctx.fail("review thread not found, or server lacks Forgejo 18 discussion support", .{});
    if (!r.ok()) return m.at.client.failStatus(.POST, path, r);
    if (r.body.len == 0) return .null;
    return m.at.client.parseValue(r.body);
}

fn resolve(ctx: *Ctx, inv: *const Invocation) !u8 {
    const c = try chosen(ctx, inv);
    if (shape.text(c.note, "path").len == 0) return ctx.fail("only inline review threads can be resolved", .{});
    const action = if (common.eql(inv.path(), "mr note resolve")) @as([]const u8, "resolve") else "unresolve";
    const route = try std.mem.concat(ctx.alloc, u8, &.{ "/repos/{owner}/{repo}/pulls/comments/{id}/", action });
    if (!try available(&c.m.at.client, route, "post")) return ctx.fail("review thread resolution requires Forgejo 18 or later", .{});
    _ = try discussion(ctx, c.m, try c.m.at.path("/pulls/comments/{d}/{s}", .{ c.id, action }), null);
    try ctx.out.print("Updated thread {d} on !{d}\n", .{ c.id, c.m.number });
    return 0;
}
