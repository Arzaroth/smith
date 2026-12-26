//! `user`: people on a host, whom you follow or block, and your own profile.
const std = @import("std");
const json = std.json;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const term = @import("../term.zig");
const types = @import("../types.zig");
const common = @import("common.zig");
const client = @import("search.zig").client;

const hostname_flag: cli.Flag = .{ .long = "hostname", .value = "string", .help = "The Forgejo host (default: the default host)" };
const list_flags: []const cli.Flag = &.{ cli.limit_flag, cli.json_flag, hostname_flag };

pub const command: cli.Command = .{
    .name = "user",
    .summary = "Look up users, follow or block them, and edit your profile.",
    .subs = &.{
        .{ .name = "view", .summary = "Show a profile, yours by default.", .usage = "[<user>]", .max_args = 1, .flags = &.{ cli.web_flag, cli.json_flag, hostname_flag }, .run = view },
        .{ .name = "search", .pages = true, .summary = "Search users by name.", .usage = "<query>...", .min_args = 1, .max_args = 64, .flags = list_flags, .run = search },
        .{ .name = "activity", .pages = true, .summary = "List what a user did lately, you by default.", .usage = "[<user>]", .max_args = 1, .flags = list_flags, .run = activity },
        .{ .name = "starred", .pages = true, .summary = "List the repositories a user starred, you by default.", .usage = "[<user>]", .max_args = 1, .flags = list_flags, .run = starred },
        .{ .name = "followers", .pages = true, .summary = "List who follows a user, you by default.", .usage = "[<user>]", .max_args = 1, .flags = list_flags, .run = followers },
        .{ .name = "following", .pages = true, .summary = "List whom a user follows, you by default.", .usage = "[<user>]", .max_args = 1, .flags = list_flags, .run = following },
        .{ .name = "follow", .summary = "Follow a user.", .usage = "<user>", .min_args = 1, .max_args = 1, .flags = &.{hostname_flag}, .run = follow },
        .{ .name = "unfollow", .summary = "Stop following a user.", .usage = "<user>", .min_args = 1, .max_args = 1, .flags = &.{hostname_flag}, .run = unfollow },
        .{ .name = "blocked", .pages = true, .summary = "List the users you blocked.", .flags = list_flags, .run = blocked },
        .{ .name = "block", .summary = "Block a user.", .usage = "<user>", .min_args = 1, .max_args = 1, .flags = &.{hostname_flag}, .run = block },
        .{ .name = "unblock", .summary = "Unblock a user.", .usage = "<user>", .min_args = 1, .max_args = 1, .flags = &.{hostname_flag}, .run = unblock },
        .{
            .name = "edit",
            .summary = "Edit your profile. An empty text clears it.",
            .flags = &.{
                .{ .long = "name", .short = 'n', .value = "string", .help = "Full name" },
                .{ .long = "bio", .short = 'b', .value = "string", .help = "Biography" },
                .{ .long = "pronouns", .value = "string", .help = "Pronouns" },
                .{ .long = "location", .short = 'l', .value = "string", .help = "Location" },
                .{ .long = "website", .short = 'w', .value = "url", .help = "Website" },
                .{ .long = "email-visibility", .value = "public|hidden", .help = "Whether others see your email address" },
                .{ .long = "activity-visibility", .value = "public|hidden", .help = "Whether others see your activity" },
                .{ .long = "add-email", .value = "address", .help = "Add email addresses to your account" },
                .{ .long = "remove-email", .value = "address", .help = "Remove email addresses from your account" },
                hostname_flag,
            },
            .run = edit,
        },
    },
};

