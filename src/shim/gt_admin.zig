//! gt's server administration.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const accounts = @import("gt_accounts.zig");
const common = @import("gt_common.zig");
const keys = @import("gt_keys.zig");
const orgs = @import("gt_org.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const create_flags = [_][]const u8{ "admin", "email", "full-name", "must-change-password", "password", "password-file", "prohibit-login", "restricted", "visibility" };
const edit_flags = create_flags ++ [_][]const u8{ "active", "allow-create-organization", "allow-git-hook", "allow-import-local", "description", "location", "max-repo-creation", "website" };

pub const answers = [_]Tool.Answer{
    .{ .path = "admin user list", .takes = &(common.page_flags ++ [_][]const u8{"query"}), .run = userList },
    .{ .path = "admin user view", .takes = &accounts.item_flags, .run = userView },
    .{ .path = "admin user create", .takes = &(accounts.item_flags ++ create_flags ++ [_][]const u8{"username"}), .run = userCreate },
    .{ .path = "admin user edit", .takes = &(accounts.item_flags ++ edit_flags), .run = userEdit },
    .{ .path = "admin user rename", .takes = &accounts.item_flags, .run = userRename },
    .{ .path = "admin user delete", .takes = &(accounts.delete_flags ++ [_][]const u8{"purge"}), .run = userDelete },
    .{ .path = "admin user key create", .takes = &(accounts.item_flags ++ [_][]const u8{"title"}), .run = keyCreate },
    .{ .path = "admin user key delete", .takes = &accounts.delete_flags, .run = keyDelete },
    .{ .path = "admin org list", .takes = &common.page_flags, .run = orgList },
    .{ .path = "admin org create", .takes = &(accounts.item_flags ++ orgs.org_fields ++ [_][]const u8{"owner"}), .run = orgCreate },
    .{ .path = "admin cron list", .takes = &common.page_flags, .run = cronList },
    .{ .path = "admin cron run", .takes = &accounts.login_flags, .run = cronRun },
    .{ .path = "admin email list", .takes = &(common.page_flags ++ [_][]const u8{"query"}), .run = emailList },
};

pub const refusals = [_]Tool.Refusal{};

const user_fields = shape.sorted(&.{
    .{ .name = "active", .as = .boolean },
    .{ .name = "admin", .from = "is_admin", .as = .boolean },
    .{ .name = "created_at", .from = "created", .as = .time },
    .{ .name = "description" },
    .{ .name = "email" },
    .{ .name = "full_name" },
    .{ .name = "id", .as = .int },
    .{ .name = "location" },
    .{ .name = "prohibit_login", .as = .boolean },
    .{ .name = "restricted", .as = .boolean },
    .{ .name = "url", .from = "html_url" },
    .{ .name = "username", .from = "login" },
    .{ .name = "visibility" },
    .{ .name = "website" },
});

const cron_fields = shape.sorted(&.{
    .{ .name = "exec_times", .as = .int },
    .{ .name = "name" },
    .{ .name = "next", .as = .time },
    .{ .name = "prev", .as = .time },
    .{ .name = "schedule" },
});

const email_fields = shape.sorted(&.{
    .{ .name = "email" },
    .{ .name = "primary", .as = .boolean },
    .{ .name = "user_id", .as = .int },
    .{ .name = "username" },
    .{ .name = "verified", .as = .boolean },
});

const UserFilter = struct {
    text: []const u8,

    pub fn keep(f: UserFilter, user: json.Value) !bool {
        for ([_][]const u8{ "login", "full_name", "email" }) |field| if (std.ascii.findIgnoreCase(shape.text(user, field), f.text) != null) return true;
        return false;
    }
};

const Named = struct {
    name: []const u8,

    pub fn keep(f: Named, user: json.Value) !bool {
        return std.ascii.eqlIgnoreCase(shape.text(user, "login"), f.name);
    }
};

/// Among all accounts: `/users` leaves out what only admins may see.
fn find(ctx: *Ctx, client: *api.Client, name: []const u8) !json.Value {
    const found = try client.listMatching("/admin/users", 1, null, Named{ .name = name });
    return if (found.len > 0) found[0] else ctx.fail("there is no user {s}", .{name});
}

fn userPath(ctx: *Ctx, name: []const u8, comptime suffix: []const u8, args: anytype) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "/admin/users/{s}" ++ suffix, .{try api.escape(ctx.alloc, name)} ++ args);
}

fn username(ctx: *Ctx, name: []const u8) ![]const u8 {
    if (name.len > 0 and std.mem.indexOfAny(u8, name, "/\\ \t\r\n") == null) return name;
    return common.usage(ctx, "invalid username \"{s}\"", .{name});
}

/// One plain address: no display name, no list.
fn address(ctx: *Ctx, email: []const u8) ![]const u8 {
    const at = std.mem.lastIndexOfScalar(u8, email, '@') orelse 0;
    if (at > 0 and at + 1 < email.len and std.mem.indexOfAny(u8, email, " \t\r\n<>,;\"") == null and std.mem.count(u8, email, "@") == 1) return email;
    return common.usage(ctx, "\"{s}\" is not an email address", .{email});
}

