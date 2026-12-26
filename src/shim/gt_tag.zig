//! gt's tags and their protection.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const code = @import("gt_code.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const place_flags = common.repo_flags ++ [_][]const u8{ "host", "user" };

pub const answers = [_]Tool.Answer{
    .{ .path = "tag list", .takes = &common.in_repo, .run = list },
    .{ .path = "tag view", .takes = &common.view_flags, .run = view },
    .{ .path = "tag create", .takes = &(common.write_flags ++ [_][]const u8{ "message", "target" }), .run = create },
    .{ .path = "tag delete", .takes = &(place_flags ++ [_][]const u8{"yes"}), .run = delete },
    .{ .path = "tag protect", .takes = &(place_flags ++ [_][]const u8{ "allow-user", "allow-team" }), .run = protect },
    .{ .path = "tag unprotect", .takes = &(place_flags ++ [_][]const u8{"yes"}), .run = unprotect },
    .{ .path = "tag protection list", .takes = &common.write_flags, .run = protectionList },
};

pub const refusals = [_]Tool.Refusal{};

/// Where a tag keeps the object that says who made it, once fetched.
const object = "annotation";

const tag_fields = shape.sorted(&.{
    .{ .name = "annotated", .as = .{ .with = annotatedField } },
    .{ .name = "commit", .from = "commit.sha" },
    .{ .name = "id" },
    .{ .name = "message", .as = .{ .with = message } },
    .{ .name = "name" },
    .{ .name = "tagged_at", .from = object ++ ".tagger.date", .as = .time },
    .{ .name = "tagger", .from = object ++ ".tagger.name", .as = .text_or_null },
    .{ .name = "tagger_email", .from = object ++ ".tagger.email", .as = .text_or_null },
    .{ .name = "tarball_url" },
    .{ .name = "verification_reason", .from = object ++ ".verification.reason" },
    .{ .name = "verified", .from = object ++ ".verification.verified", .as = .boolean },
    .{ .name = "zipball_url" },
});

const rule_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "name_pattern" },
    .{ .name = "teams", .as = code.listAt("whitelist_teams") },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "users", .as = code.listAt("whitelist_usernames") },
});

comptime {
    code.covers("tag view", tag_fields);
    code.covers("tag protection list", rule_fields);
}

fn annotated(tag: json.Value) bool {
    const id = shape.text(tag, "id");
    const commit = shape.text(tag, "commit.sha");
    return id.len > 0 and commit.len > 0 and !std.mem.eql(u8, id, commit);
}

fn annotatedField(_: Allocator, v: json.Value) !json.Value {
    return .{ .bool = annotated(v) };
}

/// The API gives a lightweight tag the message of its commit.
fn message(_: Allocator, v: json.Value) !json.Value {
    return .{ .string = if (annotated(v)) shape.text(v, "message") else "" };
}

fn wantsObject(p: *const common.Printer) bool {
    for ([_][]const u8{ "tagged_at", "tagger", "tagger_email", "verification_reason", "verified" }) |f| if (p.wants(f)) return true;
    return false;
}

fn withObject(ctx: *Ctx, t: *target.Place, tag: json.Value) !json.Value {
    if (!annotated(tag)) return tag;
    const found = try code.find(t, try t.repo.path(ctx.alloc, "/git/tags/{s}", .{shape.text(tag, "id")})) orelse return tag;
    var with = try tag.object.clone(ctx.alloc);
    try with.put(ctx.alloc, object, found);
    return .{ .object = with };
}

