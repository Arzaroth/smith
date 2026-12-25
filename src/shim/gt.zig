//! smith answering as `gt`, Gitea's CLI, from smith's own logins.
const std = @import("std");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const api = @import("../api.zig");
const api_command = @import("../cmd/api.zig");
const surface = @import("surface.zig");
const output = @import("output.zig");
const read = @import("gt_read.zig");
const shape = @import("shape.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const recorded: surface.Surface = @import("gt.zon");

pub const tool: Tool = Tool.validate(.{
    .name = "gt",
    .title = "Gitea's CLI",
    .grammar = .{
        .surface = &recorded,
        .dialect = .cobra,
        .globals = &.{
            .{ .long = "csv", .kind = .value },
            .{ .long = "cwd", .kind = .value },
            .{ .long = "debug", .kind = .none },
            .{ .long = "host", .kind = .value },
            .{ .long = "interactive", .kind = .none },
            .{ .long = "jq", .short = 'q', .kind = .value },
            .{ .long = "json", .kind = .value },
            .{ .long = "no-input", .kind = .none },
            .{ .long = "remote", .kind = .value },
            .{ .long = "repo", .short = 'R', .kind = .value },
            .{ .long = "sudo", .kind = .value },
            .{ .long = "template", .kind = .value },
            .{ .long = "user", .kind = .value },
            .{ .long = "yes", .short = 'y', .kind = .none },
        },
        .everywhere = &.{ "debug", "host", "interactive", "no-input", "sudo", "user" },
    },
    .exit = .{ .usage = 2, .auth = 4, .no_command = 0 },
    .error_format = "GITEA_CLI_ERROR_FORMAT",
    .answers = &([_]Tool.Answer{
        .{ .path = "version", .run = version },
        .{ .path = "auth status", .takes = &(output.flags ++ [_][]const u8{ "active", "verify", "host", "user" }), .run = authStatus },
        .{ .path = "auth token", .takes = &.{ "host", "user" }, .run = authToken },
        .{ .path = "config get", .takes = &(output.flags ++ [_][]const u8{"host"}), .run = configGet },
        .{ .path = "api", .takes = &.{ "host", "user", "method", "input", "field", "raw-field", "header", "include", "paginate", "silent", "jq" }, .run = request },
    } ++ read.answers ++ @import("gt_issue.zig").answers ++ @import("gt_discussion.zig").answers ++ @import("gt_label.zig").answers ++ @import("gt_milestone.zig").answers ++ @import("gt_pull.zig").answers ++ @import("gt_review.zig").answers ++ @import("gt_repo.zig").answers ++ @import("gt_branch.zig").answers ++ @import("gt_commit.zig").answers ++ @import("gt_tag.zig").answers ++ @import("gt_release.zig").answers ++ @import("gt_org.zig").answers ++ @import("gt_admin.zig").answers ++ @import("gt_user.zig").answers ++ @import("gt_time.zig").answers ++ @import("gt_package.zig").answers ++ @import("gt_run.zig").answers ++ @import("gt_runner.zig").answers ++ @import("gt_secret.zig").answers ++ @import("gt_webhook.zig").answers ++ @import("gt_wiki.zig").answers ++ @import("gt_local.zig").answers),
    .refusals = &([_]Tool.Refusal{
        .{ .path = "extension", .why = "extensions are programs written for gt itself" },
        .{ .path = "skill", .why = "it installs agent skills for gt" },
        .{ .path = "upgrade", .why = "this is smith; upgrade it the way it was installed" },
        .{ .path = "admin user badge", .why = no_api },
        .{ .path = "issue move", .why = no_projects },
        .{ .path = "pr queue", .why = no_api },
        .{ .path = "pr review edit", .why = no_api },
        .{ .path = "pr review resolve", .why = no_api },
        .{ .path = "pr review unresolve", .why = no_api },
        .{ .path = "project", .why = no_projects },
        .{ .path = "runner disable", .why = no_api },
        .{ .path = "runner enable", .why = no_api },
        .{ .path = "runner group", .why = no_api },
        .{ .path = "search code", .why = no_api },
        .{ .path = "webhook delivery", .why = no_api },
        .{ .path = "workflow disable", .why = no_api },
        .{ .path = "workflow enable", .why = no_api },
        .{ .path = "workflow source", .why = no_api },
    } ++ @import("gt_issue.zig").refusals ++ @import("gt_discussion.zig").refusals ++ @import("gt_label.zig").refusals ++ @import("gt_milestone.zig").refusals ++ @import("gt_pull.zig").refusals ++ @import("gt_review.zig").refusals ++ @import("gt_repo.zig").refusals ++ @import("gt_branch.zig").refusals ++ @import("gt_commit.zig").refusals ++ @import("gt_tag.zig").refusals ++ @import("gt_release.zig").refusals ++ @import("gt_org.zig").refusals ++ @import("gt_admin.zig").refusals ++ @import("gt_user.zig").refusals ++ @import("gt_time.zig").refusals ++ @import("gt_package.zig").refusals ++ @import("gt_run.zig").refusals ++ @import("gt_runner.zig").refusals ++ @import("gt_secret.zig").refusals ++ @import("gt_webhook.zig").refusals ++ @import("gt_wiki.zig").refusals ++ @import("gt_local.zig").refusals),
});

const no_api = "Forgejo's API has nothing like it";
const no_projects = "Forgejo has no API for projects";

fn version(ctx: *Ctx, _: *const Invocation) !u8 {
    try ctx.out.print("gt version {s} (smith {s})\n", .{ recorded.version, app.version });
    return 0;
}

fn authStatus(ctx: *Ctx, inv: *const Invocation) !u8 {
    const out = try output.wanted(ctx, inv);
    const cfg = try config.load(ctx);
    var items: std.ArrayList(std.json.ObjectMap) = .empty;
    for (cfg.hosts) |h| {
        if (inv.on("active") and !h.active) continue;
        if (inv.get("host")) |url| if (!try target.names(ctx, h, url)) continue;
        if (inv.get("user")) |u| if (!std.ascii.eqlIgnoreCase(h.user orelse "", u)) continue;
        const problem: ?[]const u8 = if (inv.on("verify")) try verify(ctx, cfg, h) else null;
        const url = try h.webBase(ctx.alloc);
        const oauth = h.oauth_client_id != null;
        if (out == null) {
            try ctx.out.print("{s} {s}{s}{s}{s}\n", .{ url, h.user orelse "", if (h.active) " (active)" else "", if (problem != null) ": " else "", problem orelse "" });
            continue;
        }
        var item: std.json.ObjectMap = .empty;
        try item.put(ctx.alloc, "host", .{ .string = url });
        try item.put(ctx.alloc, "user", .{ .string = h.user orelse "" });
        try item.put(ctx.alloc, "active", .{ .bool = h.active });
        try item.put(ctx.alloc, "method", .{ .string = if (oauth) "oauth" else "token" });
        try item.put(ctx.alloc, "credential_store", .{ .string = if (h.keyring) "keyring" else "file" });
        if (out.?.wants("credential_available")) try item.put(ctx.alloc, "credential_available", .{ .bool = (try target.withToken(ctx, cfg, h)).token != null });
        if (h.expires_at) |at| try item.put(ctx.alloc, "expires_at", .{ .string = try shape.timestamp(ctx.alloc, at) });
        if (inv.on("verify")) try item.put(ctx.alloc, "verified", .{ .bool = problem == null });
        if (problem) |p| try item.put(ctx.alloc, "error", .{ .string = p });
        try items.append(ctx.alloc, item);
    }
    if (out) |o| {
        try o.write(ctx, items.items, false);
        return 0;
    }
    if (cfg.hosts.len > 0) return 0;
    try ctx.err.writeAll("not logged in; run `smith auth login`\n");
    return error.AuthRequired;
}

/// Why a login does not work, or null when it does. As in gt, "cannot
/// reach" opens the message only when the server gave no verdict on it.
fn verify(ctx: *Ctx, cfg: config.Config, stored: config.Host) !?[]const u8 {
    var said: std.Io.Writer.Allocating = .init(ctx.alloc);
    const saved = ctx.err;
    ctx.err = &said.writer;
    defer ctx.err = saved;

    const h = try target.withToken(ctx, cfg, stored);
    if (h.token == null) return "no token stored; run `smith auth login`";
    var client = api.Client.init(ctx, h) catch |e| switch (e) {
        error.Reported => return std.mem.trim(u8, said.written(), " \n"),
        else => return e,
    };
    const r = client.raw(.GET, "/user", .{}) catch |e| switch (e) {
        error.Reported => {
            const why = std.mem.trim(u8, said.written(), " \n");
            if (std.mem.startsWith(u8, why, "cannot reach")) return why;
            return try std.fmt.allocPrint(ctx.alloc, "cannot reach {s}: {s}", .{ h.name, why });
        },
        else => return e,
    };
    return switch (r.status) {
        200, 403 => null,
        401 => "the token is invalid or expired; run `smith auth login`",
        else => try std.fmt.allocPrint(ctx.alloc, "cannot reach {s}: it answered HTTP {d}", .{ h.name, r.status }),
    };
}

fn authToken(ctx: *Ctx, inv: *const Invocation) !u8 {
    const client = try api.Client.init(ctx, try target.requireLogin(ctx, inv));
    try ctx.out.print("{s}\n", .{client.host.token.?});
    return 0;
}

fn configGet(ctx: *Ctx, inv: *const Invocation) !u8 {
    const key = inv.arg(0).?;
    const known = enum { default_host, git_protocol, ssh_host, user };
    const setting = std.meta.stringToEnum(known, key) orelse {
        try ctx.err.print("smith answers default_host, git_protocol, ssh_host and user, not \"{s}\"\n", .{key});
        return error.Usage;
    };
    const cfg = try config.load(ctx);
    const value: ?[]const u8 = if (setting == .default_host) blk: {
        const h = cfg.defaultHost(ctx) orelse break :blk null;
        break :blk try h.webBase(ctx.alloc);
    } else blk: {
        const url = target.instance(ctx, inv) orelse if (cfg.defaultHost(ctx)) |h| try h.webBase(ctx.alloc) else {
            try ctx.err.print("pass --host with the server's URL to read {s}\n", .{key});
            return error.Usage;
        };
        const h = try target.account(ctx, cfg, url, null) orelse break :blk null;
        break :blk switch (setting) {
            .default_host => unreachable,
            .git_protocol => @tagName(h.git_protocol),
            .ssh_host => h.ssh_host,
            .user => h.user,
        };
    };
    if (value == null) return 1;
    if (try output.wanted(ctx, inv)) |out| {
        var item: std.json.ObjectMap = .empty;
        try item.put(ctx.alloc, key, .{ .string = value.? });
        try out.write(ctx, &.{item}, true);
    } else try ctx.out.print("{s}\n", .{value.?});
    return 0;
}

fn request(ctx: *Ctx, inv: *const Invocation) !u8 {
    const h = try target.requireLogin(ctx, inv);
    var endpoint = inv.arg(0).?;
    const base = try h.apiBase(ctx.alloc);
    if (std.mem.indexOf(u8, endpoint, "://") != null) {
        if (!std.ascii.startsWithIgnoreCase(endpoint, base) or !std.mem.startsWith(u8, endpoint[base.len..], "/"))
            return ctx.fail("expected a URL under {s}/, got {s}", .{ base, endpoint });
        endpoint = endpoint[base.len..];
    } else {
        if (std.mem.indexOfScalar(u8, endpoint, '{') != null) return ctx.fail("smith does not fill in {s}; write the repository out", .{endpoint});
        endpoint = std.mem.trimStart(u8, endpoint, "/");
        if (std.mem.startsWith(u8, endpoint, "api/v1/")) endpoint = endpoint["api/v1/".len..];
        endpoint = try std.fmt.allocPrint(ctx.alloc, "/{s}", .{endpoint});
    }

    const sent = try api_command.prepare(ctx, endpoint, inv.names, inv.values);
    var client = try api.Client.init(ctx, h);
    ctx.jq = inv.get("jq");
    if (inv.on("paginate") and sent.method == .GET) {
        if (inv.on("include")) return ctx.fail("smith cannot combine --paginate with --include", .{});
        const items = try client.listValues(sent.endpoint, std.math.maxInt(u32), null);
        if (!inv.on("silent")) try api.printJson(ctx, items);
        return 0;
    }
    const r = try client.raw(sent.method, sent.endpoint, .{ .body = sent.body, .extra_headers = sent.headers });
    if (inv.on("include")) try ctx.err.writeAll(r.head);
    if (!r.ok()) ctx.jq = null;
    if (!inv.on("silent")) try api_command.writeBody(ctx, r.body);
    if (r.ok()) return 0;
    try ctx.err.print("the server answered HTTP {d}\n", .{r.status});
    return if (r.status == 401) error.AuthRequired else 1;
}
