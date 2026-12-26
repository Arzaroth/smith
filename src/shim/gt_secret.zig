//! gt's Actions secrets and variables, other than reading them in lists.
//! Forgejo keeps no description of either, and has no server-wide variables.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const dotenv = @import("../dotenv.zig");
const output = @import("output.zig");
const common = @import("gt_common.zig");
const scopes = @import("gt_scope.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const scope_flags = common.repo_flags ++ [_][]const u8{ "host", "user", "org", "account" };
const set_flags = output.flags ++ scope_flags ++ [_][]const u8{ "body", "body-file", "env-file", "description" };

pub const answers = [_]Tool.Answer{
    .{ .path = "secret set", .takes = &set_flags, .run = secretSet },
    .{ .path = "secret delete", .takes = &(scope_flags ++ [_][]const u8{"yes"}), .run = secretDelete },
    .{ .path = "variable set", .takes = &(set_flags ++ [_][]const u8{"global"}), .run = variableSet },
    .{ .path = "variable view", .takes = &(output.flags ++ scope_flags ++ [_][]const u8{"global"}), .run = variableView },
    .{ .path = "variable delete", .takes = &(scope_flags ++ [_][]const u8{ "yes", "global" }), .run = variableDelete },
};

pub const refusals = [_]Tool.Refusal{};

comptime {
    scopes.covers("secret set", shapes.secret_fields);
    scopes.covers("variable set", shapes.variable_fields);
    scopes.covers("variable view", shapes.variable_fields);
}

const Kind = enum {
    secret,
    variable,

    fn path(kind: Kind, ctx: *Ctx, s: scopes.Scope, name: []const u8) ![]const u8 {
        return s.path(ctx.alloc, "/actions/{t}s/{s}", .{ kind, try api.escape(ctx.alloc, name) });
    }
};

fn resolve(ctx: *Ctx, inv: *const Invocation) !scopes.Scope {
    try scopes.validate(ctx, inv);
    if (inv.on("global")) return ctx.fail("Forgejo has no variables of the whole instance; leave out --global", .{});
    return scopes.resolve(ctx, inv);
}

/// Forgejo's names: letters, digits and underscores, stored upper-cased.
fn checkName(ctx: *Ctx, name: []const u8) !void {
    const valid = name.len > 0 and !std.ascii.isDigit(name[0]) and for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') break false;
    } else true;
    if (!valid) return common.usage(ctx, "invalid name \"{s}\": use letters, digits and underscores, starting with no digit", .{name});
}

fn checkNewName(ctx: *Ctx, name: []const u8) !void {
    try checkName(ctx, name);
    if (std.ascii.eqlIgnoreCase(name, "CI") or std.ascii.startsWithIgnoreCase(name, "GITEA_") or std.ascii.startsWithIgnoreCase(name, "GITHUB_"))
        return common.usage(ctx, "\"{s}\" is reserved: CI and names starting with GITEA_ or GITHUB_ belong to the server", .{name});
}

fn checkValue(ctx: *Ctx, kind: Kind, e: dotenv.Entry) !void {
    if (e.value.len == 0) return common.usage(ctx, "the value of {s} is empty", .{e.name});
    const characters = std.unicode.utf8CountCodepoints(e.value) catch return common.usage(ctx, "the value of {s} is not valid UTF-8; encode it, with base64 for example", .{e.name});
    if (kind == .secret and std.mem.trim(u8, e.value, " \t\r\n").len == 0) return common.usage(ctx, "the value of {s} contains only whitespace", .{e.name});
    if ((if (kind == .secret) e.value.len else characters) > 65536) return common.usage(ctx, "the value of {s} exceeds 65536 {s}", .{ e.name, if (kind == .secret) "bytes" else "characters" });
}

fn typed(ctx: *Ctx, inv: *const Invocation, kind: Kind, name: []const u8) ![]const u8 {
    if (try common.secret(ctx, inv, "body", "body-file")) |v| return v;
    if (!ctx.stdin_tty) {
        const all = try ctx.readStdin();
        if (all.len > 0) {
            const line = if (std.mem.endsWith(u8, all, "\n")) all[0 .. all.len - 1] else all;
            return if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
        }
    } else if (ctx.interactive()) {
        const label = try std.fmt.allocPrint(ctx.alloc, "Value of {s}:", .{try std.ascii.allocUpperString(ctx.alloc, name)});
        return if (kind == .secret) ctx.promptSecret(label) else ctx.prompt(label);
    }
    return common.usage(ctx, "gt {t} set requires --body, --body-file or standard input", .{kind});
}