fn given(inv: *const Invocation, name: []const u8) ?bool {
    return if (inv.given(name)) inv.on(name) else null;
}

fn password(ctx: *Ctx, inv: *const Invocation, user: []const u8) ![]const u8 {
    const passed = try common.secret(ctx, inv, "password", "password-file") orelse "";
    if (passed.len > 0) return passed;
    if (inv.given("password-file")) return common.usage(ctx, "the password cannot be empty", .{});
    if (!ctx.interactive()) return common.usage(ctx, "the password is missing: pass --password-file or --password", .{});
    const typed = try ctx.promptSecret(try std.fmt.allocPrint(ctx.alloc, "Password for {s}: ", .{user}));
    if (typed.len == 0) return common.usage(ctx, "the password cannot be empty", .{});
    if (!std.mem.eql(u8, typed, try ctx.promptSecret("The same password again: "))) return common.usage(ctx, "the passwords differ", .{});
    return typed;
}

const Edit = struct {
    source_id: i64,
    login_name: []const u8,
    email: ?[]const u8 = null,
    full_name: ?[]const u8 = null,
    password: ?[]const u8 = null,
    description: ?[]const u8 = null,
    must_change_password: ?bool = null,
    website: ?[]const u8 = null,
    location: ?[]const u8 = null,
    active: ?bool = null,
    admin: ?bool = null,
    allow_git_hook: ?bool = null,
    allow_import_local: ?bool = null,
    max_repo_creation: ?i64 = null,
    prohibit_login: ?bool = null,
    allow_create_organization: ?bool = null,
    restricted: ?bool = null,
    visibility: ?[]const u8 = null,

    /// The API replaces how an account signs in along with the rest, so an
    /// edit repeats it.
    fn send(edit: Edit, ctx: *Ctx, client: *api.Client, user: json.Value, name: []const u8) !void {
        var body = edit;
        if (ctx.dry_run == null or edit.login_name.len == 0) {
            const source = shape.at(user, "source_id");
            const login = shape.at(user, "login_name");
            if (source != .integer or source.integer < 0 or login != .string) return ctx.fail("cannot preserve the sign-in settings for {s}", .{name});
            body.source_id = source.integer;
            body.login_name = login.string;
        }
        try client.sendNoContent(.PATCH, try userPath(ctx, name, "", .{}), body);
    }
};

fn userList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    const users = if (accounts.filled(inv, "query")) |q| try p.fetch(&client, "/admin/users", UserFilter{ .text = q }) else try p.fetch(&client, "/admin/users", null);
    return p.list(users, user_fields, &.{ "id", "username", "full_name", "email", "admin", "active", "created_at" });
}

fn userView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try username(ctx, inv.arg(0).?);
    var client = try target.server(ctx, inv);
    return p.one(try find(ctx, &client, name), user_fields);
}

fn userCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.arg(0) != null and inv.given("username")) return common.usage(ctx, "name the user once: as an argument or with --username", .{});
    const name = try username(ctx, try accounts.required(ctx, inv.arg(0) orelse inv.get("username"), "a username", "Username"));
    const email = try address(ctx, try accounts.required(ctx, inv.get("email"), "--email", "Email address"));
    const visibility: ?[]const u8 = if (inv.given("visibility")) try orgs.visibility(ctx, inv) else null;
    const secret = try password(ctx, inv, name);
    const edit: Edit = .{
        .source_id = 0,
        .login_name = name,
        .admin = given(inv, "admin"),
        .restricted = given(inv, "restricted"),
        .prohibit_login = given(inv, "prohibit-login"),
    };
    var client = try target.server(ctx, inv);
    var user = try client.sendValue(.POST, "/admin/users", .{
        .source_id = 0,
        .login_name = name,
        .username = name,
        .full_name = accounts.filled(inv, "full-name"),
        .email = email,
        .password = secret,
        .must_change_password = given(inv, "must-change-password") orelse true,
        .send_notify = false,
        .visibility = visibility,
    });
    if (edit.admin != null or edit.restricted != null or edit.prohibit_login != null) {
        errdefer ctx.err.print("user {s} was created, but not all that was asked for was applied\n", .{name}) catch {};
        try edit.send(ctx, &client, user, name);
        user = if (ctx.dry_run != null) user else try find(ctx, &client, name);
    }
    try common.done(ctx, inv, "Created user {s}", .{name});
    return accounts.created(&p, user, user_fields, shape.text(user, "html_url"));
}

