//! fj's actions.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("fj_common.zig");
const input = @import("fj_input.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const term = @import("../term.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;

const in_repo = [_][]const u8{ "host", "remote", "repo" };

pub const answers = [_]Tool.Answer{
    .{ .path = "actions dispatch", .takes = &(in_repo ++ [_][]const u8{"inputs"}), .run = dispatch },
    .{ .path = "actions secrets create", .takes = &in_repo, .run = createSecret },
    .{ .path = "actions secrets delete", .takes = &in_repo, .run = deleteSecret },
    .{ .path = "actions secrets list", .takes = &in_repo, .run = listSecrets },
    .{ .path = "actions tasks", .takes = &(in_repo ++ [_][]const u8{"page"}), .run = tasks },
    .{ .path = "actions variables create", .takes = &(in_repo ++ [_][]const u8{"force"}), .run = createVariable },
    .{ .path = "actions variables delete", .takes = &in_repo, .run = deleteVariable },
    .{ .path = "actions variables list", .takes = &(in_repo ++ [_][]const u8{"verbose"}), .run = listVariables },
};

pub const refusals = [_]Tool.Refusal{};

fn chosen(ctx: *Ctx, inv: *const Invocation) !common.Target {
    return common.repository(ctx, inv, inv.get("repo"));
}

/// `1d2h3m4s`, without the parts that are zero.
fn span(ctx: *Ctx, start: []const u8, end: []const u8) ![]const u8 {
    const seconds = (term.parseTime(end) orelse return "0s") - (term.parseTime(start) orelse return "0s");
    if (seconds == 0) return "0s";
    var out: std.ArrayList(u8) = .empty;
    if (seconds < 0) try out.append(ctx.alloc, '-');
    var left = @abs(seconds);
    for ([_]struct { u64, u8 }{ .{ 86400, 'd' }, .{ 3600, 'h' }, .{ 60, 'm' }, .{ 1, 's' } }) |u| {
        if (left / u[0] > 0) try out.print(ctx.alloc, "{d}{c}", .{ left / u[0], u[1] });
        left %= u[0];
    }
    return out.items;
}

fn tasks(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try input.number(ctx, inv, "page", 1);
    var t = try chosen(ctx, inv);
    const answer = try t.client.getValue(try t.repo.path(ctx.alloc, "/actions/tasks?page={d}&limit=20", .{page}));
    const total = shape.int(answer, "total_count");
    try ctx.out.print("{d} task{s}\n", .{ total, if (total == 1) "" else "s" });
    for (shape.elements(answer, "workflow_runs")) |task| {
        const sha = try render.line(ctx, task, "head_sha");
        const status = try render.line(ctx, task, "status");
        try ctx.out.print("#{d} ({s}) {s} {s} {s} ({s}): {s}\n", .{
            shape.int(task, "run_number"),
            sha[0..@min(10, sha.len)],
            if (status.len > 0) status else "?",
            try render.line(ctx, task, "name"),
            try span(ctx, shape.text(task, "run_started_at"), shape.text(task, "updated_at")),
            try render.line(ctx, task, "event"),
            try render.line(ctx, task, "display_title"),
        });
    }
    return 0;
}

fn variablePath(ctx: *Ctx, t: *common.Target, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/actions/variables/{s}", .{try api.escape(ctx.alloc, name)});
}

fn listVariables(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    for (try t.client.listValues(try t.repo.path(ctx.alloc, "/actions/variables", .{}), std.math.maxInt(u32), null)) |v| {
        if (inv.on("verbose")) try ctx.out.print("({d}, {d}) ", .{ shape.int(v, "owner_id"), shape.int(v, "repo_id") });
        try ctx.out.writeAll(try render.line(ctx, v, "name"));
        const data = try term.clean(ctx.alloc, shape.text(v, "data"), true);
        if (data.len > 0) try ctx.out.print(" = {s}", .{data});
        try ctx.out.writeByte('\n');
    }
    return 0;
}

fn createVariable(ctx: *Ctx, inv: *const Invocation) !u8 {
    const value = inv.arg(1) orelse try ctx.editText("variable_content.txt", "");
    var t = try chosen(ctx, inv);
    const path = try variablePath(ctx, &t, inv.arg(0).?);
    const r = try t.client.raw(.POST, path, .{ .body = try json.Stringify.valueAlloc(ctx.alloc, .{ .value = value }, .{}) });
    if (r.status != 409) return if (r.ok()) 0 else t.client.failStatus(.POST, path, r);
    if (!inv.on("force")) return ctx.fail("variable already exists, pass --force to replace it.", .{});
    try ctx.err.writeAll("variable already exists, updating.\n");
    try t.client.sendNoContent(.PUT, path, .{ .value = value });
    return 0;
}

fn deleteVariable(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    _ = try t.client.call(.DELETE, try variablePath(ctx, &t, inv.arg(0).?), .{});
    try ctx.out.print("Variable {s} deleted.\n", .{inv.arg(0).?});
    return 0;
}

fn secretPath(ctx: *Ctx, t: *common.Target, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/actions/secrets/{s}", .{try api.escape(ctx.alloc, name)});
}

/// `2026-12-06 9:05:03.0 +00:00:00`, as fj prints an API time.
fn moment(ctx: *Ctx, timestamp: []const u8) ![]const u8 {
    if (timestamp.len < 20 or term.parseTime(timestamp) == null) return "?";
    const hour = std.fmt.parseInt(u8, timestamp[11..13], 10) catch return "?";
    const zone = timestamp[timestamp.len - 6 ..];
    return std.fmt.allocPrint(ctx.alloc, "{s} {d}{s}.0 {s}:00", .{ timestamp[0..10], hour, timestamp[13..19], if (zone[0] == '+' or zone[0] == '-') zone else "+00:00" });
}

fn listSecrets(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    for (try t.client.listValues(try t.repo.path(ctx.alloc, "/actions/secrets", .{}), std.math.maxInt(u32), null)) |s|
        try ctx.out.print("({s}) {s}\n", .{ try moment(ctx, shape.text(s, "created_at")), try render.line(ctx, s, "name") });
    return 0;
}

fn createSecret(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    try t.client.sendNoContent(.PUT, try secretPath(ctx, &t, inv.arg(0).?), .{ .data = inv.arg(1).? });
    return 0;
}

fn deleteSecret(ctx: *Ctx, inv: *const Invocation) !u8 {
    var t = try chosen(ctx, inv);
    _ = try t.client.call(.DELETE, try secretPath(ctx, &t, inv.arg(0).?), .{});
    return 0;
}

fn dispatch(ctx: *Ctx, inv: *const Invocation) !u8 {
    var inputs: json.ObjectMap = .empty;
    for (try input.every(ctx, inv, "inputs")) |given| {
        const eq = std.mem.indexOfScalar(u8, given, '=') orelse return common.usage(ctx, "invalid value '{s}' for --inputs: use NAME=VALUE", .{given});
        try inputs.put(ctx.alloc, given[0..eq], .{ .string = given[eq + 1 ..] });
    }
    const name = inv.arg(0).?;
    const ref = inv.arg(1).?;
    var t = try chosen(ctx, inv);
    try t.client.sendNoContent(.POST, try t.repo.path(ctx.alloc, "/actions/workflows/{s}/dispatches", .{try api.escape(ctx.alloc, name)}), .{
        .inputs = json.Value{ .object = inputs },
        .ref = ref,
        .return_run_info = false,
    });
    const n = inputs.count();
    try ctx.out.print("Dispatched workflow {s} in {s} with {d} input{s}.\n", .{ name, ref, n, if (n == 1) "" else "s" });
    return 0;
}
