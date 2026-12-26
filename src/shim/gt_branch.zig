//! gt's branches and their protection.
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
const queue_flags = [_][]const u8{ "merge-queue-method", "merge-queue-grouping", "merge-queue-max-build", "merge-queue-min-merge", "merge-queue-max-merge", "merge-queue-wait", "merge-queue-check-timeout" };

pub const answers = [_]Tool.Answer{
    .{ .path = "branch list", .takes = &common.in_repo, .run = list },
    .{ .path = "branch view", .takes = &common.view_flags, .run = view },
    .{ .path = "branch create", .takes = &(common.write_flags ++ [_][]const u8{"source"}), .run = create },
    .{ .path = "branch rename", .takes = &place_flags, .run = rename },
    .{ .path = "branch delete", .takes = &(place_flags ++ [_][]const u8{"yes"}), .run = delete },
    .{ .path = "branch protect", .takes = &(place_flags ++ queue_flags ++ [_][]const u8{ "pattern", "required-approvals", "allow-push", "status-check", "block-on-rejected-reviews", "dismiss-stale-approvals", "allow-delete", "require-merge-queue" }), .run = protect },
    .{ .path = "branch unprotect", .takes = &(place_flags ++ [_][]const u8{"yes"}), .run = unprotect },
    .{ .path = "branch protection list", .takes = &common.write_flags, .run = protectionList },
    .{ .path = "branch protection view", .takes = &common.write_flags, .run = protectionView },
};

pub const refusals = [_]Tool.Refusal{};

const branch_fields = shape.sorted(&.{
    .{ .name = "can_merge", .from = "user_can_merge", .as = .boolean },
    .{ .name = "can_push", .from = "user_can_push", .as = .boolean },
    .{ .name = "message", .from = "commit.message" },
    .{ .name = "name" },
    .{ .name = "protected", .as = .boolean },
    .{ .name = "required_approvals", .as = .int },
    .{ .name = "sha", .from = "commit.id" },
    .{ .name = "updated_at", .from = "commit.timestamp", .as = .time },
});

const rule_fields = shape.sorted(&.{
    .{ .name = "approval_teams", .as = code.listAt("approvals_whitelist_teams") },
    .{ .name = "approval_users", .as = code.listAt("approvals_whitelist_username") },
    .{ .name = "approvals_restricted", .from = "enable_approvals_whitelist", .as = .boolean },
    .{ .name = "block_admin_merge_override", .as = .boolean },
    .{ .name = "block_on_official_review_requests", .as = .boolean },
    .{ .name = "block_on_outdated_branch", .as = .boolean },
    .{ .name = "block_on_rejected_reviews", .as = .boolean },
    .{ .name = "created_at", .as = .time },
    .{ .name = "delete_enabled", .as = code.never },
    .{ .name = "delete_restricted", .as = code.never },
    .{ .name = "delete_teams", .as = code.absent_list },
    .{ .name = "delete_users", .as = code.absent_list },
    .{ .name = "dismiss_stale_approvals", .as = .boolean },
    .{ .name = "force_push", .as = code.never },
    .{ .name = "force_push_deploy_keys", .as = code.never },
    .{ .name = "force_push_restricted", .as = code.never },
    .{ .name = "force_push_teams", .as = code.absent_list },
    .{ .name = "force_push_users", .as = code.absent_list },
    .{ .name = "ignore_stale_approvals", .as = .boolean },
    .{ .name = "merge_queue", .as = .nothing },
    .{ .name = "merge_queue_required", .as = code.never },
    .{ .name = "merge_restricted", .from = "enable_merge_whitelist", .as = .boolean },
    .{ .name = "merge_teams", .as = code.listAt("merge_whitelist_teams") },
    .{ .name = "merge_users", .as = code.listAt("merge_whitelist_usernames") },
    .{ .name = "protected_file_patterns" },
    .{ .name = "push_deploy_keys", .from = "push_whitelist_deploy_keys", .as = .boolean },
    .{ .name = "push_enabled", .from = "enable_push", .as = .boolean },
    .{ .name = "push_restricted", .from = "enable_push_whitelist", .as = .boolean },
    .{ .name = "push_teams", .as = code.listAt("push_whitelist_teams") },
    .{ .name = "push_users", .as = code.listAt("push_whitelist_usernames") },
    .{ .name = "require_signed_commits", .as = .boolean },
    .{ .name = "required_approvals", .as = .int },
    .{ .name = "rule", .as = .{ .with = ruleName } },
    .{ .name = "status_check_required", .from = "enable_status_check", .as = .boolean },
    .{ .name = "status_checks", .as = .{ .with = statusChecks } },
    .{ .name = "unprotected_file_patterns" },
    .{ .name = "updated_at", .as = .time },
});

