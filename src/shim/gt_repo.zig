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
    .{ .path = "repo archive", .takes = &(write ++ [_][]const u8{"yes"}), .run = archive },
    .{ .path = "repo unarchive", .takes = &write, .run = archive },
    .{ .path = "repo delete", .takes = &destructive, .run = remove },
    .{ .path = "repo rename", .takes = &(write ++ [_][]const u8{"yes"}), .run = rename },
    .{ .path = "repo transfer", .takes = &(write ++ [_][]const u8{ "yes", "team" }), .run = transfer },
    .{ .path = "repo edit", .takes = &(write ++ edit_flags), .run = edit },
    .{ .path = "repo activity", .takes = &(common.in_repo ++ [_][]const u8{"date"}), .run = activity },
    .{ .path = "repo gitignore list", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo gitignore view", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo license list", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo license view", .takes = &accounts.item_flags, .run = templates },
    .{ .path = "repo deploy-key list", .takes = &common.in_repo, .run = deploy },
    .{ .path = "repo deploy-key add", .takes = &(write ++ [_][]const u8{ "allow-write", "title" }), .run = deploy },
    .{ .path = "repo deploy-key delete", .takes = &destructive, .run = deploy },
    .{ .path = "repo set-default", .takes = &(common.repo_flags ++ accounts.login_flags ++ [_][]const u8{ "unset", "view" }), .run = setDefault },
} ++ @import("gt_repo_git.zig").answers ++ @import("gt_repo_create.zig").answers;

pub fn selected(ctx: *Ctx, inv: *const Invocation) !target.Place {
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

fn inferred(ctx: *Ctx, inv: *const Invocation) bool {
    return !inv.given("repo") and (inv.given("remote") or !accounts.repositoryNamed(ctx, inv));
}

fn guard(ctx: *Ctx, inv: *const Invocation) !void {
    if (inv.on("yes") and inv.arg(0) == null and inferred(ctx, inv)) return common.usage(ctx, "--yes needs an explicit repository", .{});
    if (inv.arg(0) != null and inv.given("repo")) return common.usage(ctx, "choose one repository source", .{});
    try code.requireText(ctx, "repository", inv.positionals);
}

fn archive(ctx: *Ctx, inv: *const Invocation) !u8 {
    try guard(ctx, inv);
    const value = eql(u8, inv.path(), "repo archive");
    var batch = try common.Batch.init(ctx, inv, @max(inv.positionals.len, 1));
    var places: std.ArrayList(target.Place) = .empty;
    for (0..batch.selected) |i| try places.append(ctx.alloc, try target.repository(ctx, inv, inv.arg(i)));
    if (value and batch.selected > 1) try common.confirm(ctx, inv, "Archive {s}?", .{try accounts.joined(ctx, inv.positionals)});
    for (places.items) |*t| try batch.add(try t.repo.fullName(ctx.alloc), changeArchive(ctx, inv, t, value, batch.selected == 1));
    return batch.finish(fields);
}

fn patch(t: *target.Place, path: []const u8, body: anytype) !json.Value {
    const ctx = t.client.ctx;
    if (ctx.dry_run == null) return t.client.sendValue(.PATCH, path, body);
    var preview = try t.client.parseValue(try json.Stringify.valueAlloc(ctx.alloc, body, .{}));
    for ([_][]const u8{ "allow_fast_forward_only_merge", "default_delete_branch_after_merge", "projects_mode" }) |k| if (!preview.object.contains(k)) try preview.object.put(ctx.alloc, k, .null);
    return t.client.sendValue(.PATCH, path, try Tool.sortKeys(ctx.alloc, preview));
}

fn changeArchive(ctx: *Ctx, inv: *const Invocation, t: *target.Place, value: bool, single: bool) !json.Value {
    const path = try t.repo.path(ctx.alloc, "", .{});
    const old = try t.client.getValue(path);
    if (shape.on(old, "archived") == value) return old;
    if (single and value) try common.confirm(ctx, inv, "Archive {s}?", .{try t.repo.fullName(ctx.alloc)});
    return patch(t, path, .{ .archived = value });
}

fn remove(ctx: *Ctx, inv: *const Invocation) !u8 {
    try guard(ctx, inv);
    var t = try selected(ctx, inv);
    const full = try t.repo.fullName(ctx.alloc);
    try accounts.confirmTyped(ctx, inv, full, "Permanently delete {s}?", .{full});
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "", .{}), .{});
    return 0;
}

