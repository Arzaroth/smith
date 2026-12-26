//! `webhook`: the webhooks of a repository, an organization, the user or the
//! server.
const std = @import("std");
const json = std.json;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const owner = @import("owner.zig");
const term = @import("../term.zig");
const webhook = @import("../webhook.zig");

const change_flags = [_]cli.Flag{
    .{ .long = "events", .short = 'e', .value = "names", .help = "What to deliver, separated by commas (default push); issues and pull_request stand for all their events" },
    .{ .long = "branch-filter", .value = "glob", .help = "Only pushes to matching branches" },
    .{ .long = "authorization", .value = "header", .help = "Authorization header to send; other local users can see it in the process list" },
    .{ .long = "config", .short = 'c', .value = "key=value", .help = "A setting of the webhook's type, such as channel=#dev for slack (repeatable)" },
};

pub const command: cli.Command = .{
    .name = "webhook",
    .summary = "Manage webhooks.",
    .subs = &.{
        .{ .name = "list", .pages = true, .summary = "List webhooks.", .flags = &(owner.server_flags ++ [_]cli.Flag{ cli.limit_flag, cli.json_flag }), .run = list },
        .{ .name = "view", .summary = "Show a webhook, its URL included.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ [_]cli.Flag{cli.json_flag}), .run = view },
        .{ .name = "create", .summary = "Create a webhook.", .usage = "<url>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ change_flags ++ [_]cli.Flag{
            .{ .long = "type", .value = "name", .help = "forgejo (default), slack, discord, telegram, matrix, …" },
            .{ .long = "secret-file", .value = "file", .help = "Sign deliveries with the secret in a file (\"-\" for standard input)" },
            .{ .long = "form", .help = "Deliver form data instead of JSON" },
            .{ .long = "disabled", .help = "Create it without delivering anything yet" },
        }), .run = create },
        .{ .name = "edit", .summary = "Change a webhook; its secret can only be set when it is created.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ change_flags ++ [_]cli.Flag{
            .{ .long = "url", .value = "url", .help = "Deliver somewhere else" },
            .{ .long = "enable", .help = "Deliver events" },
            .{ .long = "disable", .help = "Stop delivering events" },
        }), .run = edit },
        .{ .name = "delete", .summary = "Delete a webhook.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &(owner.server_flags ++ [_]cli.Flag{cli.yes_flag}), .run = delete },
        .{ .name = "test", .summary = "Send a repository's webhook a push event.", .usage = "<id>", .min_args = 1, .max_args = 1, .flags = &.{cli.repo_flag}, .run = trial },
    },
};

const Hook = struct {
    id: i64,
    type: []const u8 = "",
    config: json.Value = .null,
    events: []const json.Value = &.{},
    branch_filter: []const u8 = "",
    authorization_header: []const u8 = "",
    active: bool = false,

    fn setting(h: Hook, name: []const u8) []const u8 {
        const v = if (h.config == .object) h.config.object.get(name) orelse .null else .null;
        return if (v == .string) v.string else "";
    }

    fn label(h: Hook, ctx: *Ctx) ![]const u8 {
        return std.fmt.allocPrint(ctx.alloc, "webhook {d} ({s})", .{ h.id, try webhook.redacted(ctx.alloc, h.setting("url")) });
    }
};

fn eventList(ctx: *Ctx, h: Hook) ![]const u8 {
    return std.mem.join(ctx.alloc, ", ", try webhook.sendable(ctx.alloc, h.events));
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const limit = try args.int("limit", 30);
    var s = try owner.resolve(ctx, args);
    const values = try s.client.listValues(try s.path(ctx.alloc, "/hooks", .{}), limit, null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.print("No webhooks in {s}\n", .{s.label});
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Hook, ctx, values)) |h| try table.add(ctx.alloc, &.{
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}", .{h.id}), .color = .dim },
        .{ .text = try webhook.redacted(ctx.alloc, h.setting("url")), .color = .bold },
        .{ .text = h.type },
        .{ .text = if (h.active) "active" else "disabled", .color = if (h.active) .green else .dim },
        .{ .text = try eventList(ctx, h) },
    });
    try table.write(ctx);
    return 0;
}

