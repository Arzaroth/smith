const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const localtime = @import("../localtime.zig");
const repo = @import("../repo.zig");
const shape = @import("shape.zig");
const term = @import("../term.zig");
const pr = @import("../cmd/pr.zig");
const Field = shape.Field;

pub const user = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "username", .from = "login" },
    .{ .name = "name", .as = .{ .with = fullName } },
    .{ .name = "state", .as = .{ .with = userState } },
    .{ .name = "avatar_url" },
    .{ .name = "web_url", .from = "html_url" },
};

const issuable = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "iid", .from = "number", .as = .int },
    .{ .name = "title" },
    .{ .name = "description", .from = "body" },
    .{ .name = "state", .as = .{ .with = state } },
    .{ .name = "created_at", .as = .time },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "closed_at", .as = .time },
    .{ .name = "author", .from = "user", .as = .{ .one = &user } },
    .{ .name = "assignee", .as = .{ .one = &user } },
    .{ .name = "assignees", .as = .{ .many = &user } },
    .{ .name = "labels", .as = .{ .each = "name" } },
    .{ .name = "user_notes_count", .from = "comments", .as = .int },
    .{ .name = "discussion_locked", .from = "is_locked", .as = .boolean },
    .{ .name = "web_url", .from = "html_url" },
};

const mr_fields = issuable ++ [_]Field{
    .{ .name = "project_id", .from = "base.repo.id", .as = .int },
    .{ .name = "target_project_id", .from = "base.repo.id", .as = .int },
    .{ .name = "source_project_id", .from = "head.repo.id", .as = .int_or_null },
    .{ .name = "target_branch", .from = "base.ref" },
    .{ .name = "source_branch", .from = "head.ref" },
    .{ .name = "reviewers", .from = "requested_reviewers", .as = .{ .many = &user } },
    .{ .name = "merged_by", .as = .{ .one = &user } },
    .{ .name = "merge_user", .from = "merged_by", .as = .{ .one = &user } },
    .{ .name = "merged_at", .as = .time },
    .{ .name = "merge_commit_sha", .as = .text_or_null },
    .{ .name = "sha", .from = "head.sha" },
    .{ .name = "draft", .as = .{ .with = draft } },
    .{ .name = "work_in_progress", .as = .{ .with = draft } },
    .{ .name = "merge_status", .as = .{ .with = mergeStatus } },
    .{ .name = "allow_collaboration", .from = "allow_maintainer_edit", .as = .boolean },
    .{ .name = "allow_maintainer_to_push", .from = "allow_maintainer_edit", .as = .boolean },
};

const issue_fields = issuable ++ [_]Field{
    .{ .name = "due_date", .as = .{ .with = dueDate } },
};

pub const note_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "body" },
    .{ .name = "author", .from = "user", .as = .{ .one = &user } },
    .{ .name = "created_at", .as = .time },
    .{ .name = "updated_at", .as = .time },
};

const project_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "description" },
    .{ .name = "name" },
    .{ .name = "path", .from = "name" },
    .{ .name = "path_with_namespace", .from = "full_name" },
    .{ .name = "default_branch" },
    .{ .name = "visibility", .as = .{ .with = visibility } },
    .{ .name = "ssh_url_to_repo", .from = "ssh_url" },
    .{ .name = "http_url_to_repo", .from = "clone_url" },
    .{ .name = "web_url", .from = "html_url" },
    .{ .name = "topics", .as = .strings },
    .{ .name = "owner", .as = .{ .one = &user } },
    .{ .name = "archived", .as = .boolean },
    .{ .name = "empty_repo", .from = "empty", .as = .boolean },
    .{ .name = "issues_enabled", .from = "has_issues", .as = .boolean },
    .{ .name = "merge_requests_enabled", .from = "has_pull_requests", .as = .boolean },
    .{ .name = "wiki_enabled", .from = "has_wiki", .as = .boolean },
    .{ .name = "star_count", .from = "stars_count", .as = .int },
    .{ .name = "forks_count", .as = .int },
    .{ .name = "open_issues_count", .as = .int },
    .{ .name = "created_at", .as = .time },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "last_activity_at", .from = "updated_at", .as = .time },
};

