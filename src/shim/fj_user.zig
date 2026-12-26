//! fj's users: profiles, following, blocking, and one's own settings and keys.
const std = @import("std");
const json = std.json;
const Io = std.Io;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const platform = @import("../platform.zig");
const term = @import("../term.zig");
const common = @import("fj_common.zig");
const parts = @import("fj_parts.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const at = [_][]const u8{ "host", "remote" };

pub const answers = [_]Tool.Answer{
    .{ .path = "user search", .takes = &(at ++ .{"page"}), .run = search },
    .{ .path = "user view", .takes = &at, .run = view },
    .{ .path = "user browse", .takes = &at, .run = browse },
    .{ .path = "user follow", .takes = &at, .run = follow },
    .{ .path = "user unfollow", .takes = &at, .run = unfollow },
    .{ .path = "user following", .takes = &at, .run = following },
    .{ .path = "user followers", .takes = &at, .run = followers },
    .{ .path = "user block", .takes = &at, .run = block },
    .{ .path = "user unblock", .takes = &at, .run = unblock },
    .{ .path = "user repos", .takes = &(at ++ .{ "starred", "sort", "page" }), .run = repos },
    .{ .path = "user orgs", .takes = &at, .run = orgs },
    .{ .path = "user activity", .takes = &at, .run = activity },
    .{ .path = "user edit bio", .takes = &at, .run = editBio },
    .{ .path = "user edit name", .takes = &(at ++ .{"unset"}), .run = editName },
    .{ .path = "user edit pronouns", .takes = &(at ++ .{"unset"}), .run = editPronouns },
    .{ .path = "user edit location", .takes = &(at ++ .{"unset"}), .run = editLocation },
    .{ .path = "user edit website", .takes = &(at ++ .{"unset"}), .run = editWebsite },
    .{ .path = "user edit activity", .takes = &(at ++ .{"visibility"}), .run = editActivity },
    .{ .path = "user edit email", .takes = &(at ++ .{ "visibility", "add", "rm" }), .run = editEmail },
    .{ .path = "user key list", .takes = &(at ++ .{"verbose"}), .run = keyList },
    .{ .path = "user key view", .takes = &at, .run = keyView },
    .{ .path = "user key delete", .takes = &at, .run = keyDelete },
    .{ .path = "user key upload", .takes = &(at ++ .{ "title", "force", "read-only" }), .run = keyUpload },
    .{ .path = "user gpg list", .takes = &(at ++ .{"verbose"}), .run = gpgList },
    .{ .path = "user gpg view", .takes = &at, .run = gpgView },
    .{ .path = "user gpg delete", .takes = &(at ++ .{"force"}), .run = gpgDelete },
    .{ .path = "user gpg upload", .takes = &(at ++ .{"no-verify"}), .run = gpgUpload },
    .{ .path = "user gpg verify", .takes = &at, .run = gpgVerify },
};

pub const refusals = [_]Tool.Refusal{};

/// The server sends one page of its own size; fj cuts that into twenties.
fn search(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try parts.page(ctx, inv);
    var client = try common.server(ctx, inv);
    const answer = try client.getValue(try parts.path(ctx, "/users/search?q={s}", .{inv.arg(0).?}));
    const w = ctx.out;
    if (page == 0) try w.writeAll("There is no page 0\n");
    if (!shape.on(answer, "ok")) {
        try w.writeAll("Search failed\n");
        return 0;
    }
    const users = shape.elements(answer, "data");
    if (users.len == 0) {
        try w.writeAll("No users matched that query\n\n");
        return 0;
    }
    const total = parts.pages(users.len, 20);
    if (page == 0 or page > total) {
        if (total == 1) try w.writeAll("There is only 1 page\n") else try w.print("There are only {d} pages\n", .{total});
        return 0;
    }
    const first = (page - 1) * 20;
    for (users[first..@min(first + 20, users.len)]) |u| try w.print("- {s}\n", .{try render.line(ctx, u, "login")});
    try parts.footer(ctx, first, @min(users.len - first, 20), users.len, page, 20);
    return 0;
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const user = try client.getValue(if (inv.arg(0)) |name| try parts.path(ctx, "/users/{s}", .{name}) else "/user");
    const w = ctx.out;
    const pronouns = try render.line(ctx, user, "pronouns");
    const followed_by = shape.int(user, "followers_count");
    const website = try render.line(ctx, user, "website");
    const email = try render.line(ctx, user, "email");
    try w.print("{s} {s}{s}\n", .{ try render.line(ctx, user, "login"), if (pronouns.len > 0) " \u{2014} " else "", pronouns });
    try w.print("{d} follower{s} \u{2014} {d} following\n", .{ followed_by, if (followed_by == 1) "" else "s", shape.int(user, "following_count") });
    try w.print("{s}{s}{s}\n", .{ website, if (website.len > 0 and email.len > 0) " \u{2014} " else "", email });
    const bio = shape.text(user, "description");
    if (bio.len > 0) {
        try w.writeByte('\n');
        try render.quote(ctx, bio);
        try w.writeAll("\n\n");
    }
    try w.print("Joined on {s}\n", .{try parts.date(ctx, shape.text(user, "created"))});
    return 0;
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const name = inv.arg(0) orelse try parts.me(ctx, &client);
    try ctx.openBrowser(try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ try client.host.webBase(ctx.alloc), try api.escape(ctx.alloc, name) }));
    return 0;
}

