//! gt's JSON objects.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const shape = @import("shape.zig");
const Field = shape.Field;

pub const label_fields = shape.sorted(&.{
    .{ .name = "color" },
    .{ .name = "description" },
    .{ .name = "exclusive", .as = .boolean },
    .{ .name = "id", .as = .int },
    .{ .name = "is_archived", .as = .boolean },
    .{ .name = "name" },
});

pub const milestone_ref = shape.sorted(&.{ .{ .name = "id", .as = .int }, .{ .name = "title" } });

pub const issue_ref = shape.sorted(&.{ .{ .name = "number", .as = .int }, .{ .name = "repository", .from = "repository.full_name" } });

pub const issue_fields = shape.sorted(&.{
    .{ .name = "assignees", .as = .{ .each = "login" } },
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "blocked_by", .as = .{ .many = issue_ref } },
    .{ .name = "blocks", .as = .{ .many = issue_ref } },
    .{ .name = "body" },
    .{ .name = "comments", .as = .int },
    .{ .name = "created_at", .as = .time },
    .{ .name = "due_date", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "kind", .as = .{ .with = kindOf } },
    .{ .name = "labels", .as = .{ .many = label_fields } },
    .{ .name = "locked", .from = "is_locked", .as = .boolean },
    .{ .name = "milestone", .as = .{ .one = milestone_ref } },
    .{ .name = "number", .as = .int },
    .{ .name = "ref" },
    .{ .name = "state", .as = .{ .with = issueState } },
    .{ .name = "title" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
});

pub const review_fields = shape.sorted(&.{
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "body" },
    .{ .name = "comments_count", .as = .int },
    .{ .name = "commit", .from = "commit_id" },
    .{ .name = "dismissed", .as = .boolean },
    .{ .name = "id", .as = .int },
    .{ .name = "official", .as = .boolean },
    .{ .name = "stale", .as = .boolean },
    .{ .name = "state" },
    .{ .name = "submitted_at", .as = .time },
    .{ .name = "team", .from = "team.name" },
    .{ .name = "url", .from = "html_url", .as = .text_or_null },
});

/// `gt_reviews` and `gt_decision` are put on the API's object by `withReviews`.
pub const pull_fields = shape.sorted(&.{
    .{ .name = "additions", .as = .int_or_null },
    .{ .name = "assignees", .as = .{ .each = "login" } },
    .{ .name = "author", .from = "user", .as = .login },
    .{ .name = "auto_merge", .as = .nothing },
    .{ .name = "base", .from = "base.ref" },
    .{ .name = "blocked_by", .as = .{ .many = issue_ref } },
    .{ .name = "blocks", .as = .{ .many = issue_ref } },
    .{ .name = "body" },
    .{ .name = "changed_files", .as = .int_or_null },
    .{ .name = "comments", .as = .int },
    .{ .name = "created_at", .as = .time },
    .{ .name = "deletions", .as = .int_or_null },
    .{ .name = "draft", .as = .boolean },
    .{ .name = "due_date", .as = .time },
    .{ .name = "head", .as = .{ .with = headBranch } },
    .{ .name = "head_remote_deleted", .as = .{ .with = headDeleted } },
    .{ .name = "head_repo", .as = .{ .with = headRepo } },
    .{ .name = "head_sha", .from = "head.sha" },
    .{ .name = "id", .as = .int },
    .{ .name = "labels", .as = .{ .many = label_fields } },
    .{ .name = "locked", .from = "is_locked", .as = .boolean },
    .{ .name = "merge_commit_sha", .as = .text_or_null },
    .{ .name = "mergeable", .as = .boolean },
    .{ .name = "mergeable_state", .as = .text_or_null },
    .{ .name = "merged", .as = .boolean },
    .{ .name = "merged_at", .as = .time },
    .{ .name = "merged_by", .as = .login_or_null },
    .{ .name = "milestone", .as = .{ .one = milestone_ref } },
    .{ .name = "number", .as = .int },
    .{ .name = "pinned", .from = "pin_order", .as = .positive },
    .{ .name = "review_decision", .from = "gt_decision" },
    .{ .name = "reviewer_teams", .from = "requested_reviewers_teams", .as = .{ .each = "name" } },
    .{ .name = "reviewers", .from = "requested_reviewers", .as = .{ .each = "login" } },
    .{ .name = "reviews", .from = "gt_reviews", .as = .{ .many = review_fields } },
    .{ .name = "state", .as = .{ .with = pullState } },
    .{ .name = "title" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
});

pub const asset_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "digest" },
    .{ .name = "download_count", .as = .int },
    .{ .name = "id", .as = .int },
    .{ .name = "name" },
    .{ .name = "size", .as = .int },
    .{ .name = "url", .as = .{ .with = assetUrl } },
});