fn path(ctx: *Ctx, s: owner.Scope, args: *const cli.Args) ![]const u8 {
    const id = std.fmt.parseInt(u63, args.arg(0).?, 10) catch return ctx.fail("expected a webhook's id, got \"{s}\"; see `smith webhook list`", .{args.arg(0).?});
    return s.path(ctx.alloc, "/hooks/{d}", .{id});
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    const value = try s.client.getValue(try path(ctx, s, args));
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const h = try api.decode(Hook, ctx, value);
    try term.paint(ctx, ctx.out, .bold, try term.clean(ctx.alloc, h.setting("url"), false));
    try ctx.out.print("\n{s} · {s} webhook {d}\nEvents: {s}\n", .{ if (h.active) "active" else "disabled", h.type, h.id, try term.clean(ctx.alloc, try eventList(ctx, h), false) });
    if (h.branch_filter.len > 0) try ctx.out.print("Branches: {s}\n", .{try term.clean(ctx.alloc, h.branch_filter, false)});
    if (h.authorization_header.len > 0) try ctx.out.writeAll("Sends an authorization header\n");
    return 0;
}

const Change = struct {
    type: ?[]const u8 = null,
    config: ?json.Value = null,
    events: []const []const u8,
    branch_filter: []const u8,
    active: ?bool = null,
    authorization_header: ?[]const u8,
};

fn events(ctx: *Ctx, args: *const cli.Args) !?[]const []const u8 {
    if (!args.has("events")) return null;
    const names = try args.all(ctx.alloc, "events");
    if (names.len == 0) return ctx.fail("--events needs at least one event", .{});
    for (names) |n| if (!webhook.has(&webhook.events, n)) return ctx.fail("unknown event \"{s}\"; the events are {s}", .{ n, try std.mem.join(ctx.alloc, ", ", &webhook.events) });
    return names;
}

fn address(ctx: *Ctx, url: []const u8) ![]const u8 {
    return if (webhook.deliverable(url)) url else ctx.fail("expected an http(s) URL without a user or fragment", .{});
}

fn addSettings(ctx: *Ctx, args: *const cli.Args, config: *json.ObjectMap) !void {
    for (args.names, args.values) |n, v| if (std.mem.eql(u8, n, "config")) {
        const eq = std.mem.indexOfScalar(u8, v, '=') orelse 0;
        if (eq == 0) return ctx.fail("invalid --config \"{s}\"; expected key=value", .{v});
        if (webhook.has(&.{ "url", "secret", "is_system_webhook" }, v[0..eq])) return ctx.fail("--config cannot set {s}", .{v[0..eq]});
        try config.put(ctx.alloc, v[0..eq], .{ .string = v[eq + 1 ..] });
    };
}

fn create(ctx: *Ctx, args: *const cli.Args) !u8 {
    const kind = args.get("type") orelse "forgejo";
    if (!webhook.has(&webhook.types, kind)) return ctx.fail("unknown type \"{s}\"; the types are {s}", .{ kind, try std.mem.join(ctx.alloc, ", ", &webhook.types) });
    var config: json.ObjectMap = .empty;
    try config.put(ctx.alloc, "url", .{ .string = try address(ctx, args.arg(0).?) });
    try config.put(ctx.alloc, "content_type", .{ .string = if (args.has("form")) "form" else "json" });
    try addSettings(ctx, args, &config);
    if (std.mem.eql(u8, kind, "slack") and config.get("channel") == null) return ctx.fail("a slack webhook needs --config channel=#name", .{});
    const chosen = try events(ctx, args) orelse &[_][]const u8{"push"};
    if (args.get("secret-file")) |file| {
        const text = if (std.mem.eql(u8, file, "-")) try ctx.readStdin() else std.Io.Dir.cwd().readFileAlloc(ctx.io, file, ctx.alloc, .limited(1024 * 1024)) catch |e|
            return ctx.fail("cannot read {s}: {t}", .{ file, e });
        const secret = std.mem.trimEnd(u8, text, "\r\n");
        if (secret.len == 0) return ctx.fail("empty webhook secret", .{});
        try config.put(ctx.alloc, "secret", .{ .string = secret });
    }
    var s = try owner.resolve(ctx, args);
    if (s.kind == .server) try config.put(ctx.alloc, "is_system_webhook", .{ .string = "true" });
    const h = try api.decode(Hook, ctx, try s.client.sendValue(.POST, try s.path(ctx.alloc, "/hooks", .{}), Change{
        .type = kind,
        .config = .{ .object = config },
        .events = chosen,
        .branch_filter = args.get("branch-filter") orelse "",
        .active = !args.has("disabled"),
        .authorization_header = args.get("authorization"),
    }));
    try ctx.err.print("✓ Created {s} in {s}\n", .{ try h.label(ctx), s.label });
    try ctx.out.print("{s}\n", .{try s.page(ctx.alloc, "/hooks/{d}", .{h.id})});
    return 0;
}