fn toward(ctx: *Ctx, inv: *const Invocation, method: api.Client.Method, comptime where: []const u8, comptime done: []const u8) !u8 {
    var client = try common.server(ctx, inv);
    _ = try client.call(method, try parts.path(ctx, "/user/" ++ where ++ "/{s}", .{inv.arg(0).?}), .{});
    try ctx.out.print(done ++ " {s}\n", .{inv.arg(0).?});
    return 0;
}

fn follow(ctx: *Ctx, inv: *const Invocation) !u8 {
    return toward(ctx, inv, .PUT, "following", "Followed");
}

fn unfollow(ctx: *Ctx, inv: *const Invocation) !u8 {
    return toward(ctx, inv, .DELETE, "following", "Unfollowed");
}

fn block(ctx: *Ctx, inv: *const Invocation) !u8 {
    return toward(ctx, inv, .PUT, "block", "Blocked");
}

fn unblock(ctx: *Ctx, inv: *const Invocation) !u8 {
    return toward(ctx, inv, .PUT, "unblock", "Unblocked");
}

fn logins(ctx: *Ctx, users: []const json.Value) !void {
    for (users) |u| try ctx.out.print("- {s}\n", .{try render.line(ctx, u, "login")});
}

/// fj 0.7.0 crashes on another user's list; this one prints what it meant to.
fn following(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const users = try client.listValues(if (inv.arg(0)) |name| try parts.path(ctx, "/users/{s}/following", .{name}) else "/user/following", std.math.maxInt(u32), null);
    if (inv.arg(0)) |name| {
        try ctx.out.print("{s} {s}\n", .{ name, if (users.len == 0) "isn't following anyone" else "is following:" });
    } else try ctx.out.writeAll(if (users.len == 0) "You aren't following anyone\n" else "You are following:\n");
    try logins(ctx, users);
    return 0;
}

fn followers(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const users = try client.listValues(if (inv.arg(0)) |name| try parts.path(ctx, "/users/{s}/followers", .{name}) else "/user/followers", std.math.maxInt(u32), null);
    if (inv.arg(0)) |name| {
        try ctx.out.print("{s} {s}\n", .{ name, if (users.len == 0) "has no followers" else "is followed by:" });
    } else try ctx.out.writeAll(if (users.len == 0) "You have no followers :(\n" else "You are followed by:\n");
    try logins(ctx, users);
    return 0;
}