/// What to set, checked whole before any request.
fn entries(ctx: *Ctx, inv: *const Invocation, kind: Kind) ![]const dotenv.Entry {
    const file = if (inv.get("env-file")) |f| (if (f.len > 0) f else null) else null;
    var all: []const dotenv.Entry = undefined;
    if (inv.arg(0)) |name| {
        if (file != null) return common.usage(ctx, "--env-file cannot be combined with a {t} name", .{kind});
        try checkNewName(ctx, name);
        all = try ctx.alloc.dupe(dotenv.Entry, &.{.{ .name = name, .value = try typed(ctx, inv, kind, name) }});
    } else {
        const path = file orelse return common.usage(ctx, "gt {t} set requires a name argument or --env-file", .{kind});
        if (inv.given("body") or inv.given("body-file")) return common.usage(ctx, "--env-file cannot be combined with --body or --body-file", .{});
        var problem: []const u8 = "";
        all = dotenv.parse(ctx.alloc, try common.readInput(ctx, path), &problem) catch |e| switch (e) {
            error.InvalidDotenv => return common.usage(ctx, "{s}: {s}", .{ path, problem }),
            error.OutOfMemory => return e,
        };
    }
    for (all, 0..) |e, i| {
        try checkNewName(ctx, e.name);
        for (all[0..i]) |before| if (std.ascii.eqlIgnoreCase(before.name, e.name)) return common.usage(ctx, "{s} is given more than once", .{e.name});
        try checkValue(ctx, kind, e);
    }
    return all;
}

fn set(ctx: *Ctx, inv: *const Invocation, kind: Kind) !u8 {
    // An --env-file prints an array however many lines it has.
    const all = try entries(ctx, inv, kind);
    var batch = try common.Batch.init(ctx, inv, if (inv.arg(0) != null) 1 else @max(2, all.len));
    var s = try resolve(ctx, inv);
    if (inv.get("description")) |d| if (d.len > 0) return ctx.fail("Forgejo keeps no description of a {t}; leave out --description", .{kind});
    for (all) |e| try batch.add(e.name, setOne(ctx, inv, &s, kind, e));
    return batch.finish(if (kind == .secret) shapes.secret_fields else shapes.variable_fields);
}

fn setOne(ctx: *Ctx, inv: *const Invocation, s: *scopes.Scope, kind: Kind, e: dotenv.Entry) !json.Value {
    const path = try kind.path(ctx, s.*, e.name);
    if (kind == .secret) {
        try s.client.sendNoContent(.PUT, path, .{ .data = e.value });
    } else {
        const current = try s.client.raw(.GET, path, .{});
        if (current.ok()) {
            try s.client.sendNoContent(.PUT, path, .{ .name = e.name, .value = e.value });
        } else if (current.status == 404 and std.mem.indexOf(u8, api.errorMessage(ctx.alloc, current.body) orelse "", "variable") != null) {
            try s.client.sendNoContent(.POST, path, .{ .value = e.value });
        } else return s.client.failStatus(.GET, path, current);
    }
    const name = try std.ascii.allocUpperString(ctx.alloc, e.name);
    try common.done(ctx, inv, "Set Actions {t} {s} for {s}{s}", .{ kind, name, s.label, if (std.mem.eql(u8, name, e.name)) "" else " (names are upper-cased)" });
    var item: json.ObjectMap = .empty;
    try item.put(ctx.alloc, "name", .{ .string = name });
    try item.put(ctx.alloc, "data", .{ .string = e.value });
    return .{ .object = item };
}

fn delete(ctx: *Ctx, inv: *const Invocation, kind: Kind) !u8 {
    const given = inv.arg(0).?;
    try checkName(ctx, given);
    const name = try std.ascii.allocUpperString(ctx.alloc, given);
    var s = try resolve(ctx, inv);
    try common.confirm(ctx, inv, "Delete {t} {s} from {s}?", .{ kind, name, s.label });
    _ = try s.client.call(.DELETE, try kind.path(ctx, s, given), .{});
    try common.done(ctx, inv, "Deleted Actions {t} {s} from {s}", .{ kind, name, s.label });
    return 0;
}

fn secretSet(ctx: *Ctx, inv: *const Invocation) !u8 {
    return set(ctx, inv, .secret);
}

fn secretDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    return delete(ctx, inv, .secret);
}

fn variableSet(ctx: *Ctx, inv: *const Invocation) !u8 {
    return set(ctx, inv, .variable);
}

fn variableDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    return delete(ctx, inv, .variable);
}

fn variableView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try checkName(ctx, inv.arg(0).?);
    var s = try resolve(ctx, inv);
    return p.one(try s.client.getValue(try Kind.path(.variable, ctx, s, inv.arg(0).?)), shapes.variable_fields);
}