comptime {
    code.covers("branch view", branch_fields);
    code.covers("branch protection view", rule_fields);
}

fn ruleName(_: Allocator, v: json.Value) !json.Value {
    const name = shape.text(v, "rule_name");
    return .{ .string = if (name.len > 0) name else shape.text(v, "branch_name") };
}

/// The API keeps the names of checks that are no longer required.
fn statusChecks(alloc: Allocator, v: json.Value) !json.Value {
    const all = shape.at(v, "status_check_contexts");
    return if (all == .array and shape.on(v, "enable_status_check")) all else .{ .array = .init(alloc) };
}

fn branchPath(ctx: *Ctx, t: *const target.Place, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/branches/{s}", .{try api.refPath(ctx, name)});
}

fn rulePath(ctx: *Ctx, t: *const target.Place, name: []const u8) ![]const u8 {
    return t.repo.path(ctx.alloc, "/branch_protections/{s}", .{try api.refPath(ctx, name)});
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const items = try p.fetch(&t.client, try t.repo.path(ctx.alloc, "/branches", .{}), null);
    return p.list(items, branch_fields, &.{ "name", "sha", "protected", "updated_at", "message" });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireRefs(ctx, "branch", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const item = try t.client.getValue(try branchPath(ctx, &t, inv.arg(0).?));
    if (try common.web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/src/branch/{s}", .{try code.escapePath(ctx.alloc, inv.arg(0).?)}))) return 0;
    return p.one(item, branch_fields);
}

fn create(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireRefs(ctx, "branch", inv.positionals);
    const source = try code.notBlank(ctx, inv, "source");
    var t = try target.repository(ctx, inv, null);
    const from = if (source) |s| try code.serverRef(ctx, &t, s) else null;
    if (from) |ref| try code.requireCommit(ctx, &t, ref);
    const name = inv.arg(0).?;
    const item = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/branches", .{}), .{ .new_branch_name = name, .old_ref_name = from });
    try common.done(ctx, inv, "Created branch {s} in {s} at {s}", .{ name, try t.repo.fullName(ctx.alloc), code.shortSha(shape.text(item, "commit.id")) });
    if (p.out == null) return 0;
    return p.one(item, branch_fields);
}

fn rename(ctx: *Ctx, inv: *const Invocation) !u8 {
    try code.requireRefs(ctx, "branch", inv.positionals);
    const old = inv.arg(0).?;
    const new = inv.arg(1).?;
    if (std.mem.eql(u8, old, new)) return common.usage(ctx, "the new branch name must differ from the current one", .{});
    var t = try target.repository(ctx, inv, null);
    try t.client.sendNoContent(.PATCH, try branchPath(ctx, &t, old), .{ .name = new });
    try common.done(ctx, inv, "Renamed branch {s} to {s} in {s}", .{ old, new, try t.repo.fullName(ctx.alloc) });
    return 0;
}

fn delete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const branches = inv.positionals;
    try code.requireRefs(ctx, "branch", branches);
    try code.requireDistinct(ctx, "branch", branches);
    var t = try target.repository(ctx, inv, null);
    const full = try t.repo.fullName(ctx.alloc);
    if (branches.len > 1) {
        var absent = false;
        for (branches) |name| if (!try code.exists(&t, try branchPath(ctx, &t, name))) {
            try ctx.err.print("no branch \"{s}\" in {s}\n", .{ name, full });
            absent = true;
        };
        if (absent) return ctx.fail("nothing was deleted", .{});
    }
    try common.confirm(ctx, inv, "Delete {s} from {s}?", .{ try code.quantity(ctx, branches, "branch", "branches"), full });
    var batch = try common.Batch.init(ctx, inv, branches.len);
    for (branches) |name| try batch.add(name, remove(ctx, inv, &t, name));
    return batch.finish(branch_fields);
}

fn remove(ctx: *Ctx, inv: *const Invocation, t: *target.Place, name: []const u8) !json.Value {
    _ = try t.client.call(.DELETE, try branchPath(ctx, t, name), .{});
    try common.done(ctx, inv, "Deleted branch {s} from {s}", .{ name, try t.repo.fullName(ctx.alloc) });
    return .null;
}

const Wanted = struct {
    approvals: ?i64,
    pushers: ?code.People,
    checks: ?[]const []const u8,
    rejected: ?bool,
    stale: ?bool,
};

/// The whole-minute durations and counts gt checks before anything else.
fn checkQueue(ctx: *Ctx, inv: *const Invocation) !void {
    if (inv.given("merge-queue-method")) _ = try common.choice(ctx, inv, "merge-queue-method", &.{ "merge", "rebase", "rebase-merge", "squash" });
    if (inv.given("merge-queue-grouping")) _ = try common.choice(ctx, inv, "merge-queue-grouping", &.{ "allgreen", "headgreen" });
    const low = try code.whole(ctx, inv, "merge-queue-min-merge");
    const high = try code.whole(ctx, inv, "merge-queue-max-merge");
    for ([_]?i64{ low, high, try code.whole(ctx, inv, "merge-queue-max-build") }) |n| if (n != null and n.? < 0) return common.usage(ctx, "the merge queue takes no negative counts", .{});
    if (low != null and high != null and low.? > high.?) return common.usage(ctx, "--merge-queue-min-merge cannot be more than --merge-queue-max-merge", .{});
    inline for (.{ "merge-queue-wait", "merge-queue-check-timeout" }) |flag| if (inv.get(flag)) |text| {
        const seconds = common.duration(text) orelse if (std.mem.eql(u8, text, "0")) @as(i64, 0) else -1;
        if (seconds < 0 or @mod(seconds, 60) != 0) return common.usage(ctx, "--" ++ flag ++ " takes a whole number of minutes, such as 10m", .{});
    };
}

fn protect(ctx: *Ctx, inv: *const Invocation) !u8 {
    const pattern = if (inv.get("pattern")) |s| if (s.len > 0) s else null else null;
    if (pattern != null and inv.positionals.len > 0) return common.usage(ctx, "--pattern cannot be combined with branch names", .{});
    if (pattern == null and inv.positionals.len == 0) return common.usage(ctx, "name a branch, or use --pattern", .{});
    try code.requireRefs(ctx, "branch", inv.positionals);
    const approvals = try code.whole(ctx, inv, "required-approvals");
    if (approvals != null and approvals.? < 0) return common.usage(ctx, "--required-approvals cannot be negative", .{});
    const pushers = try code.separated(ctx, inv, "allow-push");
    _ = try code.separated(ctx, inv, "allow-delete");
    const checks = try code.separated(ctx, inv, "status-check");
    try checkQueue(ctx, inv);
    if (inv.given("allow-delete")) return common.usage(ctx, "Forgejo's branch protection has no list of who may delete a branch, so --allow-delete is not available", .{});
    for (queue_flags ++ [_][]const u8{"require-merge-queue"}) |flag| if (inv.given(flag)) return common.usage(ctx, "Forgejo has no merge queue, so --{s} is not available", .{flag});

    var t = try target.repository(ctx, inv, null);
    const wanted: Wanted = .{
        .approvals = approvals,
        .pushers = if (inv.given("allow-push")) try code.people(ctx, t.repo, pushers) else null,
        .checks = if (inv.given("status-check")) checks else null,
        .rejected = code.switched(inv, "block-on-rejected-reviews"),
        .stale = code.switched(inv, "dismiss-stale-approvals"),
    };
    const rules: []const []const u8 = if (pattern) |s| &.{s} else inv.positionals;
    var batch = try common.Batch.init(ctx, inv, rules.len);
    for (rules) |name| try batch.add(name, protectOne(ctx, inv, &t, name, pattern == null, wanted));
    return batch.finish(rule_fields);
}

fn protectOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, name: []const u8, branch: bool, w: Wanted) !json.Value {
    const full = try t.repo.fullName(ctx.alloc);
    if (branch) _ = try t.client.getValue(try branchPath(ctx, t, name));
    const rule = if (branch) try literal(ctx.alloc, name) else name;
    const path = try rulePath(ctx, t, rule);
    const pushers: code.People = w.pushers orelse .{ .users = &.{}, .teams = &.{} };
    const push = pushers.users.len + pushers.teams.len > 0;
    const known = try code.exists(t, path);
    const saved = if (!known) try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/branch_protections", .{}), .{
        .rule_name = rule,
        .required_approvals = w.approvals orelse 1,
        .enable_push = push,
        .enable_push_whitelist = push,
        .push_whitelist_usernames = pushers.users,
        .push_whitelist_teams = pushers.teams,
        .enable_status_check = w.checks != null and w.checks.?.len > 0,
        .status_check_contexts = w.checks orelse &.{},
        .block_on_rejected_reviews = w.rejected orelse false,
        .dismiss_stale_approvals = w.stale orelse false,
    }) else edited: {
        if (w.approvals == null and w.pushers == null and w.checks == null and w.rejected == null and w.stale == null) {
            try common.warn(ctx, "{s} is already protected in {s}; pass the settings to change", .{ name, full });
            return .null;
        }
        const Patch = struct {
            required_approvals: ?i64,
            enable_push: ?bool,
            enable_push_whitelist: ?bool,
            push_whitelist_usernames: ?[]const []const u8,
            push_whitelist_teams: ?[]const []const u8,
            enable_status_check: ?bool,
            status_check_contexts: ?[]const []const u8,
            block_on_rejected_reviews: ?bool,
            dismiss_stale_approvals: ?bool,
        };
        break :edited try t.client.sendValue(.PATCH, path, Patch{
            .required_approvals = w.approvals,
            .enable_push = if (w.pushers != null) push else null,
            .enable_push_whitelist = if (w.pushers != null) push else null,
            .push_whitelist_usernames = if (w.pushers) |p| p.users else null,
            .push_whitelist_teams = if (w.pushers) |p| p.teams else null,
            .enable_status_check = if (w.checks) |c| c.len > 0 else null,
            .status_check_contexts = w.checks,
            .block_on_rejected_reviews = w.rejected,
            .dismiss_stale_approvals = w.stale,
        });
    };
    if (ctx.dry_run != null) return .null;
    const left_out = try std.mem.concat(ctx.alloc, []const u8, &.{
        try code.missing(ctx.alloc, pushers.users, saved, "push_whitelist_usernames"),
        try code.missing(ctx.alloc, pushers.teams, saved, "push_whitelist_teams"),
    });
    if (left_out.len > 0) return ctx.fail("the rule for {s} was saved without {s}: only those with write access to {s} can push", .{ name, try std.mem.join(ctx.alloc, ", ", left_out), full });
    try common.done(ctx, inv, "{s} {s} in {s}", .{ if (known) "Updated the protection of" else "Protected", name, full });
    return .null;
}