const Sort = enum { name, modified, created, stars, forks };

fn before(sort: Sort, a: json.Value, b: json.Value) bool {
    return switch (sort) {
        .name => std.mem.lessThan(u8, shape.text(a, "full_name"), shape.text(b, "full_name")),
        .stars => shape.int(a, "stars_count") > shape.int(b, "stars_count"),
        .forks => shape.int(a, "forks_count") > shape.int(b, "forks_count"),
        .modified => seconds(a, "updated_at") > seconds(b, "updated_at"),
        .created => seconds(a, "created_at") > seconds(b, "created_at"),
    };
}

fn seconds(item: json.Value, key: []const u8) i64 {
    return term.parseTime(shape.text(item, key)) orelse 0;
}

fn repos(ctx: *Ctx, inv: *const Invocation) !u8 {
    const page = try parts.page(ctx, inv);
    if (page == 0) return common.usage(ctx, "--page must be positive", .{});
    const sort = try parts.choice(ctx, inv, Sort, "sort") orelse .name;
    const starred = inv.on("starred");
    var client = try common.server(ctx, inv);
    const owner = if (inv.arg(0)) |name| try parts.path(ctx, "/users/{s}", .{name}) else "/user";
    const found = try parts.list(&client, try std.fmt.allocPrint(ctx.alloc, "{s}/{s}?page={d}&limit=50", .{ owner, if (starred) "starred" else "repos", page }));
    if (found.items.len == 0) {
        if (inv.arg(0)) |name| {
            try ctx.out.print("{s} {s}\n", .{ name, if (starred) "has not starred any repos" else "does not own any repos" });
        } else try ctx.out.writeAll(if (starred) "You have not starred any repos\n" else "You do not own any repos\n");
        return 0;
    }
    const items = try ctx.alloc.dupe(json.Value, found.items);
    std.mem.sort(json.Value, items, sort, before);
    try parts.repositories(ctx, items);
    try parts.footer(ctx, @as(u64, page - 1) * 50, items.len, found.total, page, 50);
    return 0;
}

fn orgs(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const found = try client.listValues(if (inv.arg(0)) |name| try parts.path(ctx, "/users/{s}/orgs", .{name}) else "/user/orgs", std.math.maxInt(u32), null);
    if (found.len == 0) {
        // fj 0.7.0 prints the name of its message instead of the message.
        if (inv.arg(0)) |name| try ctx.out.print("{s} is not a member of any organizations\n", .{name}) else try ctx.out.writeAll("msg-user-orgs-none-self\n");
        return 0;
    }
    const items = try ctx.alloc.dupe(json.Value, found);
    std.mem.sort(json.Value, items, {}, struct {
        fn earlier(_: void, a: json.Value, b: json.Value) bool {
            return std.mem.lessThan(u8, shape.text(a, "name"), shape.text(b, "name"));
        }
    }.earlier);
    for (items) |o| {
        try ctx.out.print("- {s}", .{try render.line(ctx, o, "name")});
        const full = try render.line(ctx, o, "full_name");
        if (full.len > 0) try ctx.out.print(" - \"{s}\"", .{full});
        try ctx.out.writeByte('\n');
    }
    try ctx.out.print("{d} organization{s}\n", .{ items.len, if (items.len == 1) "" else "s" });
    return 0;
}

fn activity(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const name = inv.arg(0) orelse try parts.me(ctx, &client);
    try parts.activities(ctx, (try parts.list(&client, try parts.path(ctx, "/users/{s}/activities/feeds?only-performed-by=true", .{name}))).items);
    return 0;
}

fn save(ctx: *Ctx, inv: *const Invocation, settings: anytype) !u8 {
    var client = try common.server(ctx, inv);
    _ = try client.sendValue(.PATCH, "/user/settings", settings);
    return 0;
}

