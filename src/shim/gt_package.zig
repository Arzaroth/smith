const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const Registry = @import("../packages.zig");
const accounts = @import("gt_accounts.zig");
const scope = accounts.login_flags ++ common.repo_flags ++ [_][]const u8{"owner"};
pub const answers = [_]Tool.Answer{
    .{ .path = "package list", .takes = &(common.in_repo ++ [_][]const u8{ "owner", "type", "search" }), .run = run },
    .{ .path = "package versions", .takes = &(common.in_repo ++ [_][]const u8{"owner"}), .run = run },
    .{ .path = "package view", .takes = &(common.write_flags ++ [_][]const u8{"owner"}), .run = run },
    .{ .path = "package link", .takes = &scope, .run = run },
    .{ .path = "package unlink", .takes = &scope, .run = run },
    .{ .path = "package upload", .takes = &scope, .run = run },
    .{ .path = "package delete", .takes = &(scope ++ [_][]const u8{ "all", "yes" }), .run = run },
};

const file_fields = shape.sorted(&.{
    .{ .name = "id", .as = .int }, .{ .name = "name" }, .{ .name = "properties", .as = .{ .with = properties } }, .{ .name = "sha256" }, .{ .name = "size", .as = .{ .with = size } },
});
fn properties(_: std.mem.Allocator, v: json.Value) !json.Value {
    const obj = shape.at(v, "properties");
    return if (obj == .object) obj else .{ .object = .empty };
}
fn size(_: std.mem.Allocator, v: json.Value) !json.Value {
    return .{ .integer = if (shape.at(v, "size") == .integer) shape.int(v, "size") else shape.int(v, "Size") };
}

const fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time }, .{ .name = "creator", .as = .login }, .{ .name = "files", .as = .{ .many = file_fields } }, .{ .name = "id", .as = .int }, .{ .name = "name" }, .{ .name = "owner", .as = .login }, .{ .name = "repository", .from = "repository.full_name" }, .{ .name = "type" }, .{ .name = "url", .from = "html_url" }, .{ .name = "version" },
});
const brief = fields[0..2].* ++ fields[3..].*;

fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const verb = inv.path()["package ".len..];
    try code.requireText(ctx, "package argument", inv.positionals);
    if (eql(u8, verb, "delete") and (inv.on("all") == (inv.arg(2) != null))) return common.usage(ctx, "select one version or --all", .{});
    const owner = try code.notBlank(ctx, inv, "owner");
    var place = try accounts.scope(ctx, inv, owner == null and (try target.current(ctx, inv) != null or (try @import("../git.zig").remotes(ctx)).len != 0));
    const reg = Registry{ .client = &place.client, .owner = owner orelse if (place.repo) |r| r.owner else try target.me(ctx, &place.client) };
    if (!target.segment(reg.owner)) return common.usage(ctx, "invalid package owner", .{});
    const kind = inv.arg(0) orelse "";
    const name = inv.arg(1) orelse "";
    if (eql(u8, verb, "list") or eql(u8, verb, "versions")) {
        const versions = inv.arg(0) != null;
        const upto = std.math.mul(u32, p.page, p.limit) catch return p.list(&.{}, &brief, &.{});
        const list = try reg.list(if (versions) kind else inv.get("type"), inv.get("search"), if (versions) name else null, upto +| 1);
        try p.hint(list.len);
        return p.list(p.window(list), &brief, &.{ "type", "name", "version", "repository", "created_at" });
    }
    if (eql(u8, verb, "view")) return p.one(try reg.view(kind, name, inv.arg(2)), fields);
    if (eql(u8, verb, "delete")) {
        try common.confirm(ctx, inv, "Delete {s}/{s}/{s} ({s})?", .{ reg.owner, kind, name, inv.arg(2) orelse "all versions" });
        try reg.delete(kind, name, inv.arg(2));
    } else if (eql(u8, verb, "upload")) {
        const paths = try ctx.alloc.dupe([]const u8, inv.positionals[2..]);
        for (paths) |*path| path.* = try common.inCwd(ctx, path.*);
        try reg.upload(kind, name, paths);
    } else {
        var repo = inv.arg(2);
        if (repo) |s| {
            if (std.mem.indexOfScalar(u8, s, '/')) |i| {
                if (!std.ascii.eqlIgnoreCase(reg.owner, s[0..i])) return common.usage(ctx, "package and repository owners must match", .{});
                repo = s[i + 1 ..];
            }
            if (!target.segment(repo.?)) return common.usage(ctx, "invalid repository name", .{});
        }
        try reg.link(kind, name, repo);
    }
    return 0;
}
