const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const accounts = @import("gt_accounts.zig");
const git = @import("../git.zig");
const surface = @import("surface.zig");
const write = common.write_flags;
const destructive = common.repo_flags ++ accounts.delete_flags;
const fields = shapes.repository_fields;

pub const answers = [_]Tool.Answer{
    .{ .path = "repo activity", .takes = &(common.in_repo ++ [_][]const u8{"date"}), .run = activity },
    .{ .path = "repo gitignore list", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo gitignore view", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo license list", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo license view", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo deploy-key list", .takes = &common.in_repo, .run = deploy },
    .{ .path = "repo deploy-key add", .takes = &(write ++ [_][]const u8{ "allow-write", "title" }), .run = deploy },
    .{ .path = "repo deploy-key delete", .takes = &destructive, .run = deploy },
    .{ .path = "repo set-default", .takes = &(common.repo_flags ++ accounts.login_flags ++ [_][]const u8{ "unset", "view" }), .run = setDefault },
};

fn selected(ctx: *Ctx, inv: *const Invocation) !target.Place {
    if (inv.arg(0) != null and inv.given("repo")) return common.usage(ctx, "pass a repository argument or --repo, not both", .{});
    return target.repository(ctx, inv, inv.arg(0));
}

fn activity(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const date = try code.notBlank(ctx, inv, "date");
    if (date) |d| if (d.len != 10 or @import("../term.zig").parseTime(try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{d})) == null) return common.usage(ctx, "expected YYYY-MM-DD", .{});
    var t = try selected(ctx, inv);
    var q = try common.Query.init(ctx, "{s}", .{try t.repo.path(ctx.alloc, "/activities/feeds", .{})});
    try q.add("date", date);
    return p.list(try p.fetch(&t.client, q.path.items, null), @import("gt_user.zig").activity_fields, &.{ "created_at", "actor", "type", "content" });
}

const license_fields = shape.sorted(&.{ .{ .name = "body" }, .{ .name = "implementation" }, .{ .name = "key" }, .{ .name = "name" }, .{ .name = "url" } });
const ignore_fields = shape.sorted(&.{ .{ .name = "name" }, .{ .name = "source" } });

fn templates(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const license = std.mem.startsWith(u8, inv.path(), "repo license ");
    const path: []const u8 = if (license) "/licenses" else "/gitignore/templates";
    const wanted = inv.arg(0);
    if (wanted) |name| if (code.blank(name) or eql(u8, name, ".") or eql(u8, name, "..")) return common.usage(ctx, "invalid template name", .{});
    var client = try target.server(ctx, inv);
    var name = wanted;
    if (wanted) |key| {
        const url = try std.mem.concat(ctx.alloc, u8, &.{ path, "/", try api.escape(ctx.alloc, key) });
        const r = try client.raw(.GET, url, .{});
        if (r.ok()) return printTemplate(&p, license, try client.parseValue(r.body));
        if (r.status != 404) return client.failStatus(.GET, url, r);
    }
    const items = try client.getValue(path);
    if (items != .array) return ctx.fail("expected templates", .{});
    for (items.array.items) |*v| {
        if (!license and v.* == .string) {
            var obj: json.ObjectMap = .empty;
            try obj.put(ctx.alloc, "name", v.*);
            v.* = .{ .object = obj };
        }
        const key = shape.text(v.*, if (license) "key" else "name");
        if (wanted) |w| if (std.ascii.eqlIgnoreCase(key, w)) {
            name = key;
            break;
        };
    }
    if (name) |key| return printTemplate(&p, license, try client.getValue(try std.mem.concat(ctx.alloc, u8, &.{ path, "/", try api.escape(ctx.alloc, key) })));
    return if (license) p.list(items.array.items, license_fields[2..], &.{ "key", "name" }) else p.list(items.array.items, ignore_fields[0..1], &.{"name"});
}

fn printTemplate(p: *const common.Printer, license: bool, item: json.Value) !u8 {
    if (p.out != null) return p.one(item, if (license) license_fields else ignore_fields);
    const text = shape.text(item, if (license) "body" else "source");
    try p.ctx.out.writeAll(text);
    if (!std.mem.endsWith(u8, text, "\n")) try p.ctx.out.writeByte('\n');
    return 0;
}

const key_fields = shape.sorted(&.{ .{ .name = "created_at", .as = .time }, .{ .name = "fingerprint" }, .{ .name = "id", .as = .int }, .{ .name = "key" }, .{ .name = "read_only", .as = .boolean }, .{ .name = "title" } });
fn deploy(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const key = if (eql(u8, inv.path(), "repo deploy-key add")) try @import("gt_keys.zig").PublicKey.read(ctx, inv, 0, "") else null;
    const id = if (eql(u8, inv.path(), "repo deploy-key delete")) try accounts.number(ctx, inv.arg(0).?) else null;
    var t = try target.repository(ctx, inv, null);
    const path = try t.repo.path(ctx.alloc, "/keys", .{});
    if (key) |k| return accounts.changed(&p, try t.client.sendValue(.POST, path, .{ .title = k.title, .key = k.key, .read_only = !inv.on("allow-write") }), key_fields);
    if (id) |n| {
        const url = try t.repo.path(ctx.alloc, "/keys/{d}", .{n});
        const found = try t.client.getValue(url);
        const owner = shape.text(found, "repository.full_name");
        const full = try t.repo.fullName(ctx.alloc);
        if (shape.int(found, "id") != n or (owner.len > 0 and !std.ascii.eqlIgnoreCase(owner, full))) return ctx.fail("the deploy key did not match {s}", .{full});
        try common.confirm(ctx, inv, "Delete deploy key {d} from {s}?", .{ n, full });
        _ = try t.client.call(.DELETE, url, .{});
        return 0;
    }
    return p.list(try p.fetch(&t.client, path, null), key_fields, &.{ "id", "title", "fingerprint", "read_only" });
}

fn setDefault(ctx: *Ctx, inv: *const Invocation) !u8 {
    const view = inv.on("view");
    const unset = inv.on("unset");
    const named = inv.given("repo") or inv.arg(0) != null;
    if ((view and unset) or ((view or unset) and (inv.given("remote") or named)) or (named and inv.given("remote"))) return common.usage(ctx, "choose one repository, --remote, --view or --unset", .{});
    if (try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return common.usage(ctx, "set-default requires a clone", .{});
    if (view or unset) {
        const saved = try git.capture(ctx, &.{ "config", "--local", "--get", "gt.repository" }) orelse return 0;
        if (view) try ctx.out.print("{s}\n", .{std.mem.trim(u8, saved, " \r\n")}) else try git.run(ctx, &.{ "config", "--local", "--unset", "gt.repository" });
        return 0;
    }
    var t = if (named or inv.given("remote")) try selected(ctx, inv) else try target.repository(ctx, inv, try accounts.required(ctx, null, "a repository", "Repository"));
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    const full = shape.text(item, "full_name");
    if (!std.ascii.eqlIgnoreCase(full, try t.repo.fullName(ctx.alloc))) return ctx.fail("unexpected repository", .{});
    try git.run(ctx, &.{ "config", "--local", "gt.repository", try std.mem.join(ctx.alloc, "/", &.{ try t.client.host.webBase(ctx.alloc), full }) });
    return 0;
}