fn editBio(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.arg(0)) |text| return save(ctx, inv, .{ .description = text });
    if (!ctx.interactive() and ctx.editor == null and ctx.getenv("SMITH_EDITOR") == null and ctx.getenv("VISUAL") == null and ctx.getenv("EDITOR") == null)
        return ctx.fail("no editor to write the bio in: set EDITOR or give the text", .{});
    var client = try common.server(ctx, inv);
    const bio = try ctx.editText("fj.md", shape.text(try client.getValue("/user"), "description"));
    _ = try client.sendValue(.PATCH, "/user/settings", .{ .description = bio });
    return 0;
}

fn editText(ctx: *Ctx, inv: *const Invocation, comptime field: []const u8, comptime called: []const u8) !u8 {
    const unset = inv.on("unset");
    if (unset and inv.arg(0) != null) return common.usage(ctx, "give either a value or --unset", .{});
    const value = inv.arg(0) orelse "";
    if (!unset and value.len == 0) {
        try ctx.out.writeAll("Use --unset to remove your " ++ called ++ " from your profile\n");
        return 0;
    }
    var settings: json.ObjectMap = .empty;
    try settings.put(ctx.alloc, field, .{ .string = value });
    return save(ctx, inv, json.Value{ .object = settings });
}

fn editName(ctx: *Ctx, inv: *const Invocation) !u8 {
    return editText(ctx, inv, "full_name", "name");
}

fn editPronouns(ctx: *Ctx, inv: *const Invocation) !u8 {
    return editText(ctx, inv, "pronouns", "pronouns");
}

fn editLocation(ctx: *Ctx, inv: *const Invocation) !u8 {
    return editText(ctx, inv, "location", "location");
}

fn editWebsite(ctx: *Ctx, inv: *const Invocation) !u8 {
    return editText(ctx, inv, "website", "website");
}

const Visibility = enum { hidden, public };

fn editActivity(ctx: *Ctx, inv: *const Invocation) !u8 {
    const seen = (try parts.choice(ctx, inv, Visibility, "visibility")).?;
    return save(ctx, inv, .{ .hide_activity = seen == .hidden });
}

/// fj 0.7.0 hides or shows the activity here; this one does it to the email.
fn editEmail(ctx: *Ctx, inv: *const Invocation) !u8 {
    const seen = try parts.choice(ctx, inv, Visibility, "visibility");
    const add = try parts.all(ctx, inv, "add");
    const remove = try parts.all(ctx, inv, "rm");
    var client = try common.server(ctx, inv);
    if (seen) |s| _ = try client.sendValue(.PATCH, "/user/settings", .{ .hide_email = s == .hidden });
    if (add.len > 0) _ = try client.sendValue(.POST, "/user/emails", .{ .emails = add });
    if (remove.len > 0) try client.sendNoContent(.DELETE, "/user/emails", .{ .emails = remove });
    return 0;
}

/// Digits in the longest id, which the others are padded to.
fn idWidth(keys: []const json.Value) usize {
    var width: usize = 0;
    for (keys) |k| width = @max(width, std.fmt.count("{d}", .{shape.int(k, "id")}));
    return width;
}

fn padded(ctx: *Ctx, key: json.Value, width: usize) ![]const u8 {
    const text = try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(key, "id")});
    const out = try ctx.alloc.alloc(u8, @max(width, text.len));
    @memset(out, ' ');
    @memcpy(out[out.len - text.len ..], text);
    return out;
}

fn known(ctx: *Ctx, item: json.Value, key: []const u8) ![]const u8 {
    return if (shape.at(item, key) == .string) render.line(ctx, item, key) else "?";
}

fn keyList(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const keys = try client.listValues("/user/keys", std.math.maxInt(u32), null);
    try ctx.out.print("total keys: {d}\n", .{keys.len});
    const width = idWidth(keys);
    for (keys) |k| {
        if (inv.on("verbose")) {
            try ctx.out.print("\nKey {d}\n", .{shape.int(k, "id")});
            try showKey(ctx, k, "    ");
        } else try ctx.out.print("{s} {s} {s}\n", .{ try padded(ctx, k, width), try known(ctx, k, "title"), try known(ctx, k, "fingerprint") });
    }
    return 0;
}

