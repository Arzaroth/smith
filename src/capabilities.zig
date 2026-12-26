const std = @import("std");
const api = @import("api.zig");

pub fn available(client: *api.Client, path: []const u8, method: []const u8) !bool {
    const ctx = client.ctx;
    const url = try std.fmt.allocPrint(ctx.alloc, "{s}/swagger.v1.json", .{try client.host.webBase(ctx.alloc)});
    const response = try client.raw(.GET, url, .{});
    if (response.ok()) {
        const doc = try client.parseValue(response.body);
        const paths = field(doc, "paths");
        if (paths != .object) return ctx.fail("invalid Forgejo API description", .{});
        return field(field(paths, path), method) == .object;
    }
    if (response.status != 404 and response.status != 403) return client.failStatus(.GET, url, response);

    const version = field(try client.getValue("/version"), "version");
    if (version != .string) return ctx.fail("server did not report its version", .{});
    const major = std.fmt.parseInt(u32, std.mem.sliceTo(version.string, '.'), 10) catch return ctx.fail("unknown Forgejo version", .{});
    return major >= 18;
}

fn field(value: std.json.Value, key: []const u8) std.json.Value {
    return if (value == .object) value.object.get(key) orelse .null else .null;
}
