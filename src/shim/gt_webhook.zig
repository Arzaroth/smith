//! gt's webhooks. Forgejo's have no names; its edits keep the authorization
//! header and cannot take it away.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const webhook = @import("../webhook.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const scopes = @import("gt_scope.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const scope_flags = common.repo_flags ++ [_][]const u8{ "host", "user", "org", "account", "global" };
const change_flags = output.flags ++ scope_flags ++ [_][]const u8{ "active", "authorization-header", "authorization-header-file", "branch-filter", "clear-authorization", "config", "events", "name", "url" };

pub const answers = [_]Tool.Answer{
    .{ .path = "webhook list", .takes = &(output.flags ++ scope_flags ++ [_][]const u8{ "limit", "page" }), .run = list },
    .{ .path = "webhook view", .takes = &(output.flags ++ scope_flags ++ [_][]const u8{"reveal-url"}), .run = view },
    .{ .path = "webhook create", .takes = &(change_flags ++ [_][]const u8{ "secret", "secret-file", "type" }), .run = create },
    .{ .path = "webhook edit", .takes = &change_flags, .run = edit },
    .{ .path = "webhook delete", .takes = &(scope_flags ++ [_][]const u8{"yes"}), .run = delete },
    .{ .path = "webhook test", .takes = &scope_flags, .run = trial },
};

pub const refusals = [_]Tool.Refusal{};

/// `gt_url` is put on the API's object by `shown`.
const fields = shape.sorted(&.{
    .{ .name = "active", .as = .boolean },
    .{ .name = "branch_filter" },
    .{ .name = "content_type", .from = "config.content_type" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "events", .as = .{ .with = sortedEvents } },
    .{ .name = "id", .as = .int },
    .{ .name = "name", .as = .text_or_null },
    .{ .name = "type" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "gt_url" },
});

comptime {
    for ([_][]const u8{ "list", "view", "create", "edit" }) |c| scopes.covers("webhook " ++ c, fields);
}

fn sortedEvents(alloc: Allocator, v: json.Value) !json.Value {
    const all = try alloc.dupe(json.Value, shape.elements(v, "events"));
    std.mem.sort(json.Value, all, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return a == .string and b == .string and std.mem.lessThan(u8, a.string, b.string);
        }
    }.before);
    return .{ .array = .fromOwnedSlice(alloc, all) };
}

fn shown(ctx: *Ctx, hook: json.Value, reveal: bool) !json.Value {
    if (hook != .object) return hook;
    var o = try hook.object.clone(ctx.alloc);
    const url = shape.text(hook, "config.url");
    try o.put(ctx.alloc, "gt_url", .{ .string = if (reveal) url else try webhook.redacted(ctx.alloc, url, shape.text(hook, "type")) });
    return .{ .object = o };
}

fn label(ctx: *Ctx, hook: json.Value, s: scopes.Scope, comptime join: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "webhook {d} ({s}) " ++ join ++ " {s}", .{ shape.int(hook, "id"), shape.text(try shown(ctx, hook, false), "gt_url"), s.label });
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try scopes.resolve(ctx, inv);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&s.client, try s.path(ctx.alloc, "/hooks", .{}), null));
    for (items) |*hook| hook.* = try shown(ctx, hook.*, false);
    return p.list(items, fields, &.{ "id", "type", "active", "url", "events" });
}

fn read(ctx: *Ctx, s: *scopes.Scope, id: u63) !json.Value {
    return s.client.getValue(try s.path(ctx.alloc, "/hooks/{d}", .{id}));
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try scopes.number(ctx, inv.arg(0).?);
    var s = try scopes.resolve(ctx, inv);
    return p.one(try shown(ctx, try read(ctx, &s, id), inv.on("reveal-url")), fields);
}

const Change = struct {
    type: ?[]const u8 = null,
    config: ?json.Value = null,
    events: ?[]const []const u8 = null,
    branch_filter: ?[]const u8 = null,
    active: ?bool = null,
    authorization_header: ?[]const u8 = null,
};