pub fn checkedName(ctx: *Ctx, name: []const u8) ![]const u8 {
    if (!target.segment(name) or name.len > 100) return common.usage(ctx, "invalid repository name", .{});
    return name;
}

fn rename(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const name = try checkedName(ctx, std.mem.trim(u8, inv.arg(0).?, " \t\r\n"));
    var t = try target.repository(ctx, inv, null);
    if (eql(u8, name, t.repo.name)) return common.usage(ctx, "repository already has this name", .{});
    if (inferred(ctx, inv)) try common.confirm(ctx, inv, "Rename {s} to {s}?", .{ try t.repo.fullName(ctx.alloc), name });
    return accounts.changed(&p, try patch(&t, try t.repo.path(ctx.alloc, "", .{}), .{ .name = name }), fields);
}

pub fn teamIds(ctx: *Ctx, client: *api.Client, owner: []const u8, names: []const []const u8) ![]const i64 {
    if (names.len == 0) return &.{};
    const teams = try client.listValues(try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/teams", .{try api.escape(ctx.alloc, owner)}), std.math.maxInt(u32), null);
    const ids = try ctx.alloc.alloc(i64, names.len);
    for (names, ids) |name, *id| {
        for (teams) |item| {
            if (std.ascii.eqlIgnoreCase(name, shape.text(item, "name")) and shape.int(item, "id") > 0) {
                id.* = shape.int(item, "id");
                break;
            }
        } else return ctx.fail("unknown team {s}/{s}", .{ owner, name });
    }
    return ids;
}

fn transfer(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const owner = std.mem.trim(u8, inv.arg(0).?, " \t\r\n");
    if (!target.segment(owner)) return common.usage(ctx, "invalid new owner", .{});
    const names = try code.separated(ctx, inv, "team");
    var t = try target.repository(ctx, inv, null);
    if (std.ascii.eqlIgnoreCase(owner, t.repo.owner)) return common.usage(ctx, "repository already belongs to that owner", .{});
    const ids = try teamIds(ctx, &t.client, owner, names);
    try common.confirm(ctx, inv, "Transfer {s} to {s}?", .{ try t.repo.fullName(ctx.alloc), owner });
    const path = try t.repo.path(ctx.alloc, "/transfer", .{});
    const item = if (ctx.dry_run != null and ids.len == 0) try t.client.sendValue(.POST, path, .{ .new_owner = owner, .team_ids = @as(json.Value, .null) }) else try t.client.sendValue(.POST, path, .{ .new_owner = owner, .team_ids = if (ids.len > 0) ids else @as(?[]const i64, null) });
    return accounts.changed(&p, item, fields);
}

const switches = [_][2][]const u8{
    .{ "as-template", "template" },                   .{ "enable-actions", "has_actions" }, .{ "enable-issues", "has_issues" },        .{ "enable-projects", "has_projects" },          .{ "enable-pull-requests", "has_pull_requests" },          .{ "enable-wiki", "has_wiki" },
    .{ "allow-merge-commit", "allow_merge_commits" }, .{ "allow-rebase", "allow_rebase" },  .{ "allow-squash", "allow_squash_merge" }, .{ "allow-manual-merge", "allow_manual_merge" }, .{ "autodetect-manual-merge", "autodetect_manual_merge" }, .{ "delete-branch-on-merge", "default_delete_branch_after_merge" },
};
const edit_flags = blk: {
    var names: [switches.len][]const u8 = undefined;
    for (switches, 0..) |pair, i| names[i] = pair[0];
    break :blk names ++ [_][]const u8{ "add-topic", "remove-topic", "default-branch", "default-merge-style", "description", "website", "visibility" };
};

fn topics(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    const list = try code.separated(ctx, inv, name);
    var out: std.ArrayList([]const u8) = .empty;
    for (list) |raw| {
        const s = try std.ascii.allocLowerString(ctx.alloc, raw);
        if (s.len == 0 or s.len > 35 or !std.ascii.isAlphanumeric(s[0]) or std.mem.indexOfNone(u8, s, "abcdefghijklmnopqrstuvwxyz0123456789-.") != null) return common.usage(ctx, "invalid topic {s}", .{s});
        if (!surface.contains(out.items, s)) try out.append(ctx.alloc, s);
    }
    return out.items;
}

fn edit(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const a = ctx.alloc;
    var obj: json.ObjectMap = .empty;
    for (switches) |pair| if (code.switched(inv, pair[0])) |v| try obj.put(a, pair[1], .{ .bool = v });
    for ([_][]const u8{ "description", "website" }) |name| if (inv.get(name)) |v| try obj.put(a, name, shapes.string(v));
    if (inv.get("description")) |d| try checkDescription(ctx, d);
    const branch = try code.notBlank(ctx, inv, "default-branch");
    if (branch) |s| {
        try code.requireRefs(ctx, "branch", &.{s});
        try obj.put(a, "default_branch", shapes.string(s));
    }
    if (inv.given("default-merge-style")) try obj.put(a, "default_merge_style", shapes.string(try common.choice(ctx, inv, "default-merge-style", &.{ "merge", "rebase", "rebase-merge", "squash", "fast-forward-only" })));
    if (inv.given("visibility")) try obj.put(a, "private", .{ .bool = eql(u8, "private", try common.choice(ctx, inv, "visibility", &.{ "public", "private" })) });
    const add = try topics(ctx, inv, "add-topic");
    const drop = try topics(ctx, inv, "remove-topic");
    for (add) |s| if (surface.contains(drop, s)) return common.usage(ctx, "cannot add and remove {s}", .{s});
    if (obj.count() == 0 and add.len + drop.len == 0) return common.usage(ctx, "specify at least one setting", .{});
    var t = try selected(ctx, inv);
    const path = try t.repo.path(a, "", .{});
    if (branch) |s| {
        if (!try code.exists(&t, try t.repo.path(a, "/branches/{s}", .{try api.escape(a, s)})) and !shape.on(try t.client.getValue(path), "empty")) return ctx.fail("unknown branch {s}", .{s});
    }
    var next: std.ArrayList([]const u8) = .empty;
    var changed = false;
    if (add.len + drop.len > 0) {
        const old = try t.client.getValue(path);
        if (old != .object or !old.object.contains("topics")) return ctx.fail("server did not include repository topics", .{});
        if (shape.at(old, "topics") != .array and shape.at(old, "topics") != .null) return ctx.fail("invalid repository topics", .{});
        for (shape.elements(old, "topics")) |v| {
            if (v != .string) return ctx.fail("invalid topic", .{});
            if (surface.contains(drop, v.string)) changed = true else try next.append(a, v.string);
        }
        for (add) |s| if (!surface.contains(next.items, s)) {
            try next.append(a, s);
            changed = true;
        };
        if (next.items.len > 25) return common.usage(ctx, "too many topics", .{});
    }
    if (obj.count() > 0) {
        const item = try patch(&t, path, json.Value{ .object = obj });
        if (obj.get("private")) |v| if (ctx.dry_run == null and shape.on(item, "private") != v.bool) return ctx.fail("server did not apply visibility", .{});
    }
    if (changed) try t.client.sendNoContent(.PUT, try t.repo.path(a, "/topics", .{}), .{ .topics = next.items });
    if (ctx.dry_run != null or p.out == null) return 0;
    return p.one(try t.client.getValue(path), fields);
}

pub fn checkDescription(ctx: *Ctx, d: []const u8) !void {
    if ((std.unicode.utf8CountCodepoints(d) catch 2049) > 2048) return common.usage(ctx, "description must be valid UTF-8 of at most 2048 characters", .{});
}
