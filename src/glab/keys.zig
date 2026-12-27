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

pub const answers = [_]Tool.Answer{
    .{ .path = "deploy-key add", .takes = &.{ "repo", "title", "can-push" }, .run = key },
    .{ .path = "deploy-key delete", .takes = &.{"repo"}, .run = key },
    .{ .path = "deploy-key list", .takes = &(common.list_flags ++ [_][]const u8{"show-id"}), .run = key },
    .{ .path = "deploy-key get", .takes = &common.read_flags, .run = key },
    .{ .path = "ssh-key add", .takes = &.{ "repo", "title", "usage-type" }, .run = key },
    .{ .path = "ssh-key delete", .takes = &.{"repo"}, .run = key },
    .{ .path = "ssh-key list", .takes = &(common.list_flags ++ [_][]const u8{"show-id"}), .run = key },
    .{ .path = "ssh-key get", .takes = &common.read_flags, .run = key },
    .{ .path = "gpg-key add", .takes = &.{"repo"}, .run = key },
    .{ .path = "gpg-key delete", .takes = &.{"repo"}, .run = key },
    .{ .path = "gpg-key list", .takes = &(common.read_flags ++ [_][]const u8{"show-id"}), .run = key },
    .{ .path = "gpg-key get", .takes = &common.read_flags, .run = key },
};
pub const refusals = [_]Tool.Refusal{};

fn key(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    const deploy = std.mem.startsWith(u8, inv.path(), "deploy-key");
    const gpg = std.mem.startsWith(u8, inv.path(), "gpg-key");
    const verb = inv.path()[std.mem.indexOfScalar(u8, inv.path(), ' ').? + 1 ..];
    const fields: []const shape.Field = if (deploy) &shapes.deploy_key_fields else if (gpg) &shapes.gpg_key_fields else &shapes.key_fields;
    const at = if (deploy or inv.given("repo")) try common.place(ctx, inv, null) else null;
    var client = if (at) |p| p.client else try common.hostClient(ctx, null);
    const path = if (deploy) try at.?.path("/keys", .{}) else if (gpg) "/user/gpg_keys" else "/user/keys";
    if (eql(verb, "add")) {
        _ = try common.choice(ctx, inv, "usage-type", &.{"auth_and_signing"});
        const text = std.mem.trim(u8, try common.readFile(ctx, inv.arg(0) orelse "-"), " \r\n\t");
        if (text.len == 0 or std.mem.indexOf(u8, text, "PRIVATE KEY") != null) return common.usage(ctx, "provide a public key", .{});
        if (gpg) {
            _ = try client.sendValue(.POST, path, .{ .armored_public_key = text });
        } else {
            const title = try common.required(ctx, inv, "title");
            _ = try client.sendValue(.POST, path, .{ .title = title, .key = text, .read_only = deploy and !inv.on("can-push") });
        }
        return 0;
    }
    if (eql(verb, "list")) {
        const keys = if (gpg) try client.listValues(path, 1000, null) else try page.all(&client, path, null);
        var out: json.Array = .init(ctx.alloc);
        for (keys) |v| {
            if (as_json) {
                try out.append(try shapes.build(ctx, fields, v));
                continue;
            }
            if (inv.on("show-id")) try ctx.out.print("{d}\t", .{shape.int(v, "id")});
            try ctx.out.print("{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, if (gpg) "key_id" else "title")), try common.clean(ctx, shape.text(v, if (gpg) "public_key" else "key")) });
        }
        if (as_json) return common.printJson(ctx, .{ .array = out });
        return 0;
    }
    const id = try common.id(ctx, inv.arg(0) orelse return common.usage(ctx, "supply a key ID", .{}), "key ID");
    const item = try fmt(ctx.alloc, "{s}/{d}", .{ path, id });
    if (eql(verb, "delete")) {
        _ = try client.call(.DELETE, item, .{});
        return 0;
    }
    const v = try shapes.build(ctx, fields, try client.getValue(item));
    if (as_json) return common.printJson(ctx, v);
    try ctx.out.print("{s}\n", .{try common.clean(ctx, shape.text(v, "key"))});
    return 0;
}