fn showKey(ctx: *Ctx, key: json.Value, indent: []const u8) !void {
    const w = ctx.out;
    try w.print("{s}Title:       {s}\n", .{ indent, try known(ctx, key, "title") });
    try w.print("{s}Created At:  {s}\n", .{ indent, try parts.moment(ctx, shape.text(key, "created_at")) });
    try w.print("{s}Type:        {s}\n", .{ indent, try known(ctx, key, "key_type") });
    try w.print("{s}Fingerprint: {s}\n", .{ indent, try known(ctx, key, "fingerprint") });
    if (shape.at(key, "key") == .string) try w.print("\n{s}{s}\n", .{ indent, try term.clean(ctx.alloc, shape.text(key, "key"), true) });
}

fn numbered(ctx: *Ctx, comptime base: []const u8, n: i64) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, base ++ "/{d}", .{n});
}

fn keyView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try parts.id(ctx, inv);
    var client = try common.server(ctx, inv);
    try showKey(ctx, try client.getValue(try numbered(ctx, "/user/keys", id)), "");
    return 0;
}

fn keyDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try parts.id(ctx, inv);
    var client = try common.server(ctx, inv);
    _ = try client.call(.DELETE, try numbered(ctx, "/user/keys", id), .{});
    try ctx.out.print("successfully deleted key with ID {d}\n", .{id});
    return 0;
}

fn keyUpload(ctx: *Ctx, inv: *const Invocation) !u8 {
    const force = inv.on("force");
    const from = inv.arg(0) orelse try guessedKey(ctx);
    const piped = std.mem.eql(u8, from, "-");
    if (!force and !piped and !std.mem.endsWith(u8, from, ".pub")) return ctx.fail("'{s}' does not end in .pub: is it a private key? --force uploads it anyway", .{from});
    const text = if (piped) try ctx.readStdin() else Io.Dir.cwd().readFileAlloc(ctx.io, try inCwd(ctx, from), ctx.alloc, .limited(1 << 20)) catch |e| return ctx.fail("cannot read {s}: {t}", .{ from, e });
    const key = std.mem.trim(u8, text, " \t\r\n");
    if (!force and (!std.mem.startsWith(u8, key, "ssh-") or std.mem.indexOfScalar(u8, key, '\n') != null))
        return ctx.fail("'{s}' looks like a private key or is no key at all; --force uploads it anyway", .{from});
    const title = inv.get("title") orelse title: {
        const guess = key[if (std.mem.lastIndexOfScalar(u8, key, ' ')) |i| i + 1 else 0..];
        if (!try parts.agreed(ctx, "Guessed title: {s}\nDoes this look good? [Y/N]", .{try term.clean(ctx.alloc, guess, false)})) return ctx.fail("the title was not confirmed; give one with --title", .{});
        break :title guess;
    };
    var client = try common.server(ctx, inv);
    const added = try client.sendValue(.POST, "/user/keys", .{ .key = text, .read_only = inv.on("read-only"), .title = title });
    // fj 0.7.0 prints the name of its message instead of the message.
    try ctx.out.writeAll("msg-user-key-upload-success\n\n");
    try showKey(ctx, added, "");
    return 0;
}

fn inCwd(ctx: *Ctx, path: []const u8) ![]const u8 {
    return if (ctx.cwd) |dir| std.fs.path.resolve(ctx.alloc, &.{ dir, path }) else path;
}

