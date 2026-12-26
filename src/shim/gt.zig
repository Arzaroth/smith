//! smith answering as `gt`, Gitea's CLI, from smith's own logins.
const std = @import("std");
const app = @import("../app.zig");
const Ctx = @import("../Ctx.zig");
const config = @import("../config.zig");
const api = @import("../api.zig");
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
    .expand = @import("gt_local.zig").expand,
    .answers = &([_]Tool.Answer{
        .{ .path = "version", .run = version },
        .{ .path = "schema", .takes = &.{"jq"}, .run = schema },
        .{ .path = "auth git-credential", .takes = &.{ "host", "user" }, .run = @import("gt_credential.zig").run },
        .{ .path = "help", .run = help },
        .{ .path = "man", .takes = &.{"output-file"}, .run = manual },
        .{ .path = "environment", .run = help },
        .{ .path = "exit-codes", .run = help },
        .{ .path = "extensions", .run = help },
        .{ .path = "formatting", .run = help },
        .{ .path = "auth status", .takes = &(output.flags ++ [_][]const u8{ "active", "verify", "host", "user" }), .run = authStatus },
        .{ .path = "auth token", .takes = &.{ "host", "user" }, .run = authToken },
    } ++ @import("gt_api.zig").answers ++ read.answers ++ @import("gt_search.zig").answers ++ @import("gt_checkout.zig").answers ++ @import("gt_backport.zig").answers ++ @import("gt_issue.zig").answers ++ @import("gt_discussion.zig").answers ++ @import("gt_label.zig").answers ++ @import("gt_milestone.zig").answers ++ @import("gt_pull.zig").answers ++ @import("gt_review.zig").answers ++ @import("gt_repo.zig").answers ++ @import("gt_branch.zig").answers ++ @import("gt_commit.zig").answers ++ @import("gt_tag.zig").answers ++ @import("gt_release.zig").answers ++ @import("gt_org.zig").answers ++ @import("gt_admin.zig").answers ++ @import("gt_user.zig").answers ++ @import("gt_time.zig").answers ++ @import("gt_package.zig").answers ++ @import("gt_run.zig").answers ++ @import("gt_runner.zig").answers ++ @import("gt_secret.zig").answers ++ @import("gt_webhook.zig").answers ++ @import("gt_wiki.zig").answers ++ @import("gt_local.zig").answers),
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

fn schema(ctx: *Ctx, inv: *const Invocation) !u8 {
    const path = if (try lookup(ctx, inv.positionals)) |cmd| cmd.path else "";
    const Entry = struct { command: []const u8, fields: []const std.json.Value };
    var result: std.ArrayList(Entry) = .empty;
    const a = ctx.alloc;
    for (recorded.commands) |cmd| {
        if (cmd.types.len == 0) continue;
        if (path.len != 0 and (!std.mem.startsWith(u8, cmd.path, path) or (cmd.path.len != path.len and cmd.path[path.len] != ' '))) continue;
        const fields = try a.alloc(std.json.Value, cmd.types.len);
        for (fields, cmd.json, cmd.types) |*field, name, t| {
            var obj: std.json.ObjectMap = .empty;
            if (t.format) |s| try obj.put(a, "format", .{ .string = s });
            if (t.items) |s| try obj.put(a, "items", .{ .string = s });
            try obj.put(a, "name", .{ .string = name });
            if (t.nullable) try obj.put(a, "nullable", .{ .bool = true });
            if (t.type) |s| try obj.put(a, "type", .{ .string = s });
            field.* = .{ .object = obj };
        }
        try result.append(a, .{ .command = try std.fmt.allocPrint(a, "gt {s}", .{cmd.path}), .fields = fields });
    }
    if (result.items.len == 0) return @import("gt_common.zig").usage(ctx, "gt {s} has no fixed JSON fields", .{path});
    const report = .{ .commands = result.items, .schema_version = @as(u8, 1) };
    ctx.jq = inv.get("jq");
    if (ctx.jq != null or ctx.stdout_tty) try api.printJson(ctx, report) else {
        try std.json.Stringify.value(report, .{}, ctx.out);
        try ctx.out.writeByte('\n');
    }
    return 0;
}

fn topic(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "environment")) return "Select a host with --host, GITEA_CLI_HOST or GITEA_INSTANCE_URL. GITEA_TOKEN requires an environment host. GITEA_CLI_USER selects a login. GITEA_CLI_REPO selects a repository. Use --no-input for scripts and GITEA_CLI_ERROR_FORMAT=json for machine-readable errors.";
    if (std.mem.eql(u8, name, "exit-codes")) return "0 success, 1 failure, 2 usage, 3 canceled, 4 authentication required, 5 unsuccessful result, 6 changed head, 8 pending.";
    if (std.mem.eql(u8, name, "extensions")) return "Smith cannot install or execute gt extensions. Use gt alias set to give a built-in command another name.";
    if (std.mem.eql(u8, name, "formatting")) return "Use --json or --csv with comma-separated field names. Run gt schema followed by a command path to discover its fields. Use --jq to filter JSON or --template to format a result.";
    return null;
}

fn lookup(ctx: *Ctx, words: []const []const u8) !?*const surface.Command {
    var selected: ?*const surface.Command = null;
    for (words) |word| selected = recorded.child(if (selected) |c| c.path else "", word) orelse return @import("gt_common.zig").usage(ctx, "unknown command {s}", .{word});
    return selected;
}

fn help(ctx: *Ctx, inv: *const Invocation) !u8 {
    const target_cmd = if (std.mem.eql(u8, inv.path(), "help")) try lookup(ctx, inv.positionals) else inv.command;
    if (target_cmd) |cmd| if (topic(cmd.path)) |s| {
        try ctx.out.print("{s}\n", .{s});
        return 0;
    };
    try surface.writeHelp(ctx.out, "gt", tool.grammar, target_cmd);
    return 0;
}

fn page(w: *std.Io.Writer, cmd: ?*const surface.Command) !void {
    const name = if (cmd) |c| c.path else "";
    try w.print(".TH GT 1\n.SH NAME\ngt {s}\n.SH SYNOPSIS\n.nf\n", .{name});
    try surface.writeHelp(w, "gt", tool.grammar, cmd);
    try w.writeAll(".fi\n");
    if (topic(name)) |s| try w.print(".SH DESCRIPTION\n{s}\n", .{s});
}

fn manual(ctx: *Ctx, inv: *const Invocation) !u8 {
    const cmd = try lookup(ctx, inv.positionals);
    const dest = inv.get("output-file") orelse "-";
    var buf: std.Io.Writer.Allocating = .init(ctx.alloc);
    const w = if (std.mem.eql(u8, dest, "-")) ctx.out else &buf.writer;
    try page(w, cmd);
    if (cmd == null) for (recorded.commands) |*c| try page(w, c);
    if (w != ctx.out) {
        const path = try @import("gt_common.zig").inCwd(ctx, dest);
        std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = buf.written(), .flags = .{ .exclusive = true } }) catch |err| return ctx.fail("cannot write {s}: {t}", .{ path, err });
    }
    return 0;
}