/// The settings the flags give, checked before any request.
fn change(ctx: *Ctx, inv: *const Invocation, creates: bool) !Change {
    if (std.mem.eql(u8, inv.get("secret-file") orelse "", "-") and std.mem.eql(u8, inv.get("authorization-header-file") orelse "", "-")) return common.usage(ctx, "standard input can supply only one credential", .{});
    var c: Change = .{};
    if (inv.given("events")) c.events = try events(ctx, inv);
    if (inv.given("active")) c.active = inv.on("active");
    if (inv.given("branch-filter")) c.branch_filter = inv.get("branch-filter");

    var config: json.ObjectMap = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, "config")) try settings(ctx, &config, v);
    if (creates and std.mem.eql(u8, inv.get("type") orelse "", "slack") and shape.text(.{ .object = config }, "channel").len == 0) return common.usage(ctx, "--type slack requires --config channel=#name", .{});
    if (inv.get("url") orelse if (creates) inv.arg(0) else null) |url| {
        if (!webhook.deliverable(url)) return common.usage(ctx, "invalid webhook URL: use an absolute http(s) URL without credentials or a fragment", .{});
        try config.put(ctx.alloc, "url", .{ .string = url });
    }
    if (try common.secret(ctx, inv, "secret", "secret-file")) |v| try config.put(ctx.alloc, "secret", .{ .string = v });
    c.authorization_header = try common.secret(ctx, inv, "authorization-header", "authorization-header-file");
    if (inv.on("clear-authorization")) {
        if (c.authorization_header != null) return common.usage(ctx, "--clear-authorization cannot be combined with --authorization-header or --authorization-header-file", .{});
        c.authorization_header = "";
    }
    if (std.mem.indexOfAny(u8, c.authorization_header orelse "", "\r\n") != null) return common.usage(ctx, "the authorization header must be a single line", .{});
    if (config.count() > 0) c.config = .{ .object = config };
    return c;
}

const missing_events = [_][]const u8{ "status", "workflow_run", "workflow_job" };

fn events(ctx: *Ctx, inv: *const Invocation) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, "events") or v.len == 0) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const name = std.mem.trim(u8, part, " ");
            if (!webhook.has(&webhook.events, name) and !webhook.has(&missing_events, name)) return common.usage(ctx, "unknown event \"{s}\"; the events are {s}", .{ name, try std.mem.join(ctx.alloc, ", ", &webhook.events) });
            try all.append(ctx.alloc, name);
        }
    }
    return if (all.items.len > 0) all.items else common.usage(ctx, "--events requires at least one event", .{});
}

/// `key=value`, or several separated by commas.
fn settings(ctx: *Ctx, config: *json.ObjectMap, value: []const u8) !void {
    const several = std.mem.count(u8, value, "=") > 1;
    var it = std.mem.splitScalar(u8, value, if (several) ',' else 0);
    while (it.next()) |pair| {
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return common.usage(ctx, "invalid --config \"{s}\": use key=value", .{pair});
        const key = pair[0..eq];
        if (key.len == 0) return common.usage(ctx, "--config keys cannot be empty", .{});
        if (webhook.has(&.{ "url", "secret", "is_system_webhook" }, key)) return common.usage(ctx, "--config cannot set {s}", .{key});
        try config.put(ctx.alloc, key, .{ .string = pair[eq + 1 ..] });
    }
}