/// The first public key in ~/.ssh, once confirmed.
fn guessedKey(ctx: *Ctx) ![]const u8 {
    const home = platform.home(ctx.env) orelse return ctx.fail("HOME is not set; name the key file", .{});
    const ssh = try std.fs.path.join(ctx.alloc, &.{ home, ".ssh" });
    var dir = Io.Dir.cwd().openDir(ctx.io, ssh, .{ .iterate = true }) catch |e| return ctx.fail("cannot read {s}: {t}", .{ ssh, e });
    defer dir.close(ctx.io);
    var entries = dir.iterate();
    while (try entries.next(ctx.io)) |entry| {
        if (entry.kind != .file or !std.mem.startsWith(u8, entry.name, "id_") or !std.mem.endsWith(u8, entry.name, ".pub")) continue;
        const path = try std.fs.path.join(ctx.alloc, &.{ ssh, entry.name });
        if (!try parts.agreed(ctx, "Guessed key file: {s}\nDoes this look good? [Y/N]", .{path})) return ctx.fail("the key file was not confirmed; name it", .{});
        return path;
    }
    return ctx.fail("no public key in {s}; name the key file", .{ssh});
}

fn gpgList(ctx: *Ctx, inv: *const Invocation) !u8 {
    var client = try common.server(ctx, inv);
    const keys = try client.listValues("/user/gpg_keys", std.math.maxInt(u32), null);
    try ctx.out.print("total keys: {d}\n", .{keys.len});
    const width = idWidth(keys);
    for (keys) |k| {
        if (inv.on("verbose")) {
            try ctx.out.print("Key {d}\n", .{shape.int(k, "id")});
            try showGpg(ctx, k, 4);
        } else try ctx.out.print("{s} {s}\n", .{ try padded(ctx, k, width), try known(ctx, k, "key_id") });
    }
    return 0;
}

fn showGpg(ctx: *Ctx, key: json.Value, depth: usize) !void {
    const w = ctx.out;
    const indent = try ctx.alloc.alloc(u8, depth);
    @memset(indent, ' ');
    try w.print("{s}Key ID:              {s}\n", .{ indent, try known(ctx, key, "key_id") });
    inline for (.{
        .{ "Can Sign:            ", "can_sign" },
        .{ "Can Encrypt Comms:   ", "can_encrypt_comms" },
        .{ "Can Encrypt Storage: ", "can_encrypt_storage" },
        .{ "Can Certify:         ", "can_certify" },
        .{ "Verified:            ", "verified" },
    }) |fact| try w.print("{s}" ++ fact[0] ++ "{}\n", .{ indent, shape.on(key, fact[1]) });
    for (shape.elements(key, "emails")) |e| {
        if (shape.at(e, "email") != .string) continue;
        try w.print("{s}{s} {s}\n", .{ indent, try render.line(ctx, e, "email"), if (shape.on(e, "verified")) "verified" else "not verified" });
    }
    if (shape.at(key, "public_key") == .string) try w.print("\n{s}{s}\n", .{ indent, try term.clean(ctx.alloc, shape.text(key, "public_key"), true) });
    for (shape.elements(key, "subkeys")) |sub| {
        try w.print("\n{s}Subkey {d}:\n", .{ indent, shape.int(key, "id") });
        try showGpg(ctx, sub, depth + 4);
    }
}

fn gpgView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try parts.id(ctx, inv);
    var client = try common.server(ctx, inv);
    try showGpg(ctx, try client.getValue(try numbered(ctx, "/user/gpg_keys", id)), 0);
    return 0;
}

fn gpgDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try parts.id(ctx, inv);
    var client = try common.server(ctx, inv);
    if (!inv.on("force") and !try parts.agreed(ctx, "Deleting a GPG key will cause all commits signed by that key to become unverified! Continue?", .{}))
        return ctx.fail("the key was kept", .{});
    _ = try client.call(.DELETE, try numbered(ctx, "/user/gpg_keys", id), .{});
    try ctx.out.print("Key with ID {d} deleted successfully.\n", .{id});
    return 0;
}