fn tagPath(ctx: *Ctx, t: *const target.Place, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/tags/{s}", .{try api.escape(ctx.alloc, name)});
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    var items = try p.fetch(&t.client, try t.repo.path(ctx.alloc, "/tags", .{}), null);
    if (wantsObject(&p)) {
        const all = try ctx.alloc.dupe(json.Value, items);
        for (all) |*tag| tag.* = try withObject(ctx, &t, tag.*);
        items = all;
    }
    return p.list(items, tag_fields, &.{ "name", "commit", "annotated", "message" });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireRefs(ctx, "tag", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    var tag = try t.client.getValue(try tagPath(ctx, &t, inv.arg(0).?));
    if (try common.web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/src/tag/{s}", .{try code.escapePath(ctx.alloc, inv.arg(0).?)}))) return 0;
    if (p.out == null or wantsObject(&p)) tag = try withObject(ctx, &t, tag);
    return p.one(tag, tag_fields);
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireRefs(ctx, "tag", inv.positionals);
    const at = try code.notBlank(ctx, inv, "target");
    var t = try target.repository(ctx, inv, null);
    const ref = if (at) |s| try code.serverRef(ctx, &t, s) else null;
    const name = inv.arg(0).?;
    const Body = struct { tag_name: []const u8, target: ?[]const u8, message: ?[]const u8 };
    var tag = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/tags", .{}), Body{ .tag_name = name, .target = ref, .message = inv.get("message") });
    try common.done(ctx, inv, "Created tag {s} at {s}", .{ name, code.shortSha(shape.text(tag, "commit.sha")) });
    if (p.out == null) return 0;
    if (wantsObject(&p)) tag = try withObject(ctx, &t, tag);
    return p.one(tag, tag_fields);
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const tags = inv.positionals;
    try code.requireRefs(ctx, "tag", tags);
    try code.requireDistinct(ctx, "tag", tags);
    var t = try target.repository(ctx, inv, null);
    try common.confirm(ctx, inv, "Delete {s} from {s}?", .{ try code.quantity(ctx, tags, "tag", "tags"), try t.repo.fullName(ctx.alloc) });
    var batch = try common.Batch.init(ctx, inv, tags.len);
    for (tags) |name| try batch.add(name, remove(ctx, inv, &t, name));
    return batch.finish(tag_fields);
}

fn remove(ctx: *Ctx, inv: *const Invocation, t: *target.Place, name: []const u8) !json.Value {
    const path = try tagPath(ctx, t, name);
    const r = try t.client.raw(.DELETE, path, .{});
    if (r.status == 409) return ctx.fail("tag {s} belongs to a release; delete both with gt release delete {s} --delete-tag", .{ name, name });
    if (!r.ok()) return t.client.failStatus(.DELETE, path, r);
    try common.done(ctx, inv, "Deleted tag {s} from {s}", .{ name, try t.repo.fullName(ctx.alloc) });
    return .null;
}

fn rules(ctx: *Ctx, t: *target.Place) ![]const json.Value {
    const all = try t.client.getValue(try t.repo.path(ctx.alloc, "/tag_protections", .{}));
    return if (all == .array) all.array.items else &.{};
}

/// The first rule of a pattern is the one that applies.
fn ruleOf(all: []const json.Value, pattern: []const u8) ?i64 {
    for (all) |rule| if (std.mem.eql(u8, shape.text(rule, "name_pattern"), pattern)) return shape.int(rule, "id");
    return null;
}

const Allowed = struct { users: ?[]const []const u8, teams: ?[]const []const u8 };

fn protect(ctx: *Ctx, inv: *const Invocation) !u8 {
    const patterns = inv.positionals;
    try code.requireText(ctx, "pattern", patterns);
    if (!inv.given("allow-user") and !inv.given("allow-team")) return common.usage(ctx, "tag protect requires --allow-user or --allow-team", .{});
    const allowed: Allowed = .{
        .users = if (inv.given("allow-user")) try code.separated(ctx, inv, "allow-user") else null,
        .teams = if (inv.given("allow-team")) try code.separated(ctx, inv, "allow-team") else null,
    };
    var t = try target.repository(ctx, inv, null);
    if (allowed.teams != null and allowed.teams.?.len > 0 and
        !try code.exists(&t, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}", .{try api.escape(ctx.alloc, t.repo.owner)})))
        return common.usage(ctx, "--allow-team requires a repository owned by an organization, and {s} is not", .{try t.repo.fullName(ctx.alloc)});
    var known: std.ArrayList(json.Value) = .empty;
    try known.appendSlice(ctx.alloc, try rules(ctx, &t));
    var batch = try common.Batch.init(ctx, inv, patterns.len);
    for (patterns) |pattern| try batch.add(pattern, protectOne(ctx, inv, &t, pattern, allowed, &known));
    return batch.finish(rule_fields);
}

fn protectOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, pattern: []const u8, allowed: Allowed, known: *std.ArrayList(json.Value)) !json.Value {
    const id = ruleOf(known.items, pattern);
    const users = allowed.users orelse &.{};
    const teams = allowed.teams orelse &.{};
    const rule = if (id) |n| rule: {
        const Patch = struct { whitelist_usernames: ?[]const []const u8, whitelist_teams: ?[]const []const u8 };
        break :rule try t.client.sendValue(.PATCH, try t.repo.path(ctx.alloc, "/tag_protections/{d}", .{n}), Patch{ .whitelist_usernames = allowed.users, .whitelist_teams = allowed.teams });
    } else rule: {
        if (users.len + teams.len == 0) return common.usage(ctx, "{s} has no rule yet: name who may create its tags with --allow-user or --allow-team", .{pattern});
        break :rule try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/tag_protections", .{}), .{ .name_pattern = pattern, .whitelist_usernames = users, .whitelist_teams = teams });
    };
    if (ctx.dry_run != null) return .null;
    try known.append(ctx.alloc, rule);
    const left_out = try std.mem.concat(ctx.alloc, []const u8, &.{
        try code.missing(ctx.alloc, users, rule, "whitelist_usernames"),
        try code.missing(ctx.alloc, teams, rule, "whitelist_teams"),
    });
    if (left_out.len > 0) try common.warn(ctx, "the rule for tags {s} leaves out {s}: only those who can read the repository are listed", .{ pattern, try std.mem.join(ctx.alloc, ", ", left_out) });
    if (shape.elements(rule, "whitelist_usernames").len + shape.elements(rule, "whitelist_teams").len == 0)
        try common.warn(ctx, "the rule for tags {s} lists no user or team, so nobody can create matching tags", .{pattern});
    try common.done(ctx, inv, "{s} tags {s}", .{ if (id == null) "Protected" else "Updated the rule for", pattern });
    return .null;
}

fn unprotect(ctx: *Ctx, inv: *const Invocation) !u8 {
    const patterns = inv.positionals;
    try code.requireText(ctx, "pattern", patterns);
    var t = try target.repository(ctx, inv, null);
    try common.confirm(ctx, inv, "Remove the protection of {s} in {s}?", .{ try code.quantity(ctx, patterns, "tags", "tag patterns"), try t.repo.fullName(ctx.alloc) });
    var known: std.ArrayList(json.Value) = .empty;
    try known.appendSlice(ctx.alloc, try rules(ctx, &t));
    var batch = try common.Batch.init(ctx, inv, patterns.len);
    for (patterns) |pattern| try batch.add(pattern, unprotectOne(ctx, inv, &t, pattern, &known));
    return batch.finish(rule_fields);
}

fn unprotectOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, pattern: []const u8, known: *std.ArrayList(json.Value)) !json.Value {
    const id = ruleOf(known.items, pattern) orelse return ctx.fail("no tag protection \"{s}\" in {s}", .{ pattern, try t.repo.fullName(ctx.alloc) });
    _ = try t.client.call(.DELETE, try t.repo.path(ctx.alloc, "/tag_protections/{d}", .{id}), .{});
    var i: usize = 0;
    while (i < known.items.len) if (std.mem.eql(u8, shape.text(known.items[i], "name_pattern"), pattern)) {
        _ = known.orderedRemove(i);
    } else {
        i += 1;
    };
    try common.done(ctx, inv, "Removed the protection of tags {s}", .{pattern});
    return .null;
}

fn protectionList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    return p.list(try rules(ctx, &t), rule_fields, &.{ "name_pattern", "users", "teams" });
}