pub const release_fields = shape.sorted(&.{
    .{ .name = "assets", .as = .{ .many = asset_fields } },
    .{ .name = "author", .as = .login },
    .{ .name = "body" },
    .{ .name = "created_at", .as = .time },
    .{ .name = "draft", .as = .boolean },
    .{ .name = "id", .as = .int },
    .{ .name = "prerelease", .as = .boolean },
    .{ .name = "published_at", .as = .time },
    .{ .name = "tag", .from = "tag_name" },
    .{ .name = "target", .from = "target_commitish" },
    .{ .name = "title", .from = "name" },
    .{ .name = "url", .from = "html_url" },
});

pub const repository_fields = shape.sorted(&.{
    .{ .name = "actions_enabled", .from = "has_actions", .as = .boolean },
    .{ .name = "archived", .as = .boolean },
    .{ .name = "clone_url" },
    .{ .name = "default_branch" },
    .{ .name = "description" },
    .{ .name = "empty", .as = .boolean },
    .{ .name = "fork", .as = .boolean },
    .{ .name = "forks_count", .as = .int },
    .{ .name = "full_name" },
    .{ .name = "id", .as = .int },
    .{ .name = "internal", .as = .boolean },
    .{ .name = "language" },
    .{ .name = "mirror", .as = .boolean },
    .{ .name = "mirror_interval", .as = .text_or_null },
    .{ .name = "name" },
    .{ .name = "open_issues_count", .as = .int },
    .{ .name = "open_pr_count", .from = "open_pr_counter", .as = .int },
    .{ .name = "original_url", .as = .{ .with = originalUrl } },
    .{ .name = "parent", .as = .{ .with = parentOf } },
    .{ .name = "private", .as = .boolean },
    .{ .name = "ssh_url" },
    .{ .name = "stars_count", .as = .int },
    .{ .name = "template", .as = .boolean },
    .{ .name = "topics", .as = .strings },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "html_url" },
    .{ .name = "website" },
});

pub const milestone_fields = shape.sorted(&.{
    .{ .name = "closed_issues", .as = .int },
    .{ .name = "description" },
    .{ .name = "due_date", .from = "due_on", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "open_issues", .as = .int },
    .{ .name = "state" },
    .{ .name = "title" },
    .{ .name = "url", .from = "gt_url" },
});

pub const organization_fields = shape.sorted(&.{
    .{ .name = "description" },
    .{ .name = "full_name" },
    .{ .name = "id", .as = .int },
    .{ .name = "location" },
    .{ .name = "name", .as = .{ .with = organizationName } },
    .{ .name = "repo_admin_change_team_access", .as = .boolean },
    .{ .name = "visibility" },
    .{ .name = "website" },
});

pub const ssh_key_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "fingerprint" },
    .{ .name = "id", .as = .int },
    .{ .name = "key" },
    .{ .name = "read_only", .as = .boolean },
    .{ .name = "title" },
});

pub const gpg_key_fields = shape.sorted(&.{
    .{ .name = "can_certify", .as = .boolean },
    .{ .name = "can_encrypt_comms", .as = .boolean },
    .{ .name = "can_encrypt_storage", .as = .boolean },
    .{ .name = "can_sign", .as = .boolean },
    .{ .name = "created_at", .as = .time },
    .{ .name = "emails", .as = .{ .many = shape.sorted(&.{ .{ .name = "email" }, .{ .name = "verified", .as = .boolean } }) } },
    .{ .name = "expires_at", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "key_id" },
    .{ .name = "primary_key_id" },
    .{ .name = "public_key" },
    .{ .name = "subkeys", .as = .{ .each = "key_id" } },
    .{ .name = "verified", .as = .boolean },
});

pub const notification_fields = shape.sorted(&.{
    .{ .name = "host", .from = "gt_host" },
    .{ .name = "id", .as = .int },
    .{ .name = "number", .as = .{ .with = subjectNumber } },
    .{ .name = "pinned", .as = .boolean },
    .{ .name = "repository", .from = "repository.full_name" },
    .{ .name = "state", .from = "subject.state" },
    .{ .name = "title", .from = "subject.title" },
    .{ .name = "type", .as = .{ .with = subjectType } },
    .{ .name = "unread", .as = .boolean },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "subject.html_url" },
    .{ .name = "user", .from = "gt_user" },
});