/// Runs gpg (`SMITH_GPG` names another program) and returns what it prints;
/// what it says on standard error goes to the user.
fn gpg(ctx: *Ctx, args: []const []const u8, input: ?[]const u8) ![]const u8 {
    try ctx.out.flush();
    try ctx.err.flush();
    const argv = try std.mem.concat(ctx.alloc, []const u8, &.{ &.{ctx.getenv("SMITH_GPG") orelse "gpg"}, args });
    var child = ctx.spawn(.{ .argv = argv, .environ_map = ctx.env, .stdin = if (input == null) .ignore else .pipe, .stdout = .pipe }) catch |e|
        return ctx.fail("cannot run gpg: {t}", .{e});
    defer child.kill(ctx.io);
    if (input) |text| {
        child.stdin.?.writeStreamingAll(ctx.io, text) catch {};
        child.stdin.?.close(ctx.io);
        child.stdin = null;
    }
    var buffer: [4096]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(ctx.io, &buffer);
    const out = try reader.interface.allocRemaining(ctx.alloc, .limited(1 << 24));
    const end = try child.wait(ctx.io);
    if (end != .exited) return ctx.fail("gpg was stopped", .{});
    if (end.exited != 0) return ctx.fail("gpg failed with status {d}", .{end.exited});
    return out;
}

fn signedToken(ctx: *Ctx, client: *api.Client, key: []const u8) ![]const u8 {
    try ctx.out.writeAll("Fetching verification token...\n");
    const token = (try client.call(.GET, "/user/gpg_key_token", .{ .accept = "text/plain" })).body;
    if (token.len != 64) return ctx.fail("invalid Forgejo verification challenge", .{});
    for (token) |c| if (!std.ascii.isHex(c) or std.ascii.isUpper(c)) return ctx.fail("invalid Forgejo verification challenge", .{});
    try ctx.out.print("Signing verification token with key '{s}'...\n", .{key});
    return gpg(ctx, &.{ "--armor", "--local-user", key, "--detach-sig" }, token);
}

fn gpgUpload(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = inv.arg(0).?;
    if (std.mem.startsWith(u8, name, "-")) return ctx.fail("invalid key \"{s}\"", .{name});
    var client = try common.server(ctx, inv);
    try ctx.out.writeAll("Exporting key...\n");
    const key = try gpg(ctx, &.{ "--export", "--armor", name }, null);
    if (key.len == 0) return ctx.fail("gpg has no key \"{s}\"", .{name});
    const signature = if (inv.on("no-verify")) null else try signedToken(ctx, &client, name);
    const added = try client.sendValue(.POST, "/user/gpg_keys", .{ .armored_public_key = key, .armored_signature = signature });
    try ctx.out.writeAll("Key successfully added!\n\n");
    try showGpg(ctx, added, 0);
    return 0;
}

/// fj 0.7.0 fails after the key was verified, over the server answering 200
/// and not 201; this one says it worked.
fn gpgVerify(ctx: *Ctx, inv: *const Invocation) !u8 {
    const id = try parts.id(ctx, inv);
    var client = try common.server(ctx, inv);
    const key = try client.getValue(try numbered(ctx, "/user/gpg_keys", id));
    const key_id = shape.text(key, "key_id");
    if (shape.int(key, "id") != id or (key_id.len != 16 and key_id.len != 40 and key_id.len != 64)) return ctx.fail("unexpected identifier for key {d}", .{id});
    for (key_id) |ch| if (!std.ascii.isHex(ch)) return ctx.fail("invalid identifier for key {d}", .{id});
    try ctx.out.writeAll("Verifying this key:\n");
    try showGpg(ctx, key, 0);
    const signature = try signedToken(ctx, &client, key_id);
    _ = try client.sendValue(.POST, "/user/gpg_key_verify", .{ .key_id = key_id, .armored_signature = signature });
    try ctx.out.writeAll("Verification successful!\n");
    return 0;
}