pub const run_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "iid", .from = "index_in_repo", .as = .int },
    .{ .name = "project_id", .from = "repository.id", .as = .int },
    .{ .name = "status", .as = .{ .with = ciStatus } },
    .{ .name = "source", .as = .{ .with = source } },
    .{ .name = "ref", .from = "prettyref" },
    .{ .name = "sha", .from = "commit_sha" },
    .{ .name = "name", .from = "workflow_id" },
    .{ .name = "web_url", .from = "html_url" },
    .{ .name = "user", .from = "trigger_user", .as = .{ .one = &user } },
    .{ .name = "created_at", .from = "created", .as = .time },
    .{ .name = "updated_at", .from = "updated", .as = .time },
    .{ .name = "started_at", .from = "started", .as = .time },
    .{ .name = "finished_at", .from = "stopped", .as = .time },
};

pub const job_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "name" },
    .{ .name = "status", .as = .{ .with = ciStatus } },
    .{ .name = "web_url", .from = "html_url" },
    .{ .name = "tag_list", .from = "runs_on", .as = .strings },
};

pub const variable_fields = [_]Field{
    .{ .name = "key", .from = "name" },
    .{ .name = "value", .from = "data" },
};

pub const key_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "title" },
    .{ .name = "key" },
    .{ .name = "created_at", .as = .time },
};

pub const deploy_key_fields = key_fields ++ [_]Field{
    .{ .name = "can_push", .as = .{ .with = canPush } },
    .{ .name = "fingerprint" },
};

pub const gpg_key_fields = [_]Field{
    .{ .name = "id", .as = .int },
    .{ .name = "key", .from = "public_key" },
    .{ .name = "created_at", .as = .time },
};

pub fn build(ctx: *Ctx, fields: []const Field, item: json.Value) !json.Value {
    return .{ .object = try shape.build(ctx.alloc, fields, item, null) };
}

pub fn list(ctx: *Ctx, r: repo.Repo, items: []const json.Value, one: *const fn (*Ctx, repo.Repo, json.Value) anyerror!json.Value) !json.Value {
    var out: json.Array = .init(ctx.alloc);
    for (items) |i| try out.append(try one(ctx, r, i));
    return .{ .array = out };
}

pub fn put(ctx: *Ctx, v: *json.Value, name: []const u8, value: anytype) !void {
    const T = @TypeOf(value);
    const j: json.Value = switch (@typeInfo(T)) {
        .bool => .{ .bool = value },
        .int, .comptime_int => .{ .integer = @intCast(value) },
        .@"union" => value,
        .null => .null,
        else => .{ .string = value },
    };
    try v.object.put(ctx.alloc, name, j);
}

pub fn mr(ctx: *Ctx, r: repo.Repo, v: json.Value) anyerror!json.Value {
    var out = try build(ctx, &mr_fields, v);
    try refer(ctx, r, &out, v, '!');
    if (shape.at(v, "changed_files") == .integer) try put(ctx, &out, "changes_count", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(v, "changed_files")}));
    if (shape.on(v, "mergeable")) try put(ctx, &out, "has_conflicts", false);
    return out;
}

pub fn issue(ctx: *Ctx, r: repo.Repo, v: json.Value) anyerror!json.Value {
    var out = try build(ctx, &issue_fields, v);
    try refer(ctx, r, &out, v, '#');
    try put(ctx, &out, "issue_type", "issue");
    try put(ctx, &out, "type", "ISSUE");
    if (shape.at(v, "repository.id") == .integer) try put(ctx, &out, "project_id", shape.at(v, "repository.id"));
    return out;
}

fn refer(ctx: *Ctx, r: repo.Repo, out: *json.Value, v: json.Value, sigil: u8) !void {
    const n = shape.int(v, "number");
    const short = try std.fmt.allocPrint(ctx.alloc, "{c}{d}", .{ sigil, n });
    const full = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}{s}", .{ r.owner, r.name, short });
    var refs: json.Value = .{ .object = .empty };
    try put(ctx, &refs, "short", short);
    try put(ctx, &refs, "relative", short);
    try put(ctx, &refs, "full", full);
    try put(ctx, out, "references", refs);
    if (sigil == '!') try put(ctx, out, "reference", short);
    const m = shape.at(v, "milestone");
    try put(ctx, out, "milestone", if (m == .object) try milestone(ctx, r, m) else @as(json.Value, .null));
}