fn deliveryOrigin(url: []const u8) !std.Uri {
    var uri = try std.Uri.parse(url);
    if (uri.port == null) {
        if (std.mem.eql(u8, uri.scheme, "https")) uri.port = 443;
        if (std.mem.eql(u8, uri.scheme, "http")) uri.port = 80;
    }
    return uri;
}

fn edit(ctx: *Ctx, args: *const cli.Args) !u8 {
    if (args.has("enable") and args.has("disable")) return ctx.fail("choose one of --enable and --disable", .{});
    for ([_][]const u8{ "events", "branch-filter", "authorization", "config", "url", "enable", "disable" }) |f| {
        if (args.has(f)) break;
    } else return ctx.fail("nothing to change; see `smith webhook edit --help`", .{});
    const chosen = try events(ctx, args);
    const moved = if (args.get("url")) |u| try address(ctx, u) else null;
    var s = try owner.resolve(ctx, args);
    const at = try path(ctx, s, args);
    const now = try api.decode(Hook, ctx, try s.client.getValue(at));
    var config: json.ObjectMap = if (now.config == .object) now.config.object else .empty;
    try addSettings(ctx, args, &config);
    if (moved) |u| {
        if (now.authorization_header.len > 0 and !args.has("authorization")) {
            const previous = deliveryOrigin(now.setting("url")) catch return ctx.fail("cannot verify the previous webhook URL", .{});
            if (!api.Client.sameHost(previous, try deliveryOrigin(u))) return ctx.fail("supply --authorization when changing the origin of an authenticated webhook", .{});
        }
        try config.put(ctx.alloc, "url", .{ .string = u });
    }
    if (now.authorization_header.len > 0 and args.has("authorization") and args.get("authorization").?.len == 0) return ctx.fail("Forgejo's API cannot take an authorization header away; create the webhook again without one", .{});
    // Left out, the API would reset the events and the branch filter.
    try s.client.sendNoContent(.PATCH, at, Change{
        .config = if (moved != null or args.has("config")) .{ .object = config } else null,
        .events = chosen orelse try webhook.sendable(ctx.alloc, now.events),
        .branch_filter = args.get("branch-filter") orelse now.branch_filter,
        .active = if (args.has("enable")) true else if (args.has("disable")) false else null,
        .authorization_header = args.get("authorization"),
    });
    try ctx.err.print("✓ Updated webhook {d} in {s}\n", .{ now.id, s.label });
    return 0;
}

fn delete(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    const at = try path(ctx, s, args);
    const h = try api.decode(Hook, ctx, try s.client.getValue(at));
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete {s} from {s}?", .{ try h.label(ctx), s.label }), args.has("yes"))) return 1;
    _ = try s.client.call(.DELETE, at, .{});
    try ctx.err.print("✓ Deleted {s} from {s}\n", .{ try h.label(ctx), s.label });
    return 0;
}

fn trial(ctx: *Ctx, args: *const cli.Args) !u8 {
    var s = try owner.resolve(ctx, args);
    _ = try s.client.call(.POST, try std.fmt.allocPrint(ctx.alloc, "{s}/tests", .{try path(ctx, s, args)}), .{});
    try ctx.err.print("✓ Sent a test push event to webhook {s} in {s}\n", .{ args.arg(0).?, s.label });
    return 0;
}
