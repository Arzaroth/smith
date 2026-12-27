const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;
const eql = common.eql;

const fmt = std.fmt.allocPrint;
const scope_flags = [_][]const u8{ "repo", "group", "scope" };
const write_flags = scope_flags ++ [_][]const u8{ "value", "type", "raw" };

pub const answers = [_]Tool.Answer{
    .{ .path = "variable list", .takes = &(common.list_flags ++ [_][]const u8{"group"}), .run = list },
    .{ .path = "variable export", .takes = &(scope_flags ++ common.page_flags ++ common.out_flags), .run = list },
    .{ .path = "variable get", .takes = &(scope_flags ++ common.out_flags), .run = single },
    .{ .path = "variable delete", .takes = &scope_flags, .run = single },
    .{ .path = "variable set", .takes = &write_flags, .run = single },
    .{ .path = "variable update", .takes = &write_flags, .run = single },
    .{ .path = "variable import", .takes = &.{ "repo", "group", "input-file", "skip-existing" }, .run = load },
};
pub const refusals = [_]Tool.Refusal{};

const Scope = struct {
    client: api.Client,
    path: []const u8,

    fn init(ctx: *Ctx, inv: *const Invocation) !Scope {
        try common.exclusive(ctx, inv, &.{ "group", "repo" });
        _ = try common.choice(ctx, inv, "scope", &.{"*"});
        if (inv.get("group")) |g| return .{ .client = try common.hostClient(ctx, null), .path = try fmt(ctx.alloc, "/orgs/{s}/actions/variables", .{try api.escape(ctx.alloc, g)}) };
        const at = try common.place(ctx, inv, null);
        return .{ .client = at.client, .path = try at.path("/actions/variables", .{}) };
    }

    fn key(s: *Scope, name: []const u8) ![]const u8 {
        try valid(s.client.ctx, name);
        return fmt(s.client.ctx.alloc, "{s}/{s}", .{ s.path, name });
    }
};

fn valid(ctx: *Ctx, key: []const u8) !void {
    if (key.len == 0 or std.ascii.isDigit(key[0])) return common.usage(ctx, "expected a variable name", .{});
    for (key) |c| if (c != '_' and !std.ascii.isAlphanumeric(c)) return common.usage(ctx, "invalid variable name", .{});
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const exporting = eql(inv.path(), "variable export");
    const format = if (exporting) try common.choice(ctx, inv, "output", &.{ "json", "env", "export" }) else try common.choice(ctx, inv, "output", &.{ "text", "json" });
    ctx.jq = inv.get("jq");
    if (ctx.jq != null and !eql(format, "json")) return common.usage(ctx, "--jq needs JSON output", .{});
    const page = try common.Page.init(ctx, inv);
    var scope = try Scope.init(ctx, inv);
    const values = if (exporting and !inv.given("page") and !inv.given("per-page")) try scope.client.listValues(scope.path, 10000, null) else try page.all(&scope.client, scope.path, null);
    var out: json.Array = .init(ctx.alloc);
    for (values) |v| {
        if (eql(format, "json")) {
            try out.append(try shapes.variable(ctx, v));
        } else if (exporting) {
            const key = shape.text(v, "name");
            try valid(ctx, key);
            const value = try std.mem.replaceOwned(u8, ctx.alloc, shape.text(v, "data"), "'", "'\\''");
            try ctx.out.print("{s}{s}='{s}'\n", .{ if (eql(format, "export")) "export " else "", key, value });
        } else try ctx.out.print("{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, "name")), try common.clean(ctx, shape.text(v, "data")) });
    }
    if (eql(format, "json")) return common.printJson(ctx, .{ .array = out });
    return 0;
}

fn single(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    _ = try common.choice(ctx, inv, "type", &.{"env_var"});
    if (inv.given("raw") and !inv.on("raw")) return common.usage(ctx, "Forgejo stores raw values only", .{});
    if (inv.arg(1) != null and inv.given("value")) return common.usage(ctx, "supply the value once", .{});
    const name = inv.arg(0).?;
    var scope = try Scope.init(ctx, inv);
    const path = try scope.key(name);
    if (eql(inv.path(), "variable get")) {
        const v = try scope.client.getValue(path);
        if (as_json) return common.printJson(ctx, try shapes.variable(ctx, v));
        const value = shape.text(v, "data");
        try ctx.out.print("{s}\n", .{if (ctx.stdout_tty) try common.clean(ctx, value) else value});
    } else if (eql(inv.path(), "variable delete")) {
        _ = try scope.client.call(.DELETE, path, .{});
    } else {
        const value = inv.arg(1) orelse inv.get("value") orelse std.mem.trimEnd(u8, try ctx.readStdin(), "\r\n");
        if (eql(inv.path(), "variable set")) try scope.client.sendNoContent(.POST, path, .{ .value = value }) else try scope.client.sendNoContent(.PUT, path, .{ .name = name, .value = value });
    }
    return 0;
}

fn load(ctx: *Ctx, inv: *const Invocation) !u8 {
    const data = try common.readFile(ctx, inv.get("input-file") orelse "-");
    const Variable = struct {
        key: []const u8,
        value: []const u8,
        variable_type: []const u8 = "env_var",
        environment_scope: []const u8 = "*",
        protected: bool = false,
        masked: bool = false,
        hidden: bool = false,
        raw: bool = true,
        description: ?[]const u8 = null,
    };
    const vars = json.parseFromSliceLeaky([]const Variable, ctx.alloc, data, .{}) catch return common.usage(ctx, "expected an array of glab variables", .{});
    for (vars) |v| {
        try valid(ctx, v.key);
        if (v.protected or v.masked or v.hidden or !v.raw or !eql(v.environment_scope, "*") or !eql(v.variable_type, "env_var") or !eql(v.description orelse "", "")) return common.usage(ctx, "cannot preserve the settings of {s} on Forgejo", .{v.key});
    }
    var scope = try Scope.init(ctx, inv);
    for (vars) |v| {
        const path = try scope.key(v.key);
        if (inv.on("skip-existing")) {
            const probe = try scope.client.raw(.GET, path, .{});
            if (probe.ok()) continue;
            if (probe.status != 404) return scope.client.failStatus(.GET, path, probe);
        }
        try scope.client.sendNoContent(.POST, path, .{ .value = v.value });
    }
    return 0;
}