/// The rule that matches one branch only: a glob's own characters escaped.
fn literal(alloc: Allocator, branch: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (branch) |c| {
        if (std.mem.indexOfScalar(u8, "*?[]{}\\", c) != null) try out.append(alloc, '\\');
        try out.append(alloc, c);
    }
    return out.items;
}

fn unprotect(ctx: *Ctx, inv: *const Invocation) !u8 {
    const rules = inv.positionals;
    try code.requireText(ctx, "branch name", rules);
    var t = try target.repository(ctx, inv, null);
    try common.confirm(ctx, inv, "Remove protection rules for {s} in {s}?", .{ try std.mem.join(ctx.alloc, ", ", rules), try t.repo.fullName(ctx.alloc) });
    var batch = try common.Batch.init(ctx, inv, rules.len);
    for (rules) |name| try batch.add(name, unprotectOne(ctx, inv, &t, name));
    return batch.finish(rule_fields);
}

fn unprotectOne(ctx: *Ctx, inv: *const Invocation, t: *target.Place, name: []const u8) !json.Value {
    const full = try t.repo.fullName(ctx.alloc);
    const exact = try literal(ctx.alloc, name);
    const rule = if (!std.mem.eql(u8, exact, name) and try code.exists(t, try rulePath(ctx, t, exact))) blk: {
        if (try code.exists(t, try rulePath(ctx, t, name))) return ctx.fail("both a literal protection rule and a pattern match {s}; use smith branch protection delete with the exact rule", .{name});
        break :blk exact;
    } else name;
    const removed = try dropRule(ctx, t, rule);
    if (ctx.dry_run != null) return .null;
    if (removed) try common.done(ctx, inv, "Removed protection rule {s} in {s}", .{ name, full });
    const branch = if (code.validRef(name)) try code.find(t, try branchPath(ctx, t, name)) else null;
    if (branch != null and shape.on(branch.?, "protected")) {
        try common.warn(ctx, "{s} is still protected by another rule in {s}", .{ name, full });
    } else if (!removed) {
        if (branch != null) try common.warn(ctx, "{s} is not protected in {s}", .{ name, full }) else try common.warn(ctx, "no protection rule named {s} in {s}", .{ name, full });
    }
    return .null;
}

fn dropRule(ctx: *Ctx, t: *target.Place, rule: []const u8) !bool {
    const path = try rulePath(ctx, t, rule);
    const r = try t.client.raw(.DELETE, path, .{});
    if (r.ok()) return true;
    if (r.status != 404) return t.client.failStatus(.DELETE, path, r);
    _ = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    return false;
}

fn protectionList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const rules = try t.client.getValue(try t.repo.path(ctx.alloc, "/branch_protections", .{}));
    return p.list(if (rules == .array) rules.array.items else &.{}, rule_fields, &.{ "rule", "required_approvals", "push_users", "push_teams", "status_checks" });
}

fn protectionView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "rule", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    return p.one(try t.client.getValue(try rulePath(ctx, &t, inv.arg(0).?)), rule_fields);
}