pub fn milestone(ctx: *Ctx, r: repo.Repo, v: json.Value) anyerror!json.Value {
    const id = shape.int(v, "id");
    var out: json.Value = .{ .object = .empty };
    try put(ctx, &out, "id", id);
    try put(ctx, &out, "iid", id);
    try put(ctx, &out, "title", shape.text(v, "title"));
    try put(ctx, &out, "description", shape.text(v, "description"));
    try put(ctx, &out, "state", milestoneState(v));
    const due = try dueOn(ctx, v);
    if (due.len > 0) try put(ctx, &out, "due_date", due) else try put(ctx, &out, "due_date", null);
    const times = [_]Field{ .{ .name = "created_at", .as = .time }, .{ .name = "updated_at", .as = .time } };
    for ((try build(ctx, &times, v)).object.values(), times) |t, f| try put(ctx, &out, f.name, t);
    try put(ctx, &out, "web_url", try r.webUrl(ctx.alloc, "/milestone/{d}", .{id}));
    return out;
}

pub fn milestoneState(v: json.Value) []const u8 {
    return if (std.mem.eql(u8, shape.text(v, "state"), "closed")) "closed" else "active";
}

pub fn dueOn(ctx: *Ctx, v: json.Value) ![]const u8 {
    const unix = term.parseTime(shape.text(v, "due_on")) orelse return "";
    var buf: [16]u8 = undefined;
    return ctx.alloc.dupe(u8, localtime.date(ctx, unix, &buf));
}

pub fn label(ctx: *Ctx, _: repo.Repo, v: json.Value) anyerror!json.Value {
    var out: json.Value = .{ .object = .empty };
    try put(ctx, &out, "id", shape.int(v, "id"));
    try put(ctx, &out, "name", shape.text(v, "name"));
    try put(ctx, &out, "color", try color(ctx, v));
    try put(ctx, &out, "description", shape.text(v, "description"));
    try put(ctx, &out, "archived", shape.on(v, "is_archived"));
    return out;
}

pub fn color(ctx: *Ctx, v: json.Value) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "#{s}", .{std.mem.trimStart(u8, shape.text(v, "color"), "#")});
}

pub fn project(ctx: *Ctx, _: repo.Repo, v: json.Value) anyerror!json.Value {
    var out = try build(ctx, &project_fields, v);
    const owner = shape.text(v, "owner.login");
    try put(ctx, &out, "name_with_namespace", try std.fmt.allocPrint(ctx.alloc, "{s} / {s}", .{ owner, shape.text(v, "name") }));
    var space: json.Value = .{ .object = .empty };
    try put(ctx, &space, "id", shape.int(v, "owner.id"));
    for ([_][]const u8{ "name", "path", "full_path" }) |k| try put(ctx, &space, k, owner);
    try put(ctx, &space, "web_url", shape.text(v, "owner.html_url"));
    try put(ctx, &out, "namespace", space);
    const parent = shape.at(v, "parent");
    if (parent == .object) try put(ctx, &out, "forked_from_project", try project(ctx, undefined, parent));
    return out;
}