/// `/user<rest>` for you, `/users/<name><rest>` for the user named.
fn of(ctx: *Ctx, args: *const cli.Args, comptime rest: []const u8) ![]const u8 {
    const name = args.arg(0) orelse return "/user" ++ rest;
    return std.fmt.allocPrint(ctx.alloc, "/users/{s}" ++ rest, .{try api.escape(ctx.alloc, name)});
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    const named = args.arg(0);
    if (args.has("web")) if (named) |name| {
        try ctx.openBrowser(try webUrl(ctx, c, name));
        return 0;
    };
    const v = try c.getValue(try of(ctx, args, ""));
    if (args.has("json")) {
        try api.printJson(ctx, v);
        return 0;
    }
    const Profile = struct { login: []const u8, full_name: []const u8 = "", description: []const u8 = "", pronouns: []const u8 = "", location: []const u8 = "", website: []const u8 = "", email: []const u8 = "", followers_count: i64 = 0, following_count: i64 = 0, created: ?[]const u8 = null };
    const p = try api.decode(Profile, ctx, v);
    if (args.has("web")) {
        try ctx.openBrowser(try webUrl(ctx, c, p.login));
        return 0;
    }
    const w = ctx.out;
    try term.paint(ctx, w, .bold, p.login);
    if (p.full_name.len > 0) try w.print(" ({s})", .{try term.clean(ctx.alloc, p.full_name, false)});
    if (p.pronouns.len > 0) try w.print(" · {s}", .{try term.clean(ctx.alloc, p.pronouns, false)});
    try w.writeByte('\n');
    const bio = std.mem.trim(u8, p.description, " \r\n\t");
    if (bio.len > 0) try w.print("\n{s}\n\n", .{try term.clean(ctx.alloc, bio, true)});
    try w.print("{d} followers · {d} following\n", .{ p.followers_count, p.following_count });
    inline for (.{ .{ "Location:", p.location }, .{ "Website: ", p.website }, .{ "Email:   ", p.email } }) |line| {
        if (line[1].len > 0) try w.print("{s} {s}\n", .{ line[0], try term.clean(ctx.alloc, line[1], false) });
    }
    try w.print("Joined:   {s}\n", .{try term.when(ctx, p.created)});
    try term.paint(ctx, w, .dim, try webUrl(ctx, c, p.login));
    try w.writeByte('\n');
    return 0;
}

fn webUrl(ctx: *Ctx, c: api.Client, name: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ try c.host.webBase(ctx.alloc), try api.escape(ctx.alloc, name) });
}

fn writeUsers(ctx: *Ctx, args: *const cli.Args, values: []const json.Value, comptime none: []const u8) !u8 {
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.writeAll(none ++ "\n");
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(types.User, ctx, values)) |u| try table.add(ctx.alloc, &.{
        .{ .text = u.login, .color = .bold },
        .{ .text = u.full_name orelse "" },
    });
    try table.write(ctx);
    return 0;
}

fn search(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    const path = try common.query(ctx, "/users/search", &.{.{ "q", try std.mem.join(ctx.alloc, " ", args.positionals) }});
    return writeUsers(ctx, args, try c.listValues(path, try args.int("limit", 30), "data"), "No users matched");
}

fn followers(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    return writeUsers(ctx, args, try c.listValues(try of(ctx, args, "/followers"), try args.int("limit", 30), null), "No followers");
}

fn following(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    return writeUsers(ctx, args, try c.listValues(try of(ctx, args, "/following"), try args.int("limit", 30), null), "Not following anyone");
}

/// The API lists only the ids of blocked users; the search finds each one.
fn blocked(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    const Block = struct { block_id: i64 };
    var users: std.ArrayList(json.Value) = .empty;
    for (try api.decodeAll(Block, ctx, try c.listValues("/user/list_blocked", try args.int("limit", 30), null))) |b| {
        const found = try c.listValues(try std.fmt.allocPrint(ctx.alloc, "/users/search?uid={d}", .{b.block_id}), 1, "data");
        if (found.len > 0) try users.append(ctx.alloc, found[0]) else try ctx.err.print("! user {d} is blocked but no longer found\n", .{b.block_id});
    }
    return writeUsers(ctx, args, users.items, "No blocked users");
}

fn toward(ctx: *Ctx, args: *const cli.Args, method: api.Client.Method, comptime where: []const u8, comptime done: []const u8) !u8 {
    var c = try client(ctx, args);
    const name = args.arg(0).?;
    _ = try c.call(method, try std.fmt.allocPrint(ctx.alloc, "/user/" ++ where ++ "/{s}", .{try api.escape(ctx.alloc, name)}), .{});
    try ctx.err.print("✓ " ++ done ++ " {s}\n", .{name});
    return 0;
}

fn follow(ctx: *Ctx, args: *const cli.Args) !u8 {
    return toward(ctx, args, .PUT, "following", "Following");
}

fn unfollow(ctx: *Ctx, args: *const cli.Args) !u8 {
    return toward(ctx, args, .DELETE, "following", "No longer following");
}

fn block(ctx: *Ctx, args: *const cli.Args) !u8 {
    return toward(ctx, args, .PUT, "block", "Blocked");
}

fn unblock(ctx: *Ctx, args: *const cli.Args) !u8 {
    return toward(ctx, args, .PUT, "unblock", "Unblocked");
}