pub const secret_fields = shape.sorted(&.{ .{ .name = "created_at", .as = .time }, .{ .name = "description" }, .{ .name = "name" } });

pub const variable_fields = shape.sorted(&.{ .{ .name = "description" }, .{ .name = "name" }, .{ .name = "value", .from = "data" } });

pub fn string(s: []const u8) json.Value {
    return .{ .string = s };
}

pub fn kindOf(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.at(v, "pull_request") == .object) "pull" else "issue");
}

pub fn issueState(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.on(v, "pull_request.merged")) "merged" else shape.text(v, "state"));
}

pub fn pullState(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.on(v, "merged")) "merged" else shape.text(v, "state"));
}

/// A deleted head branch leaves `refs/pull/N/head` as its ref.
pub fn deletedHead(v: json.Value) bool {
    const ref = shape.text(v, "head.ref");
    return std.mem.startsWith(u8, ref, "refs/pull/") and std.mem.endsWith(u8, ref, "/head");
}

pub fn headName(v: json.Value) []const u8 {
    if (!deletedHead(v)) return shape.text(v, "head.ref");
    const label = shape.text(v, "head.label");
    const colon = std.mem.indexOfScalar(u8, label, ':') orelse return label;
    return if (colon + 1 < label.len) label[colon + 1 ..] else label;
}

pub fn headBranch(_: Allocator, v: json.Value) !json.Value {
    return string(headName(v));
}

pub fn headDeleted(_: Allocator, v: json.Value) !json.Value {
    return .{ .bool = deletedHead(v) and shape.text(v, "head.label").len > 0 };
}

/// A pull request pushed to `refs/for` has no label, and its head is in the
/// base repository; any other without a head repository lost its fork.
pub fn headRepository(v: json.Value) []const u8 {
    if (shape.at(v, "head.repo") == .object) return shape.text(v, "head.repo.full_name");
    return if (shape.text(v, "head.label").len == 0) shape.text(v, "base.repo.full_name") else "";
}

pub fn headRepo(_: Allocator, v: json.Value) !json.Value {
    return string(headRepository(v));
}

/// gt links an asset by its UUID, which works for drafts too.
pub fn assetUrl(alloc: Allocator, v: json.Value) !json.Value {
    const url = shape.text(v, "browser_download_url");
    const uuid = shape.text(v, "uuid");
    var end = std.mem.lastIndexOf(u8, url, "/releases/download/") orelse return string(url);
    if (uuid.len == 0) return string(url);
    for (0..2) |_| end = std.mem.lastIndexOfScalar(u8, url[0..end], '/') orelse return string(url);
    if (std.mem.indexOf(u8, url[0..end], "://") == null) return string(url);
    return string(try std.fmt.allocPrint(alloc, "{s}/attachments/{s}", .{ url[0..end], uuid }));
}

pub fn originalUrl(alloc: Allocator, v: json.Value) !json.Value {
    const url = shape.text(v, "original_url");
    if (url.len == 0) return .null;
    const start = (std.mem.indexOf(u8, url, "://") orelse return string(url)) + 3;
    const end = std.mem.indexOfScalarPos(u8, url, start, '/') orelse url.len;
    const user = std.mem.lastIndexOfScalar(u8, url[start..end], '@') orelse return string(url);
    return string(try std.mem.concat(alloc, u8, &.{ url[0..start], url[start + user + 1 ..] }));
}

pub fn parentOf(alloc: Allocator, v: json.Value) Allocator.Error!json.Value {
    const parent = shape.at(v, "parent");
    return if (parent == .object) .{ .object = try shape.build(alloc, repository_fields, parent, null) } else .null;
}

pub fn organizationName(_: Allocator, v: json.Value) !json.Value {
    const name = shape.text(v, "name");
    return string(if (name.len > 0) name else shape.text(v, "username"));
}

pub fn subjectType(alloc: Allocator, v: json.Value) !json.Value {
    return string(try std.ascii.allocLowerString(alloc, shape.text(v, "subject.type")));
}

pub fn subjectNumber(_: Allocator, v: json.Value) !json.Value {
    const kind = shape.text(v, "subject.type");
    if (!std.mem.eql(u8, kind, "Issue") and !std.mem.eql(u8, kind, "Pull")) return .null;
    const url = shape.text(v, "subject.url");
    const n = std.fmt.parseInt(i64, std.fs.path.basenamePosix(url), 10) catch return .null;
    return .{ .integer = n };
}