fn userEdit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try username(ctx, inv.arg(0).?);
    for (edit_flags) |f| {
        if (inv.given(f)) break;
    } else return common.usage(ctx, "nothing to edit: pass a flag for what should change", .{});
    const repos: ?i64 = if (inv.get("max-repo-creation")) |n| std.fmt.parseInt(i64, n, 10) catch -2 else null;
    if (repos) |n| if (n < -1) return common.usage(ctx, "--max-repo-creation takes a number, or -1 for the server's own limit", .{});
    const edit: Edit = .{
        .source_id = 0,
        .login_name = "",
        .email = if (inv.get("email")) |e| try address(ctx, e) else null,
        .full_name = inv.get("full-name"),
        .description = inv.get("description"),
        .website = inv.get("website"),
        .location = inv.get("location"),
        .visibility = if (inv.given("visibility")) try orgs.visibility(ctx, inv) else null,
        .password = if (inv.given("password") or inv.given("password-file")) try password(ctx, inv, name) else null,
        .must_change_password = given(inv, "must-change-password"),
        .active = given(inv, "active"),
        .admin = given(inv, "admin"),
        .restricted = given(inv, "restricted"),
        .prohibit_login = given(inv, "prohibit-login"),
        .allow_git_hook = given(inv, "allow-git-hook"),
        .allow_import_local = given(inv, "allow-import-local"),
        .allow_create_organization = given(inv, "allow-create-organization"),
        .max_repo_creation = repos,
    };
    var client = try target.server(ctx, inv);
    try edit.send(ctx, &client, try find(ctx, &client, name), name);
    const user = try find(ctx, &client, name);
    try common.done(ctx, inv, "Edited user {s}", .{shape.text(user, "login")});
    return accounts.changed(&p, user, user_fields);
}

fn userRename(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const old = try username(ctx, inv.arg(0).?);
    const new = try username(ctx, inv.arg(1).?);
    var client = try target.server(ctx, inv);
    try client.sendNoContent(.POST, try userPath(ctx, old, "/rename", .{}), .{ .new_username = new });
    try common.done(ctx, inv, "Renamed user {s} to {s}", .{ old, new });
    if (p.out == null or ctx.dry_run != null) return 0;
    return p.one(try find(ctx, &client, new), user_fields);
}

fn userDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const asked = try username(ctx, inv.arg(0).?);
    var client = try target.server(ctx, inv);
    const name = shape.text(try find(ctx, &client, asked), "login");
    const purge = inv.on("purge");
    if (purge) {
        try accounts.confirmTyped(ctx, inv, name, "Delete user {s} with their repositories, packages and the organizations only they own?", .{name});
    } else try common.confirm(ctx, inv, "Delete user {s}?", .{name});
    _ = try client.call(.DELETE, if (purge) try userPath(ctx, name, "?purge=true", .{}) else try userPath(ctx, name, "", .{}), .{});
    try common.done(ctx, inv, "Deleted user {s}", .{name});
    return 0;
}

fn keyCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{ "username", "file" });
    const name = try username(ctx, inv.arg(0).?);
    const key = try keys.PublicKey.read(ctx, inv, 1, "");
    var client = try target.server(ctx, inv);
    return keys.addKey(&p, inv, &client, try userPath(ctx, name, "/keys", .{}), key.title, key.key);
}

fn keyDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const name = try username(ctx, inv.arg(0).?);
    const id = try accounts.number(ctx, inv.arg(1).?);
    var client = try target.server(ctx, inv);
    try common.confirm(ctx, inv, "Delete SSH key {d} of user {s}?", .{ id, name });
    _ = try client.call(.DELETE, try userPath(ctx, name, "/keys/{d}", .{id}), .{});
    try common.done(ctx, inv, "Deleted SSH key {d} of user {s}", .{ id, name });
    return 0;
}

fn orgList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/admin/orgs", null), shapes.organization_fields, &.{ "name", "full_name", "visibility", "description" });
}

fn orgCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"organization name"});
    const owner = try username(ctx, try accounts.required(ctx, inv.get("owner"), "--owner", "Owner"));
    const org = try orgs.NewOrg.init(ctx, inv, std.mem.trim(u8, inv.arg(0).?, " \t\r\n"));
    var client = try target.server(ctx, inv);
    return org.create(ctx, inv, &client, &p, try userPath(ctx, owner, "/orgs", .{}), true);
}

fn cronList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/admin/cron", null), cron_fields, &.{ "name", "schedule", "next", "prev", "exec_times" });
}

fn cronRun(ctx: *Ctx, inv: *const Invocation) !u8 {
    try accounts.named(ctx, inv, &.{"task name"});
    const task = inv.arg(0).?;
    var client = try target.server(ctx, inv);
    _ = try client.call(.POST, try std.fmt.allocPrint(ctx.alloc, "/admin/cron/{s}", .{try api.escape(ctx.alloc, task)}), .{});
    try common.done(ctx, inv, "Started task {s}", .{task});
    return 0;
}

fn emailList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    var q = try common.Query.init(ctx, "/admin/emails", .{});
    if (accounts.filled(inv, "query")) |text| {
        q = try .init(ctx, "/admin/emails/search", .{});
        try q.add("q", text);
    }
    return p.list(try p.fetch(&client, q.path.items, null), email_fields, &.{ "email", "username", "primary", "verified" });
}
