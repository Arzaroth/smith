const std = @import("std");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const config = @import("../config.zig");
const platform = @import("../platform.zig");
const File = @import("../state.zig").File;
const auth = @import("../cmd/auth.zig");
const Tool = @import("../shim/Tool.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const common = @import("common.zig");
const Str = []const u8;
const fmt = std.fmt.allocPrint;
const eq = common.eql;
const Invocation = Tool.Invocation;
const Value = std.json.Value;
pub const answers = [_]Tool.Answer{
    .{ .path = "auth configure-docker", .run = configure },
    .{ .path = "auth docker-helper", .run = helper },
    .{ .path = "token list", .takes = &.{ "active", "user", "jq", "output" }, .run = tokens },
    .{ .path = "token revoke", .takes = &.{ "user", "jq", "output" }, .run = tokens },
};
fn tokens(ctx: *Ctx, inv: *const Invocation) !u8 {
    const json = try common.wantsJson(ctx, inv);
    const user = inv.get("user") orelse return common.usage(ctx, "use --user @me for personal tokens, Forgejo has no project tokens", .{});
    var client = try common.hostClient(ctx, null);
    const cfg = try config.load(ctx);
    const stored = cfg.find(client.host.name) orelse return ctx.fail("sign in to this host before managing personal tokens", .{});
    if (!std.ascii.eqlIgnoreCase(stored.name, client.host.name) or client.host.token == null) return ctx.fail("personal tokens require an exact configured host", .{});
    const login = shape.text(try client.getValue("/user"), "login");
    if (login.len == 0 or (!eq(user, "@me") and !std.ascii.eqlIgnoreCase(user, login))) return ctx.fail("only the signed-in user's tokens are available", .{});
    const path = try fmt(ctx.alloc, "/users/{s}/tokens", .{try api.escape(ctx.alloc, login)});
    const items = try client.listValues(path, std.math.maxInt(u32), null);
    var safe: std.ArrayList(Value) = .empty;
    for (items) |item| {
        const id = shape.int(item, "id");
        const name = shape.text(item, "name");
        if (id <= 0 or name.len == 0) return ctx.fail("invalid token record", .{});
        if (inv.arg(0)) |requested| {
            if (!eq(requested, name) and !eq(requested, try fmt(ctx.alloc, "{d}", .{id}))) continue;
        }
        var record = try shapes.build(ctx, &.{ .{ .name = "id", .as = .int }, .{ .name = "name" }, .{ .name = "created_at" } }, item);
        try shapes.put(ctx, &record, "scopes", shape.at(item, "scopes"));
        try shapes.put(ctx, &record, "active", true);
        try safe.append(ctx.alloc, record);
    }
    if (inv.arg(0) != null) {
        if (safe.items.len != 1) return ctx.fail("expected exactly one personal token matching the name or ID", .{});
        const token = safe.items[0];
        const id = shape.int(token, "id");
        const target = try fmt(ctx.alloc, "{s}/{d}", .{ path, id });
        if (ctx.interactive() and !try ctx.confirm(try fmt(ctx.alloc, "Revoke personal token {s} ({d})?", .{ try common.clean(ctx, shape.text(token, "name")), id }), false)) return error.Canceled;
        const pass = if (ctx.stdin_tty) try ctx.promptSecret("Forgejo password:") else std.mem.trimEnd(u8, try ctx.readStdin(), "\r\n");
        if (pass.len == 0) return ctx.fail("Forgejo requires the account password to revoke a token, supply it on stdin", .{});
        const basic = try auth.basicAuth(ctx, login, pass);
        var response = try client.raw(.DELETE, target, .{ .authorization = basic });
        if ((response.status == 401 or response.status == 403) and ctx.interactive()) {
            const code = try ctx.promptSecret("Two-factor code:");
            if (code.len != 0) response = try client.raw(.DELETE, target, .{ .authorization = basic, .extra_headers = try auth.otpHeaders(ctx, code) });
        }
        if (!response.ok()) return client.failStatus(.DELETE, target, response);
        if (json) {
            var revoked = token;
            try shapes.put(ctx, &revoked, "active", false);
            return common.printJson(ctx, revoked);
        }
        try ctx.out.print("Revoked personal token {d}\n", .{id});
        return 0;
    }
    if (json) return common.printJson(ctx, try common.array(ctx, safe.items));
    for (safe.items) |item| try ctx.out.print("{d}\t{s}\t{s}\n", .{ shape.int(item, "id"), try common.clean(ctx, shape.text(item, "name")), shape.text(item, "created_at") });
    return 0;
}

fn helper(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (!eq(inv.arg(0) orelse "get", "get")) return ctx.fail("docker-helper supports get only", .{});
    const raw = std.mem.trim(u8, try ctx.readStdin(), " \t\r\n");
    const start = std.mem.indexOf(u8, raw, "://");
    const host = std.mem.trimEnd(u8, if (start) |p| raw[p + 3 ..] else raw, "/");
    if (host.len == 0 or std.mem.indexOfAny(u8, host, "/@?#\\ \r\n\t") != null) return ctx.fail("invalid registry host", .{});
    const cfg = try config.load(ctx);
    const stored = for (cfg.hosts) |entry| {
        if (entry.active and std.ascii.eqlIgnoreCase(host, entry.name)) break entry;
    } else return ctx.fail("credentials not found for registry", .{});
    if (start != null and !eq(raw[0..start.?], stored.scheme)) return ctx.fail("credentials not found for registry", .{});
    var client = try api.Client.init(ctx, try config.withEnv(ctx, cfg, stored));
    if (client.host.token == null or client.host.token.?.len == 0) return ctx.fail("no registry token configured", .{});
    const user = try common.me(ctx, &client);
    try std.json.Stringify.value(.{ .Username = user, .Secret = client.host.token.? }, .{}, ctx.out);
    try ctx.out.writeByte('\n');
    return 0;
}
const program = "docker-credential-smith";
fn install(ctx: *Ctx, home: Str) !Str {
    const dir = try std.fs.path.join(ctx.alloc, &.{ home, ".local", "bin" });
    const path = try std.fs.path.join(ctx.alloc, &.{ dir, if (platform.windows) program ++ ".cmd" else program });
    const exe = try ctx.ownPath();
    const script = if (platform.windows) try fmt(ctx.alloc, "@echo off\r\n\"{s}\" --mode glab auth docker-helper %1\r\n", .{exe}) else try fmt(ctx.alloc, "#!/bin/sh\nexec {s} --mode glab auth docker-helper \"$@\"\n", .{try auth.shellQuote(ctx.alloc, exe)});
    const cwd = std.Io.Dir.cwd();
    if (try platform.findOnPath(ctx.alloc, ctx.io, ctx.env, program)) |other| if (!std.ascii.eqlIgnoreCase(path, other)) return ctx.fail("another Docker helper is already installed at {s}", .{other});
    try cwd.createDirPath(ctx.io, dir);
    cwd.writeFile(ctx.io, .{ .sub_path = path, .data = script, .flags = .{ .exclusive = true, .permissions = if (platform.windows) .default_file else .fromMode(0o700) } }) catch |e| switch (e) {
        error.PathAlreadyExists => {
            const existing = try cwd.readFileAlloc(ctx.io, path, ctx.alloc, .limited(64 * 1024));
            if (!eq(existing, script)) return ctx.fail("refusing to replace {s}", .{path});
        },
        else => return e,
    };
    return dir;
}
fn configure(ctx: *Ctx, _: *const Invocation) !u8 {
    const home = platform.home(ctx.env) orelse return ctx.fail("cannot find the home directory", .{});
    const client = try common.hostClient(ctx, null);
    const cfg = try config.load(ctx);
    const stored = cfg.find(client.host.name) orelse return ctx.fail("Docker requires a configured registry host", .{});
    if (!std.ascii.eqlIgnoreCase(stored.name, client.host.name)) return ctx.fail("Docker requires an exact registry host", .{});
    if (client.host.token == null or client.host.token.?.len == 0) return ctx.fail("sign in before configuring Docker", .{});
    const name = client.host.name;
    const dir = ctx.getenv("DOCKER_CONFIG") orelse try std.fs.path.join(ctx.alloc, &.{ home, ".docker" });
    if (!std.fs.path.isAbsolute(dir)) return ctx.fail("DOCKER_CONFIG must be an absolute path", .{});
    const file = try File.open(ctx, dir, "config.json");
    defer file.close();
    var root = try file.read(Value, .{ .object = .empty });
    if (root != .object) return ctx.fail("Docker configuration must be an object", .{});
    var helpers = root.object.get("credHelpers") orelse Value{ .object = .empty };
    if (helpers != .object) return ctx.fail("Docker credHelpers must be an object", .{});
    if (helpers.object.get(name)) |old| if (old != .string or !eq(old.string, "smith")) return ctx.fail("Docker already has a credential helper for {s}", .{name});
    const bin = try install(ctx, home);
    try shapes.put(ctx, &helpers, name, "smith");
    try shapes.put(ctx, &root, "credHelpers", helpers);
    try file.write(root);
    try ctx.out.print("Configured Docker credentials for {s}\n", .{name});
    if (!ctx.onPath(program)) try ctx.err.print("Add {s} to PATH so Docker can run {s}\n", .{ bin, program });
    return 0;
}