/// What Forgejo would take and drop without a word.
fn refuseUnsupported(ctx: *Ctx, inv: *const Invocation, c: Change) !void {
    const name = std.mem.trim(u8, inv.get("name") orelse "", " \t\r\n");
    if ((std.unicode.utf8CountCodepoints(name) catch name.len) > 255) return common.usage(ctx, "--name cannot exceed 255 characters", .{});
    if (name.len > 0) return ctx.fail("Forgejo's webhooks have no names; leave out --name", .{});
    for (c.events orelse &.{}) |e| if (webhook.has(&missing_events, e)) return ctx.fail("Forgejo's webhooks have no {s} event", .{e});
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.arg(0)) |url| {
        if (std.mem.trim(u8, url, " \t\r\n").len == 0) return common.usage(ctx, "URL cannot be empty", .{});
        if (inv.given("url")) return common.usage(ctx, "a URL argument cannot be combined with --url", .{});
    }
    var c = try change(ctx, inv, true);
    c.type = try common.choice(ctx, inv, "type", &.{ "gitea", "gogs", "slack", "discord", "dingtalk", "telegram", "msteams", "feishu", "matrix", "wechatwork", "packagist" });
    var config: json.ObjectMap = if (c.config) |v| v.object else .empty;
    if (config.get("url") == null) {
        if (!ctx.interactive()) return common.usage(ctx, "gt webhook create requires a URL argument or --url", .{});
        const url = try ctx.prompt("Payload URL:");
        if (!webhook.deliverable(url)) return common.usage(ctx, "invalid webhook URL: use an absolute http(s) URL without credentials or a fragment", .{});
        try config.put(ctx.alloc, "url", .{ .string = url });
    }
    if (config.get("content_type") == null) try config.put(ctx.alloc, "content_type", .{ .string = "json" });
    c.events = c.events orelse &.{"push"};
    c.active = c.active orelse true;
    try scopes.validate(ctx, inv);
    try refuseUnsupported(ctx, inv, c);
    var s = try scopes.resolve(ctx, inv);
    if (s.kind == .server) try config.put(ctx.alloc, "is_system_webhook", .{ .string = "true" });
    c.config = .{ .object = config };
    const hook = try s.client.sendValue(.POST, try s.path(ctx.alloc, "/hooks", .{}), c);
    try common.done(ctx, inv, "Created {s}", .{try label(ctx, hook, s, "in")});
    if (p.out != null) return p.one(try shown(ctx, hook, false), fields);
    try ctx.out.print("{s}\n", .{try s.page(ctx.alloc, "/hooks/{d}", .{shape.int(hook, "id")})});
    return 0;
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try scopes.number(ctx, inv.arg(0).?);
    for ([_][]const u8{ "name", "events", "active", "url", "branch-filter", "config", "authorization-header", "authorization-header-file", "clear-authorization" }) |f| {
        if (inv.given(f)) break;
    } else return common.usage(ctx, "nothing to edit; pass a flag such as --events or --active", .{});
    if (inv.given("url") and inv.get("url").?.len == 0) return common.usage(ctx, "--url cannot be empty", .{});
    var c = try change(ctx, inv, false);
    if (c.authorization_header == null and !ctx.interactive()) return common.usage(ctx, "gt edits a webhook only when told about its authorization header: pass --authorization-header-file, --authorization-header, or --clear-authorization for a webhook without one", .{});
    try scopes.validate(ctx, inv);
    try refuseUnsupported(ctx, inv, c);
    var s = try scopes.resolve(ctx, inv);
    const now = try read(ctx, &s, id);
    if (c.authorization_header) |a| if (a.len == 0 and shape.text(now, "authorization_header").len > 0) return ctx.fail("Forgejo's API cannot take the authorization header of webhook {d} away; create the webhook again without one", .{id});
    if (c.config) |given| {
        const stored = shape.at(now, "config");
        var merged: json.ObjectMap = if (stored == .object) stored.object else .empty;
        for (given.object.keys(), given.object.values()) |k, v| try merged.put(ctx.alloc, k, v);
        c.config = .{ .object = merged };
    }
    c.events = c.events orelse try webhook.sendable(ctx.alloc, shape.elements(now, "events"));
    c.branch_filter = c.branch_filter orelse shape.text(now, "branch_filter");
    const hook = try s.client.sendValue(.PATCH, try s.path(ctx.alloc, "/hooks/{d}", .{id}), c);
    try common.done(ctx, inv, "Edited {s}", .{try label(ctx, hook, s, "in")});
    return if (p.out != null) p.one(try shown(ctx, hook, false), fields) else 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try scopes.number(ctx, inv.arg(0).?);
    var s = try scopes.resolve(ctx, inv);
    const named = try label(ctx, try read(ctx, &s, id), s, "from");
    try common.confirm(ctx, inv, "Delete {s}?", .{named});
    _ = try s.client.call(.DELETE, try s.path(ctx.alloc, "/hooks/{d}", .{id}), .{});
    try common.done(ctx, inv, "Deleted {s}", .{named});
    return 0;
}

fn trial(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try scopes.number(ctx, inv.arg(0).?);
    for ([_][]const u8{ "org", "account", "global" }) |f| if (inv.given(f)) return common.usage(ctx, "webhook test cannot be combined with --{s}; only a repository's webhooks can be tested", .{f});
    var s = try scopes.resolve(ctx, inv);
    const hook = try read(ctx, &s, id);
    _ = try s.client.call(.POST, try s.path(ctx.alloc, "/hooks/{d}/tests", .{id}), .{});
    try common.done(ctx, inv, "Sent a test delivery to {s}", .{try label(ctx, hook, s, "in")});
    return 0;
}
