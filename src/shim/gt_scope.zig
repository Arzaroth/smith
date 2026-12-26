//! Whose runners, webhooks, secrets and variables a gt command manages:
//! a repository's, or what --org, --account or --global select.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const owner = @import("../cmd/owner.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;

pub const Scope = owner.Scope;

/// Checks the flags before any request, so call it ahead of `resolve` when
/// other checks follow.
pub fn validate(ctx: *Ctx, inv: *const Invocation) !void {
    for ([_][]const u8{ "org", "repo" }) |flag| if (inv.get(flag)) |v| if (std.mem.trim(u8, v, " \t\r\n").len == 0) return common.usage(ctx, "--{s} cannot be empty", .{flag});
    if (inv.given("remote") and (inv.given("org") or inv.on("account") or inv.on("global"))) return common.usage(ctx, "--remote requires repository scope", .{});
    var first: ?[]const u8 = null;
    for ([_][]const u8{ "org", "account", "global", "repo" }) |flag| {
        const names_value = std.mem.eql(u8, flag, "org") or std.mem.eql(u8, flag, "repo");
        if (!(if (names_value) inv.given(flag) else inv.on(flag))) continue;
        if (first) |f| return common.usage(ctx, "--{s} cannot be combined with --{s}", .{ f, flag });
        first = flag;
    }
}

pub fn resolve(ctx: *Ctx, inv: *const Invocation) !Scope {
    try validate(ctx, inv);
    const kind: Scope.Kind = if (inv.given("org")) .organization else if (inv.on("account")) .account else if (inv.on("global")) .server else {
        const t = try target.repository(ctx, inv, null);
        return .ofRepository(ctx, t.client, t.repo);
    };
    return .of(ctx, try target.server(ctx, inv), kind, inv.get("org") orelse "");
}

/// The number of a runner or webhook, `#` allowed.
pub fn number(ctx: *Ctx, raw: []const u8) !u63 {
    const digits = if (std.mem.startsWith(u8, raw, "#")) raw[1..] else raw;
    const n = std.fmt.parseInt(u63, digits, 10) catch 0;
    return if (n > 0) n else common.usage(ctx, "invalid resource number \"{s}\"", .{raw});
}

/// Compile-time check that every field gt prints for a command has a source.
pub fn covers(comptime path: []const u8, comptime fields: []const shape.Field) void {
    @setEvalBranchQuota(200_000);
    const recorded: surface.Surface = @import("gt.zon");
    for (recorded.find(path).?.json) |name| if (!shape.has(fields, name)) @compileError(path ++ " lacks " ++ name);
}
