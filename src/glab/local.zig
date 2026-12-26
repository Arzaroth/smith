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

const config = @import("../config.zig");
const settings = @import("../settings.zig");
const raw = @import("../cmd/api.zig");
const fmt = std.fmt.allocPrint;

pub const answers = [_]Tool.Answer{
    .{ .path = "api", .takes = &.{ "field", "raw-field", "header", "hostname", "input", "method", "include", "paginate", "silent", "jq", "output" }, .run = request },
    .{ .path = "auth login", .takes = &.{ "hostname", "api-protocol", "ssh-hostname", "git-protocol", "setup-git-credential-helper", "stdin", "token", "web", "insecure-storage" }, .run = auth },
    .{ .path = "auth logout", .takes = &.{"hostname"}, .run = auth },
    .{ .path = "auth status", .takes = &.{ "hostname", "all", "show-token", "output", "jq" }, .run = auth },
    .{ .path = "config edit", .run = preference },
    .{ .path = "config get", .takes = &.{ "global", "host" }, .run = preference },
    .{ .path = "config set", .takes = &.{ "global", "host" }, .run = preference },
    .{ .path = "config path", .takes = &.{"dir"}, .run = preference },
    .{ .path = "alias set", .takes = &.{"shell"}, .run = alias },
    .{ .path = "alias delete", .run = alias },
    .{ .path = "alias list", .run = alias },
};
pub const refusals = [_]Tool.Refusal{
    .{ .path = "auth configure-docker", .why = "smith does not configure GitLab registry credentials" },
    .{ .path = "auth docker-helper", .why = "smith does not serve credentials to Docker" },
    .{ .path = "auth dpop-gen", .why = "Forgejo does not use GitLab DPoP credentials" },
};

fn request(ctx: *Ctx, inv: *const Invocation) !u8 {
    var path = std.mem.trimStart(u8, inv.arg(0).?, "/");
    if (std.mem.startsWith(u8, path, "api/v1/")) path = path[7..];
    if (std.mem.indexOf(u8, path, "://") != null or std.mem.startsWith(u8, path, "projects/") or std.mem.startsWith(u8, path, "api/v4/") or eql(path, "graphql"))
        return common.usage(ctx, "glab api uses Forgejo REST paths such as /repos/OWNER/REPO", .{});
    const format = try common.choice(ctx, inv, "output", &.{ "json", "ndjson" });
    const lines = eql(format, "ndjson");
    ctx.jq = inv.get("jq");
    if (lines and ctx.jq != null) return common.usage(ctx, "--jq needs JSON output", .{});
    var client = try common.hostClient(ctx, inv.get("hostname"));
    const sent = try raw.prepare(ctx, try fmt(ctx.alloc, "/{s}", .{path}), inv.names, inv.values);
    if (inv.on("paginate")) {
        if (inv.on("include") or sent.method != .GET or sent.headers.len != 0 or sent.body != null or ctx.jq != null) return common.usage(ctx, "--paginate needs a plain GET without --include, --jq, headers or a body", .{});
        const values = try client.listValues(sent.endpoint, std.math.maxInt(u32), null);
        if (inv.on("silent")) return 0;
        if (!lines) return common.printJson(ctx, try common.array(ctx, values));
        for (values) |v| _ = try common.printJson(ctx, v);
        return 0;
    }
    const r = try client.raw(sent.method, sent.endpoint, .{ .body = sent.body, .extra_headers = sent.headers });
    if (inv.on("include")) try ctx.out.writeAll(r.head);
    if (!r.ok()) ctx.jq = null;
    if (!inv.on("silent")) {
        if (lines and r.ok() and r.body.len > 0) {
            const v = try client.parseValue(r.body);
            if (v == .array) {
                for (v.array.items) |item| _ = try common.printJson(ctx, item);
            } else _ = try common.printJson(ctx, v);
        } else try raw.writeBody(ctx, r.body);
    }
    if (!r.ok()) return client.failStatus(sent.method, sent.endpoint, r);
    return 0;
}

