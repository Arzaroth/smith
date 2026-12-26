//! gt's commands about one's own account: activity here, keys, notifications
//! and searches in files of their own.
const std = @import("std");
const Ctx = @import("../Ctx.zig");
const accounts = @import("gt_accounts.zig");
const common = @import("gt_common.zig");
const api = @import("../api.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const term = @import("../term.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "activity", .takes = &(common.page_flags ++ [_][]const u8{ "date", "only-performed-by" }), .run = activity },
} ++ @import("gt_keys.zig").answers ++ @import("gt_notification.zig").answers;

pub const refusals = [_]Tool.Refusal{};

pub const activity_fields = shape.sorted(&.{
    .{ .name = "actor", .from = "act_user", .as = .login },
    .{ .name = "comment_id", .as = .int },
    .{ .name = "content" },
    .{ .name = "created_at", .from = "created", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "private", .from = "is_private", .as = .boolean },
    .{ .name = "ref", .from = "ref_name" },
    .{ .name = "repository", .from = "repo.full_name" },
    .{ .name = "type", .from = "op_type" },
});

fn activity(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"owner"});
    const date = accounts.filled(inv, "date");
    if (date) |d| if (d.len != 10 or term.parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{d})) == null) return common.usage(ctx, "--date takes a day as YYYY-MM-DD, not \"{s}\"", .{d});
    var client = try target.server(ctx, inv);
    const owner = inv.arg(0) orelse try target.me(ctx, &client);
    const name = try api.escape(ctx.alloc, owner);
    const org = inv.arg(0) != null and try accounts.exists(&client, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}", .{name}));
    if (org and inv.on("only-performed-by")) return common.usage(ctx, "--only-performed-by takes a user, and {s} is an organization", .{owner});
    var q = try common.Query.init(ctx, "/{s}/{s}/activities/feeds", .{ if (org) "orgs" else "users", name });
    if (inv.on("only-performed-by")) try q.add("only-performed-by", "true");
    try q.add("date", date);
    return p.list(try p.fetch(&client, q.path.items, null), activity_fields, &.{ "created_at", "actor", "type", "repository", "content" });
}