pub fn release(ctx: *Ctx, r: repo.Repo, v: json.Value) anyerror!json.Value {
    const tag = shape.text(v, "tag_name");
    var out = try build(ctx, &.{
        .{ .name = "tag_name" },
        .{ .name = "name" },
        .{ .name = "description", .from = "body" },
        .{ .name = "created_at", .as = .time },
        .{ .name = "released_at", .from = "published_at", .as = .time },
        .{ .name = "author", .as = .{ .one = &user } },
    }, v);
    try put(ctx, &out, "upcoming_release", false);
    var links: json.Array = .init(ctx.alloc);
    for (shape.elements(v, "assets")) |a| {
        var link = try build(ctx, &.{
            .{ .name = "id", .as = .int },
            .{ .name = "name" },
            .{ .name = "url", .from = "browser_download_url" },
            .{ .name = "direct_asset_url", .from = "browser_download_url" },
        }, a);
        try put(ctx, &link, "link_type", "other");
        try links.append(link);
    }
    var sources: json.Array = .init(ctx.alloc);
    for ([_][2][]const u8{ .{ "zip", "zipball_url" }, .{ "tar.gz", "tarball_url" } }) |s| {
        if (shape.text(v, s[1]).len == 0) continue;
        var item: json.Value = .{ .object = .empty };
        try put(ctx, &item, "format", s[0]);
        try put(ctx, &item, "url", shape.text(v, s[1]));
        try sources.append(item);
    }
    var assets: json.Value = .{ .object = .empty };
    try put(ctx, &assets, "count", links.items.len + sources.items.len);
    try put(ctx, &assets, "sources", json.Value{ .array = sources });
    try put(ctx, &assets, "links", json.Value{ .array = links });
    try put(ctx, &out, "assets", assets);
    var self: json.Value = .{ .object = .empty };
    try put(ctx, &self, "self", if (shape.text(v, "html_url").len > 0) shape.text(v, "html_url") else try r.webUrl(ctx.alloc, "/releases/tag/{s}", .{tag}));
    try put(ctx, &out, "_links", self);
    return out;
}

pub fn variable(ctx: *Ctx, _: repo.Repo, v: json.Value) anyerror!json.Value {
    var out = try build(ctx, &variable_fields, v);
    try put(ctx, &out, "variable_type", "env_var");
    for ([_][]const u8{ "protected", "masked", "hidden" }) |k| try put(ctx, &out, k, false);
    try put(ctx, &out, "raw", true);
    try put(ctx, &out, "environment_scope", "*");
    try put(ctx, &out, "description", shape.text(v, "description"));
    return out;
}

fn fullName(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    const name = shape.text(v, "full_name");
    return .{ .string = if (name.len > 0) name else shape.text(v, "login") };
}

fn userState(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .string = if (shape.on(v, "prohibit_login")) "blocked" else "active" };
}

pub fn stateOf(v: json.Value) []const u8 {
    if (shape.on(v, "merged")) return "merged";
    return if (std.mem.eql(u8, shape.text(v, "state"), "open")) "opened" else "closed";
}

fn state(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .string = stateOf(v) };
}

pub fn isDraft(v: json.Value) bool {
    const title = shape.text(v, "title");
    return shape.on(v, "draft") or pr.withoutDraftPrefix(title).len != title.len;
}

fn draft(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .bool = isDraft(v) };
}

fn mergeStatus(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    if (shape.on(v, "mergeable")) return .{ .string = "can_be_merged" };
    return .{ .string = if (isDraft(v) or !std.mem.eql(u8, shape.text(v, "state"), "open")) "unchecked" else "cannot_be_merged" };
}

fn dueDate(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    const due = shape.text(v, "due_date");
    return if (due.len < 10) .null else .{ .string = due[0..10] };
}

fn visibility(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .string = if (shape.on(v, "internal")) "internal" else if (shape.on(v, "private")) "private" else "public" };
}

fn canPush(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .bool = !shape.on(v, "read_only") };
}

const statuses = [_][2][]const u8{
    .{ "success", "success" },
    .{ "failure", "failed" },
    .{ "cancelled", "canceled" },
    .{ "skipped", "skipped" },
    .{ "running", "running" },
    .{ "waiting", "pending" },
    .{ "blocked", "created" },
};

pub fn ciWord(status: []const u8) []const u8 {
    for (statuses) |s| if (std.mem.eql(u8, s[0], status)) return s[1];
    return "pending";
}

fn ciStatus(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    return .{ .string = ciWord(shape.text(v, "status")) };
}

fn source(_: Allocator, v: json.Value) Allocator.Error!json.Value {
    const event = if (shape.text(v, "event").len > 0) shape.text(v, "event") else shape.text(v, "trigger_event");
    for ([_][2][]const u8{ .{ "pull_request", "merge_request_event" }, .{ "pull_request_target", "merge_request_event" }, .{ "workflow_dispatch", "web" } }) |s| {
        if (std.mem.eql(u8, s[0], event)) return .{ .string = s[1] };
    }
    return .{ .string = event };
}