fn starred(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    const values = try c.listValues(try of(ctx, args, "/starred"), try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.writeAll("No starred repositories\n");
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(types.Repository, ctx, values)) |r| try table.add(ctx.alloc, &.{
        .{ .text = r.full_name, .color = .bold },
        .{ .text = try term.fit(ctx, r.description orelse "", 50) },
        .{ .text = try term.when(ctx, r.updated_at), .color = .dim },
    });
    try table.write(ctx);
    return 0;
}

const Activity = struct {
    op_type: []const u8 = "",
    act_user: ?types.User = null,
    repo: ?struct { full_name: []const u8 = "" } = null,
    ref_name: []const u8 = "",
    content: []const u8 = "",
    created: ?[]const u8 = null,
};

/// `comment_issue` on issue 5 of a repository as `a/b#5`, a push as `a/b main`.
fn target(ctx: *Ctx, a: Activity) ![]const u8 {
    const repo = if (a.repo) |r| r.full_name else "";
    if (std.mem.endsWith(u8, a.op_type, "_issue") or std.mem.endsWith(u8, a.op_type, "_pull_request") or std.mem.eql(u8, a.op_type, "comment_pull"))
        return std.fmt.allocPrint(ctx.alloc, "{s}#{s}", .{ repo, try @import("../shim/fj_parts.zig").number(ctx, a.content) });
    const ref = std.mem.cutPrefix(u8, a.ref_name, "refs/heads/") orelse std.mem.cutPrefix(u8, a.ref_name, "refs/tags/") orelse a.ref_name;
    return if (ref.len == 0) repo else std.fmt.allocPrint(ctx.alloc, "{s} {s}", .{ repo, ref });
}

fn activity(ctx: *Ctx, args: *const cli.Args) !u8 {
    var c = try client(ctx, args);
    const name = args.arg(0) orelse (try api.decode(types.User, ctx, try c.getValue("/user"))).login;
    const path = try std.fmt.allocPrint(ctx.alloc, "/users/{s}/activities/feeds?only-performed-by=true", .{try api.escape(ctx.alloc, name)});
    const values = try c.listValues(path, try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.writeAll("No activity\n");
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Activity, ctx, values)) |a| {
        const did = try ctx.alloc.dupe(u8, a.op_type);
        std.mem.replaceScalar(u8, did, '_', ' ');
        try table.add(ctx.alloc, &.{
            .{ .text = if (a.act_user) |u| u.login else name, .color = .bold },
            .{ .text = did },
            .{ .text = try target(ctx, a) },
            .{ .text = try term.when(ctx, a.created), .color = .dim },
        });
    }
    try table.write(ctx);
    return 0;
}

fn hidden(ctx: *Ctx, args: *const cli.Args, comptime flag: []const u8) !?bool {
    const word = args.get(flag) orelse return null;
    if (std.mem.eql(u8, word, "hidden")) return true;
    if (std.mem.eql(u8, word, "public")) return false;
    return ctx.fail("--" ++ flag ++ " must be public or hidden", .{});
}

fn edit(ctx: *Ctx, args: *const cli.Args) !u8 {
    const Settings = struct { full_name: ?[]const u8, description: ?[]const u8, pronouns: ?[]const u8, location: ?[]const u8, website: ?[]const u8, hide_email: ?bool, hide_activity: ?bool };
    const settings: Settings = .{
        .full_name = args.get("name"),
        .description = args.get("bio"),
        .pronouns = args.get("pronouns"),
        .location = args.get("location"),
        .website = args.get("website"),
        .hide_email = try hidden(ctx, args, "email-visibility"),
        .hide_activity = try hidden(ctx, args, "activity-visibility"),
    };
    const add = try args.all(ctx.alloc, "add-email");
    const remove = try args.all(ctx.alloc, "remove-email");
    const profile = inline for (comptime std.meta.fieldNames(Settings)) |f| {
        if (@field(settings, f) != null) break true;
    } else false;
    if (!profile and add.len == 0 and remove.len == 0) return ctx.fail("nothing to change; see `smith user edit --help`", .{});
    var c = try client(ctx, args);
    if (profile) _ = try c.sendValue(.PATCH, "/user/settings", settings);
    if (add.len > 0) _ = try c.sendValue(.POST, "/user/emails", .{ .emails = add });
    if (remove.len > 0) try c.sendNoContent(.DELETE, "/user/emails", .{ .emails = remove });
    try ctx.err.writeAll("✓ Updated your profile\n");
    return 0;
}
