const std = @import("std");
const Value = std.json.Value;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const capabilities = @import("../capabilities.zig");
const common = @import("gt_common.zig");
const meta = @import("gt_metadata.zig");
const target = @import("gt_target.zig");
const shape = @import("shape.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
const fmt = std.fmt.allocPrint;
const scope = [_][]const u8{ "account", "org" };
const select = common.write_flags ++ scope ++ [_][]const u8{"by-name"};
const changes = common.write_flags ++ scope ++ [_][]const u8{ "title", "description", "card-type" };

pub const answers = [_]Tool.Answer{
    .{ .path = "project list", .takes = &(common.in_repo ++ scope ++ [_][]const u8{"state"}), .run = list },
    .{ .path = "project view", .takes = &(select ++ [_][]const u8{"web"}), .run = view },
    .{ .path = "project create", .takes = &(changes ++ [_][]const u8{"force"}), .run = write },
    .{ .path = "project edit", .takes = &(changes ++ [_][]const u8{"by-name"}), .run = write },
    .{ .path = "project close", .takes = &select, .run = batch },
    .{ .path = "project reopen", .takes = &select, .run = batch },
    .{ .path = "project delete", .takes = &(scope ++ [_][]const u8{ "host", "user", "repo", "remote", "by-name", "yes" }), .run = batch },
};

const fields = shape.sorted(&.{
    .{ .name = "card_type" },
    .{ .name = "closed_issues", .as = .int_or_null },
    .{ .name = "created_at", .as = .time },
    .{ .name = "description" },
    .{ .name = "id", .as = .int },
    .{ .name = "open_issues", .as = .int_or_null },
    .{ .name = "state", .from = "status" },
    .{ .name = "title" },
    .{ .name = "type", .from = "owner_type" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url" },
});

comptime {
    @import("gt_code.zig").covers("project list", fields);
}

const Boards = struct {
    client: api.Client,
    path: []const u8,
    page: []const u8,
    schema: []const u8,

    fn open(ctx: *Ctx, inv: *const Invocation) !Boards {
        const a = ctx.alloc;
        const org = inv.get("org");
        if (org == null and !inv.on("account")) {
            const t = try target.repository(ctx, inv, null);
            return .{ .client = t.client, .path = try t.repo.path(a, "/projects", .{}), .page = try t.repo.webUrl(a, "/projects", .{}), .schema = "/repos/{username}/{reponame}/projects" };
        }
        if ((org != null and inv.on("account")) or inv.given("repo") or inv.given("remote")) return common.usage(ctx, "choose one project scope: repository, --org or --account", .{});
        var client = try target.server(ctx, inv);
        const owner = org orelse try target.me(ctx, &client);
        if (!target.segment(owner)) return common.usage(ctx, "invalid project owner", .{});
        const key = try api.escape(a, owner);
        return .{
            .client = client,
            .path = try fmt(a, "/{s}/{s}/projects", .{ if (org != null) "orgs" else "users", key }),
            .page = try fmt(a, "{s}/{s}/-/projects", .{ try client.host.webBase(a), key }),
            .schema = if (org != null) "/orgs/{org}/projects" else "/users/{username}/projects",
        };
    }

    fn all(b: *Boards) ![]Value {
        if (!try capabilities.available(&b.client, b.schema, "get"))
            return b.client.ctx.fail("project boards require Forgejo 18 or later", .{});
        const max_boards = 10000;
        const items = try b.client.listValues(b.path, max_boards + 1, null);
        if (items.len > max_boards) return b.client.ctx.fail("too many projects to identify a board safely", .{});
        for (items) |*v| try b.decorate(v, null);
        return items;
    }

    fn decorate(b: *Boards, v: *Value, expected: ?i64) !void {
        const ctx = b.client.ctx;
        const id = shape.int(v.*, "id");
        if (id <= 0 or (expected != null and id != expected.?) or shape.text(v.*, "title").len == 0) return ctx.fail("invalid project returned by server", .{});
        try v.object.put(ctx.alloc, "url", .{ .string = try fmt(ctx.alloc, "{s}/{d}", .{ b.page, id }) });
    }

    fn url(b: *Boards, item: Value) ![]const u8 {
        return fmt(b.client.ctx.alloc, "{s}/{d}", .{ b.path, shape.int(item, "id") });
    }

    fn patch(b: *Boards, item: Value, payload: anytype) !Value {
        const path = try b.url(item);
        try b.client.sendNoContent(.PATCH, path, payload);
        if (b.client.ctx.dry_run != null) return item;
        var updated = try b.client.getValue(path);
        try b.decorate(&updated, shape.int(item, "id"));
        return updated;
    }
};

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const state = try common.choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    var b = try Boards.open(ctx, inv);
    const items = try b.all();
    var n: usize = 0;
    for (items) |item| {
        if (!eql(u8, state, "all") and !eql(u8, shape.text(item, "status"), state)) continue;
        items[n] = item;
        n += 1;
    }
    try p.hint(n);
    return p.list(p.window(items[0..n]), fields, &.{ "id", "title", "state" });
}

fn find(ctx: *Ctx, inv: *const Invocation, all: []const Value, raw: []const u8) !Value {
    return meta.find(ctx, all, "project", "title", raw, inv.on("by-name") or std.mem.indexOfScalar(u8, raw, '_') != null);
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var b = try Boards.open(ctx, inv);
    const item = try find(ctx, inv, try b.all(), inv.arg(0).?);
    if (try common.web(ctx, inv, shape.text(item, "url"))) return 0;
    return p.one(item, fields);
}

fn write(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const create = eql(u8, inv.path(), "project create");
    if (create and inv.given("title") and inv.arg(0) != null) return common.usage(ctx, "supply the title only once", .{});
    var title = inv.get("title");
    if (create and title == null) title = inv.arg(0) orelse if (ctx.interactive()) try ctx.prompt("Project title") else return common.usage(ctx, "missing project title", .{});
    if (title) |s| {
        title = std.mem.trim(u8, s, " \t\r\n");
        if (title.?.len == 0) return common.usage(ctx, "empty project title", .{});
    }
    const desc = inv.get("description");
    const card = try common.choice(ctx, inv, "card-type", &.{ "text_only", "images_and_text" });
    const template = if (create) try common.choice(ctx, inv, if (inv.native == null) "template" else "board-template", &.{ "none", "basic_kanban", "bug_triage" }) else "";
    if (!create and title == null and desc == null and !inv.given("card-type")) return common.usage(ctx, "specify a field to edit", .{});
    var b = try Boards.open(ctx, inv);
    const all = try b.all();
    var old: ?Value = if (create) null else try find(ctx, inv, all, inv.arg(0).?);
    if (title) |name| if (meta.namesake(all, "title", name, old) != null) {
        if (!create or !inv.on("force")) return ctx.fail("project {s} already exists", .{name});
        old = try meta.find(ctx, all, "project", "title", name, true);
        title = null;
    };
    if (old) |item| {
        if (desc != null and desc.?.len == 0 and shape.text(item, "description").len != 0) return ctx.fail("Forgejo cannot clear a project description", .{});
        if (create and inv.given(if (inv.native == null) "template" else "board-template")) return common.usage(ctx, "cannot change an existing board's template", .{});
        if (title == null and desc == null and !inv.given("card-type")) return p.one(item, fields);
        return p.one(try b.patch(item, .{ .title = title, .description = desc, .card_type = inv.get("card-type") }), fields);
    }
    var item = try b.client.sendValue(.POST, b.path, .{ .title = title, .description = desc, .card_type = card, .template_type = template });
    if (ctx.dry_run != null) return 0;
    try b.decorate(&item, null);
    return p.one(item, fields);
}

fn batch(ctx: *Ctx, inv: *const Invocation) !u8 {
    var results = try common.Batch.init(ctx, inv, inv.positionals.len);
    var b = try Boards.open(ctx, inv);
    const all = try b.all();
    const items = try ctx.alloc.alloc(Value, inv.positionals.len);
    for (inv.positionals, 0..) |raw, i| {
        items[i] = try find(ctx, inv, all, raw);
        for (items[0..i]) |earlier| if (shape.int(earlier, "id") == shape.int(items[i], "id")) return common.usage(ctx, "same project selected twice", .{});
    }
    const deleting = eql(u8, inv.path(), "project delete");
    if (deleting) try common.confirm(ctx, inv, "Delete {d} project(s) from {s}?", .{ items.len, b.page });
    for (items) |item| try results.add(shape.text(item, "title"), update(&b, item, deleting, eql(u8, inv.path(), "project close")));
    return results.finish(fields);
}

fn update(b: *Boards, item: Value, deleting: bool, closing: bool) !Value {
    if (deleting) {
        _ = try b.client.call(.DELETE, try b.url(item), .{});
        return item;
    }
    const state: []const u8 = if (closing) "closed" else "open";
    if (eql(u8, shape.text(item, "status"), state)) return item;
    return b.patch(item, .{ .status = state });
}
