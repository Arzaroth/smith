//! gt's Actions runners. Forgejo's have no groups and cannot be disabled.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const scopes = @import("gt_scope.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const scope_flags = common.repo_flags ++ [_][]const u8{ "host", "user", "org", "account", "global" };

pub const answers = [_]Tool.Answer{
    .{ .path = "runner list", .takes = &(output.flags ++ scope_flags ++ [_][]const u8{ "limit", "page", "disabled", "enabled", "group" }), .run = list },
    .{ .path = "runner view", .takes = &(output.flags ++ scope_flags), .run = view },
    .{ .path = "runner delete", .takes = &(scope_flags ++ [_][]const u8{"yes"}), .run = delete },
    .{ .path = "runner token", .takes = &(output.flags ++ scope_flags), .run = token },
};

pub const refusals = [_]Tool.Refusal{};

const fields = shape.sorted(&.{
    .{ .name = "busy", .as = .{ .with = busy } },
    .{ .name = "disabled", .as = .boolean },
    .{ .name = "ephemeral", .as = .boolean },
    .{ .name = "id", .as = .int },
    .{ .name = "labels", .as = .{ .with = labels } },
    .{ .name = "name" },
    .{ .name = "runner_group_id", .as = .int },
    .{ .name = "status", .as = .{ .with = status } },
});

comptime {
    scopes.covers("runner list", fields);
    scopes.covers("runner view", fields);
}

fn busy(_: Allocator, v: json.Value) !json.Value {
    return .{ .bool = std.mem.eql(u8, shape.text(v, "status"), "active") };
}

fn labels(alloc: Allocator, v: json.Value) !json.Value {
    const l = shape.at(v, "labels");
    return if (l == .array) l else .{ .array = .init(alloc) };
}

/// Forgejo tells an idle runner from one at work where Gitea says "online".
fn status(_: Allocator, v: json.Value) !json.Value {
    const s = shape.text(v, "status");
    return .{ .string = if (std.mem.eql(u8, s, "idle") or std.mem.eql(u8, s, "active")) "online" else s };
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("disabled") and inv.on("enabled")) return common.usage(ctx, "--disabled cannot be combined with --enabled", .{});
    try scopes.validate(ctx, inv);
    if (inv.get("group")) |group| {
        for ([_][]const u8{ "disabled", "enabled" }) |f| if (inv.on(f)) return common.usage(ctx, "--group cannot be combined with --{s}", .{f});
        if ((std.fmt.parseInt(i64, group, 10) catch -1) < 0) return common.usage(ctx, "--group requires a runner group ID", .{});
        if (!inv.given("org") and !inv.on("global")) return common.usage(ctx, "--group requires --org or --global", .{});
        return ctx.fail("Forgejo has no runner groups; leave out --group", .{});
    }
    var s = try scopes.resolve(ctx, inv);
    const items = if (inv.on("disabled")) &.{} else try p.fetch(&s.client, try s.path(ctx.alloc, "/actions/runners{s}", .{if (s.kind == .server) "?visible=true" else ""}), null);
    return p.list(items, fields, &.{ "id", "name", "status", "labels" });
}

fn read(ctx: *Ctx, s: *scopes.Scope, id: u63) !json.Value {
    return s.client.getValue(try s.path(ctx.alloc, "/actions/runners/{d}", .{id}));
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const id = try scopes.number(ctx, inv.arg(0).?);
    var s = try scopes.resolve(ctx, inv);
    return p.one(try read(ctx, &s, id), fields);
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try scopes.number(ctx, inv.arg(0).?);
    var s = try scopes.resolve(ctx, inv);
    const runner = try read(ctx, &s, id);
    const label = try std.fmt.allocPrint(ctx.alloc, "runner {d} ({s}) from {s}", .{ id, try @import("../term.zig").clean(ctx.alloc, shape.text(runner, "name"), false), s.label });
    try common.confirm(ctx, inv, "Delete {s}?", .{label});
    _ = try s.client.call(.DELETE, try s.path(ctx.alloc, "/actions/runners/{d}", .{id}), .{});
    try common.done(ctx, inv, "Deleted {s}", .{label});
    return 0;
}

fn token(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var s = try scopes.resolve(ctx, inv);
    const answer = try s.client.getValue(try s.path(ctx.alloc, "/actions/runners/registration-token", .{}));
    if (p.out != null) return p.one(answer, comptime shape.sorted(&.{.{ .name = "token" }}));
    try ctx.out.print("{s}\n", .{shape.text(answer, "token")});
    return 0;
}