fn auth(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "all", "hostname" });
    try common.exclusive(ctx, inv, &.{ "web", "stdin", "token" });
    const hostname = inv.get("hostname");
    if (try common.wantsJson(ctx, inv)) {
        if (inv.on("show-token")) return common.usage(ctx, "tokens are excluded from JSON", .{});
        const cfg = try config.load(ctx);
        const wanted = if (inv.on("all")) null else hostname orelse cfg.defaultName(ctx) orelse return ctx.fail("select a Forgejo host with --hostname", .{});
        var hosts: json.Array = .init(ctx.alloc);
        var code: u8 = 0;
        for (cfg.hosts) |h| {
            if (!h.active) continue;
            if (wanted) |w| if (!h.matches(w)) continue;
            var client = try api.Client.init(ctx, try config.withEnv(ctx, cfg, h));
            const r = try client.raw(.GET, "/user", .{});
            var entry: json.Value = .{ .object = .empty };
            try shapes.put(ctx, &entry, "host", h.name);
            try shapes.put(ctx, &entry, "state", if (r.ok()) "success" else "error");
            try shapes.put(ctx, &entry, "git_protocol", @tagName(h.git_protocol));
            try shapes.put(ctx, &entry, "api_protocol", h.scheme);
            try shapes.put(ctx, &entry, "api_endpoint", client.base);
            if (r.ok()) try shapes.put(ctx, &entry, "user", shape.text(try client.parseValue(r.body), "login")) else code = 1;
            try hosts.append(entry);
        }
        var out: json.Value = .{ .object = .empty };
        try shapes.put(ctx, &out, "hosts", json.Value{ .array = hosts });
        _ = try common.printJson(ctx, out);
        return if (hosts.items.len == 0) 1 else code;
    }
    var a = try common.Argv.init(ctx, &.{ "auth", inv.path()["auth ".len..] });
    const cfg = try config.load(ctx);
    try a.flag("hostname", if (inv.on("all")) null else hostname orelse cfg.defaultName(ctx));
    try a.flag("git-protocol", inv.get("git-protocol"));
    try a.flag("scheme", inv.get("api-protocol"));
    try a.flag("ssh-host", inv.get("ssh-hostname"));
    try a.on("show-token", inv.on("show-token"));
    try a.on("insecure-storage", inv.on("insecure-storage"));
    try a.on("web", inv.on("web"));
    try a.on("with-token", inv.on("stdin") or inv.given("token"));
    const saved = ctx.stdin_data;
    defer if (inv.given("token")) {
        ctx.stdin_data = saved;
    };
    if (inv.get("token")) |token| {
        if (hostname == null) return common.usage(ctx, "give the Forgejo --hostname for this token", .{});
        ctx.stdin_data = token;
    }
    if (!inv.on("setup-git-credential-helper")) return a.run();
    const host = hostname orelse cfg.defaultName(ctx) orelse return common.usage(ctx, "give --hostname to configure the Git credential helper", .{});
    const result = try a.run();
    if (result != 0) return result;
    return common.smith(ctx, &.{ "auth", "setup-git", "--hostname", host });
}

fn preference(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (eql(inv.path(), "config edit")) {
        try settings.edit(ctx);
        return 0;
    }
    if (eql(inv.path(), "config path")) {
        const dir = try config.dir(ctx);
        try ctx.out.print("{s}\n", .{if (inv.on("dir")) dir else try std.fs.path.join(ctx.alloc, &.{ dir, "config.zon" })});
        return 0;
    }
    try common.exclusive(ctx, inv, &.{ "host", "global" });
    var a = try common.Argv.init(ctx, &.{ "config", inv.path()["config ".len..] });
    try a.flag("host", inv.get("host"));
    try a.add("--");
    for (inv.positionals) |word| try a.add(word);
    return a.run();
}

fn alias(ctx: *Ctx, inv: *const Invocation) !u8 {
    const commands = @import("../cmd/settings.zig");
    var prefs = try settings.load(ctx);
    if (eql(inv.path(), "alias list")) {
        for (prefs.glab_aliases) |a| try ctx.out.print("{s}\t{s}\n", .{ a.name, a.expansion });
        return 0;
    }
    const name = inv.arg(0).?;
    if (name.len == 0 or name[0] == '-' or std.mem.indexOfAny(u8, name, " \t") != null) return common.usage(ctx, "invalid alias name", .{});
    const glab = @import("glab.zig");
    if (inv.arg(1)) |text| {
        if (glab.isCommand(name)) return common.usage(ctx, "{s} is a glab command", .{name});
        const expansion = if (inv.on("shell")) blk: {
            if (std.mem.trim(u8, text, " \t\n").len == 0) return common.usage(ctx, "supply a shell command", .{});
            break :blk try std.mem.concat(ctx.alloc, u8, &.{ "!", text });
        } else blk: {
            const words = settings.split(ctx.alloc, text) catch return common.usage(ctx, "invalid alias expansion", .{});
            if (words.len == 0 or !glab.isCommand(words[0])) return common.usage(ctx, "supply a glab command", .{});
            break :blk text;
        };
        _ = try commands.putAlias(ctx, &prefs.glab_aliases, name, expansion, true);
    } else try commands.removeAlias(ctx, &prefs.glab_aliases, name);
    try settings.save(ctx, prefs);
    return 0;
}
