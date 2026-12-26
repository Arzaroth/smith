const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const metadata = @import("gt_metadata.zig");
const select = common.write_flags ++ [_][]const u8{"by-name"};
const fields = common.write_flags ++ [_][]const u8{ "deadline", "description", "description-file", "editor", "title" };
pub const answers = [_]Tool.Answer{
    .{ .path = "milestone create", .takes = &(fields ++ [_][]const u8{ "force", "state" }), .run = write },
    .{ .path = "milestone edit", .takes = &(fields ++ [_][]const u8{"by-name"}), .run = write },
    .{ .path = "milestone close", .takes = &select, .run = state },
    .{ .path = "milestone reopen", .takes = &select, .run = state },
    .{ .path = "milestone delete", .takes = &(select ++ [_][]const u8{"yes"}), .run = remove },
    .{ .path = "milestone issue list", .takes = &(common.in_repo ++ [_][]const u8{ "by-name", "kind", "state" }), .run = list },
    .{ .path = "milestone issue add", .takes = &select, .run = assign },
    .{ .path = "milestone issue remove", .takes = &select, .run = assign },
};

fn id(ctx: *Ctx, item: json.Value) !i64 {
    const n = shape.int(item, "id");
    if (n <= 0) return ctx.fail("server returned a milestone without an ID", .{});
    return n;
}

fn write(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const create = eql(u8, inv.path(), "milestone create");
    if (create and inv.given("title") and inv.arg(0) != null) return common.usage(ctx, "use a title argument or --title", .{});
    var title = inv.get("title");
    if (create and title == null) title = inv.arg(0) orelse if (ctx.interactive()) try ctx.prompt("Milestone title") else return common.usage(ctx, "missing milestone title", .{});
    if (title) |v| if (code.blank(v)) return common.usage(ctx, "expected a nonempty milestone title", .{});
    var desc = try common.written(ctx, inv, "description", "description-file");
    if (desc != null and inv.on("editor")) return common.usage(ctx, "--editor conflicts with a supplied description", .{});
    const deadline = try common.deadline(ctx, inv);
    const desired = try common.choice(ctx, inv, "state", &.{ "open", "closed" });
    var t = try target.repository(ctx, inv, null);
    const all = try metadata.milestones(ctx, &t);
    var old: ?json.Value = if (create) null else try metadata.find(ctx, all, "milestone", "title", inv.arg(0).?, inv.on("by-name"));
    if (title) |name| if (metadata.namesake(all, "title", name, old) != null) {
        if (!inv.on("force")) return ctx.fail("milestone {s} already exists", .{name});
        old = try metadata.find(ctx, all, "milestone", "title", name, true);
    };
    const bare = !create and title == null and desc == null and deadline == null;
    if (bare and !inv.on("editor") and !ctx.interactive()) return common.usage(ctx, "specify a milestone field to edit", .{});
    if (inv.on("editor") or bare) desc = try ctx.editText("MILESTONE.md", if (old) |m| shape.text(m, "description") else "");
    const path = if (old) |m| try t.repo.path(ctx.alloc, "/milestones/{d}", .{try id(ctx, m)}) else try t.repo.path(ctx.alloc, "/milestones", .{});
    const due: ?[]const u8 = if (deadline) |d| if (d.len > 0) d else if (old != null) "0001-01-01T00:00:00Z" else null else null;
    const change = struct { title: ?[]const u8, description: ?[]const u8, due_on: ?[]const u8, state: ?[]const u8 }{
        .title = title,
        .description = desc,
        .due_on = due,
        .state = if (old == null or inv.given("state")) desired else null,
    };
    var result = try t.client.sendValue(if (old != null) .PATCH else .POST, path, change);
    try metadata.milestonePage(ctx, &t, &result);
    return p.one(result, shapes.milestone_fields);
}

fn remove(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    var item = try metadata.milestone(ctx, &t, inv.arg(0).?, inv.on("by-name"));
    const path = try t.repo.path(ctx.alloc, "/milestones/{d}", .{try id(ctx, item)});
    try common.confirm(ctx, inv, "Delete milestone {s} in {s}?", .{ shape.text(item, "title"), try t.repo.fullName(ctx.alloc) });
    _ = try t.client.call(.DELETE, path, .{});
    try metadata.milestonePage(ctx, &t, &item);
    return p.one(item, shapes.milestone_fields);
}

fn state(ctx: *Ctx, inv: *const Invocation) !u8 {
    var batch = try common.Batch.init(ctx, inv, inv.positionals.len);
    var t = try target.repository(ctx, inv, null);
    const all = try metadata.milestones(ctx, &t);
    const desired: []const u8 = if (eql(u8, inv.path(), "milestone close")) "closed" else "open";
    for (inv.positionals) |arg| try batch.add(arg, changeState(ctx, &t, all, arg, inv.on("by-name"), desired));
    return batch.finish(shapes.milestone_fields);
}

fn changeState(ctx: *Ctx, t: *target.Place, all: []const json.Value, arg: []const u8, by_name: bool, desired: []const u8) !json.Value {
    var m = try metadata.find(ctx, all, "milestone", "title", arg, by_name);
    if (!eql(u8, shape.text(m, "state"), desired)) m = try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/milestones/{d}", .{try id(ctx, m)}), .{ .state = desired });
    try metadata.milestonePage(ctx, t, &m);
    return m;
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const filter = try common.choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    const kind = try common.choice(ctx, inv, "kind", &.{ "all", "issues", "pulls" });
    var t = try target.repository(ctx, inv, null);
    const m = try metadata.milestone(ctx, &t, inv.arg(0).?, inv.on("by-name"));
    var q = try common.Query.init(ctx, "{s}?state={s}&milestones={d}", .{ try t.repo.path(ctx.alloc, "/issues", .{}), filter, try id(ctx, m) });
    if (!eql(u8, kind, "all")) try q.add("type", kind);
    return p.list(try p.fetch(&t.client, q.path.items, null), shapes.issue_fields, &.{ "number", "state", "title", "labels" });
}

fn assign(ctx: *Ctx, inv: *const Invocation) !u8 {
    var batch = try common.Batch.init(ctx, inv, inv.positionals.len - 1);
    var sel = try common.references(ctx, inv, inv.positionals[1..]);
    const m = try metadata.milestone(ctx, &sel.place, inv.arg(0).?, inv.on("by-name"));
    const mid = try id(ctx, m);
    for (sel.numbers, inv.positionals[1..]) |n, arg| try batch.add(arg, assignOne(ctx, &sel.place, n, mid, eql(u8, inv.path(), "milestone issue remove")));
    return batch.finish(shapes.issue_fields);
}

fn assignOne(ctx: *Ctx, t: *target.Place, n: u64, mid: i64, detach: bool) !json.Value {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}", .{n});
    const old = try t.client.getValue(path);
    const current = shape.int(old, "milestone.id");
    if ((current == mid) != detach) return old;
    const wanted = if (detach) 0 else mid;
    const result = try t.client.sendValue(.PATCH, path, .{ .milestone = wanted });
    if (ctx.dry_run == null and shape.int(result, "milestone.id") != wanted) return ctx.fail("the server did not update the milestone on #{d}", .{n});
    return result;
}
