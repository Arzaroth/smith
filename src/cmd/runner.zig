//! `runner`: the Forgejo Actions runners of a repository, an organization,
//! the user or the server.
const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const owner = @import("owner.zig");
const term = @import("../term.zig");

pub const command: cli.Command = .{
    .name = "runner",
    .summary = "Manage Forgejo Actions runners.",
    .subs = &.{
        .{ .name = "list", .pages = true, .summary = "List runners.", .flags = &(owner.server_flags ++ [_]cli.Flag{ cli.limit_flag, cli.json_flag }), .run = list },
        .{ .name = "view", .summary = "Show a runner.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ [_]cli.Flag{cli.json_flag}), .run = view },
        .{ .name = "delete", .summary = "Remove a runner from the server.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ [_]cli.Flag{cli.yes_flag}), .run = delete },
        .{ .name = "token", .summary = "Print the token that registers new runners.", .flags = &owner.server_flags, .run = token },
    },
};

const Runner = struct {
    id: i64,
    name: []const u8 = "",
    status: []const u8 = "",
    version: []const u8 = "",
    labels: ?[]const []const u8 = null,
    description: []const u8 = "",
    ephemeral: bool = false,
};

fn statusColor(status: []const u8) term.Color {
    if (std.mem.eql(u8, status, "active")) return .yellow;
    return if (std.mem.eql(u8, status, "idle")) .green else .dim;
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const limit = try args.int("limit", 30);
    var s = try owner.resolve(ctx, args);
    const values = try s.client.listValues(try s.path(ctx.alloc, "/actions/runners{s}", .{if (s.kind == .server) "?visible=true" else ""}), limit, null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.print("No runners in {s}\n", .{s.label});
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Runner, ctx, values)) |r| try table.add(ctx.alloc, &.{
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}", .{r.id}), .color = .dim },
        .{ .text = r.name, .color = .bold },
        .{ .text = r.status, .color = statusColor(r.status) },
        .{ .text = try std.mem.join(ctx.alloc, ", ", r.labels orelse &.{}) },
    });
    try table.write(ctx);
    return 0;
}

fn path(ctx: *Ctx, s: owner.Scope, args: *const cli.Args) ![]const u8 {
    const id = std.fmt.parseInt(u63, args.arg(0).?, 10) catch return ctx.fail("expected a runner's id, got \"{s}\"; see `smith runner list`", .{args.arg(0).?});
    return s.path(ctx.alloc, "/actions/runners/{d}", .{id});
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    const value = try s.client.getValue(try path(ctx, s, args));
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const r = try api.decode(Runner, ctx, value);
    try term.paint(ctx, ctx.out, .bold, try term.clean(ctx.alloc, r.name, false));
    try ctx.out.print("\n{s} · runner {d}{s}\n", .{ r.status, r.id, if (r.ephemeral) " · ephemeral" else "" });
    if (r.description.len > 0) try ctx.out.print("{s}\n", .{try term.clean(ctx.alloc, r.description, false)});
    if (r.labels) |labels| if (labels.len > 0) try ctx.out.print("Labels: {s}\n", .{try term.clean(ctx.alloc, try std.mem.join(ctx.alloc, ", ", labels), false)});
    if (r.version.len > 0) try ctx.out.print("Version: {s}\n", .{try term.clean(ctx.alloc, r.version, false)});
    return 0;
}

fn delete(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    const at = try path(ctx, s, args);
    const r = try api.decode(Runner, ctx, try s.client.getValue(at));
    const name = try term.clean(ctx.alloc, r.name, false);
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete runner {d} ({s}) from {s}?", .{ r.id, name, s.label }), args.has("yes"))) return 1;
    _ = try s.client.call(.DELETE, at, .{});
    try ctx.err.print("✓ Deleted runner {d} ({s}) from {s}\n", .{ r.id, name, s.label });
    return 0;
}

fn token(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    const Token = struct { token: []const u8 };
    const t = try api.decode(Token, ctx, try s.client.getValue(try s.path(ctx.alloc, "/actions/runners/registration-token", .{})));
    try ctx.out.print("{s}\n", .{t.token});
    return 0;
}
