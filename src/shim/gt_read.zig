//! gt's lists and views, answered from the API in gt's JSON shapes. Their
//! text is smith's own: gt documents its text as unstable.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const term = @import("../term.zig");
const output = @import("output.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;
const Field = shape.Field;

const page_flags = output.flags ++ [_][]const u8{ "limit", "page", "host", "user" };
const repo_flags = [_][]const u8{ "repo", "remote" };
const in_repo = page_flags ++ repo_flags;
const view_flags = output.flags ++ repo_flags ++ [_][]const u8{ "host", "user", "web" };

pub const answers = [_]Tool.Answer{
    .{ .path = "issue list", .takes = &(in_repo ++ [_][]const u8{ "assignee", "author", "kind", "label", "mention", "mentions", "milestone", "no-assignee", "search", "state", "web" }), .run = issueList },
    .{ .path = "issue view", .takes = &(view_flags ++ [_][]const u8{"comments"}), .run = issueView },
    .{ .path = "pr list", .takes = &(in_repo ++ [_][]const u8{ "assignee", "author", "base", "draft", "head", "label", "milestone", "no-assignee", "search", "sort", "state", "web" }), .run = pullList },
    .{ .path = "pr view", .takes = &(view_flags ++ [_][]const u8{"comments"}), .run = pullView },
    .{ .path = "release list", .takes = &(in_repo ++ [_][]const u8{ "exclude-drafts", "exclude-pre-releases" }), .run = releaseList },
    .{ .path = "release view", .takes = &view_flags, .run = releaseView },
    .{ .path = "repo list", .takes = &(page_flags ++ [_][]const u8{ "archived", "no-archived", "language", "starred", "topic", "type", "visibility", "watched" }), .run = repoList },
    .{ .path = "repo view", .takes = &view_flags, .run = repoView },
    .{ .path = "label list", .takes = &(in_repo ++ [_][]const u8{ "org", "search", "web" }), .run = labelList },
    .{ .path = "milestone list", .takes = &(in_repo ++ [_][]const u8{"state"}), .run = milestoneList },
    .{ .path = "milestone view", .takes = &(view_flags ++ [_][]const u8{"by-name"}), .run = milestoneView },
    .{ .path = "org list", .takes = &(page_flags ++ [_][]const u8{ "all", "username" }), .run = orgList },
    .{ .path = "ssh-key list", .takes = &page_flags, .run = sshKeyList },
    .{ .path = "gpg-key list", .takes = &page_flags, .run = gpgKeyList },
    .{ .path = "notification list", .takes = &(page_flags ++ [_][]const u8{ "status", "type", "this-repo" }), .run = notificationList },
    .{ .path = "search repo", .takes = &(page_flags ++ [_][]const u8{ "archived", "order", "owner", "private", "sort", "topic", "type" }), .run = searchRepos },
    .{ .path = "secret list", .takes = &(in_repo ++ [_][]const u8{"org"}), .run = secretList },
    .{ .path = "variable list", .takes = &(in_repo ++ [_][]const u8{ "org", "account" }), .run = variableList },
    .{ .path = "variable get", .takes = &(output.flags ++ repo_flags ++ [_][]const u8{ "host", "user", "org", "account" }), .run = variableGet },
};

const label_fields = shape.sorted(&.{
    .{ .name = "color" },
    .{ .name = "description" },
    .{ .name = "exclusive", .as = .boolean },
    .{ .name = "id", .as = .int },
    .{ .name = "is_archived", .as = .boolean },
    .{ .name = "name" },
});

const milestone_ref = shape.sorted(&.{ .{ .name = "id", .as = .int }, .{ .name = "title" } });

const issue_ref = shape.sorted(&.{ .{ .name = "number", .as = .int }, .{ .name = "repository", .from = "repository.full_name" } });

const issue_fields = shape.sorted(&.{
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

const review_fields = shape.sorted(&.{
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
const pull_fields = shape.sorted(&.{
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

const asset_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "digest" },
    .{ .name = "download_count", .as = .int },
    .{ .name = "id", .as = .int },
    .{ .name = "name" },
    .{ .name = "size", .as = .int },
    .{ .name = "url", .as = .{ .with = assetUrl } },
});

const release_fields = shape.sorted(&.{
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

const repository_fields = shape.sorted(&.{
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

const milestone_fields = shape.sorted(&.{
    .{ .name = "closed_issues", .as = .int },
    .{ .name = "description" },
    .{ .name = "due_date", .from = "due_on", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "open_issues", .as = .int },
    .{ .name = "state" },
    .{ .name = "title" },
    .{ .name = "url", .from = "gt_url" },
});

const organization_fields = shape.sorted(&.{
    .{ .name = "description" },
    .{ .name = "full_name" },
    .{ .name = "id", .as = .int },
    .{ .name = "location" },
    .{ .name = "name", .as = .{ .with = organizationName } },
    .{ .name = "repo_admin_change_team_access", .as = .boolean },
    .{ .name = "visibility" },
    .{ .name = "website" },
});

const ssh_key_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "fingerprint" },
    .{ .name = "id", .as = .int },
    .{ .name = "key" },
    .{ .name = "read_only", .as = .boolean },
    .{ .name = "title" },
});

const gpg_key_fields = shape.sorted(&.{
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

const notification_fields = shape.sorted(&.{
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

const secret_fields = shape.sorted(&.{ .{ .name = "created_at", .as = .time }, .{ .name = "description" }, .{ .name = "name" } });

const variable_fields = shape.sorted(&.{ .{ .name = "description" }, .{ .name = "name" }, .{ .name = "value", .from = "data" } });

fn string(s: []const u8) json.Value {
    return .{ .string = s };
}

fn kindOf(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.at(v, "pull_request") == .object) "pull" else "issue");
}

fn issueState(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.on(v, "pull_request.merged")) "merged" else shape.text(v, "state"));
}

fn pullState(_: Allocator, v: json.Value) !json.Value {
    return string(if (shape.on(v, "merged")) "merged" else shape.text(v, "state"));
}

/// A deleted head branch leaves `refs/pull/N/head` as its ref.
fn deletedHead(v: json.Value) bool {
    const ref = shape.text(v, "head.ref");
    return std.mem.startsWith(u8, ref, "refs/pull/") and std.mem.endsWith(u8, ref, "/head");
}

fn headName(v: json.Value) []const u8 {
    if (!deletedHead(v)) return shape.text(v, "head.ref");
    const label = shape.text(v, "head.label");
    const colon = std.mem.indexOfScalar(u8, label, ':') orelse return label;
    return if (colon + 1 < label.len) label[colon + 1 ..] else label;
}

fn headBranch(_: Allocator, v: json.Value) !json.Value {
    return string(headName(v));
}

fn headDeleted(_: Allocator, v: json.Value) !json.Value {
    return .{ .bool = deletedHead(v) and shape.text(v, "head.label").len > 0 };
}

/// A pull request pushed to `refs/for` has no label, and its head is in the
/// base repository; any other without a head repository lost its fork.
fn headRepository(v: json.Value) []const u8 {
    if (shape.at(v, "head.repo") == .object) return shape.text(v, "head.repo.full_name");
    return if (shape.text(v, "head.label").len == 0) shape.text(v, "base.repo.full_name") else "";
}

fn headRepo(_: Allocator, v: json.Value) !json.Value {
    return string(headRepository(v));
}

/// gt links an asset by its UUID, which works for drafts too.
fn assetUrl(alloc: Allocator, v: json.Value) !json.Value {
    const url = shape.text(v, "browser_download_url");
    const uuid = shape.text(v, "uuid");
    var end = std.mem.lastIndexOf(u8, url, "/releases/download/") orelse return string(url);
    if (uuid.len == 0) return string(url);
    for (0..2) |_| end = std.mem.lastIndexOfScalar(u8, url[0..end], '/') orelse return string(url);
    if (std.mem.indexOf(u8, url[0..end], "://") == null) return string(url);
    return string(try std.fmt.allocPrint(alloc, "{s}/attachments/{s}", .{ url[0..end], uuid }));
}

fn originalUrl(alloc: Allocator, v: json.Value) !json.Value {
    const url = shape.text(v, "original_url");
    if (url.len == 0) return .null;
    const start = (std.mem.indexOf(u8, url, "://") orelse return string(url)) + 3;
    const end = std.mem.indexOfScalarPos(u8, url, start, '/') orelse url.len;
    const user = std.mem.lastIndexOfScalar(u8, url[start..end], '@') orelse return string(url);
    return string(try std.mem.concat(alloc, u8, &.{ url[0..start], url[start + user + 1 ..] }));
}

fn parentOf(alloc: Allocator, v: json.Value) Allocator.Error!json.Value {
    const parent = shape.at(v, "parent");
    return if (parent == .object) .{ .object = try shape.build(alloc, repository_fields, parent, null) } else .null;
}

fn organizationName(_: Allocator, v: json.Value) !json.Value {
    const name = shape.text(v, "name");
    return string(if (name.len > 0) name else shape.text(v, "username"));
}

fn subjectType(alloc: Allocator, v: json.Value) !json.Value {
    return string(try std.ascii.allocLowerString(alloc, shape.text(v, "subject.type")));
}

fn subjectNumber(_: Allocator, v: json.Value) !json.Value {
    const kind = shape.text(v, "subject.type");
    if (!std.mem.eql(u8, kind, "Issue") and !std.mem.eql(u8, kind, "Pull")) return .null;
    const url = shape.text(v, "subject.url");
    const n = std.fmt.parseInt(i64, std.fs.path.basenamePosix(url), 10) catch return .null;
    return .{ .integer = n };
}

fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

/// The flag's value when it is one of `allowed`; the first of them when absent.
fn choice(ctx: *Ctx, inv: *const Invocation, name: []const u8, allowed: []const []const u8) ![]const u8 {
    const v = inv.get(name) orelse return allowed[0];
    if (surface.contains(allowed, v)) return v;
    return usage(ctx, "--{s} takes {s}, not \"{s}\"", .{ name, try std.mem.join(ctx.alloc, ", ", allowed), v });
}

/// Every value of a flag that repeats or lists with commas.
fn listed(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, name)) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const one = std.mem.trim(u8, part, " ");
            if (one.len > 0) try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

const Query = struct {
    ctx: *Ctx,
    path: std.ArrayList(u8) = .empty,

    fn init(ctx: *Ctx, comptime fmt: []const u8, args: anytype) !Query {
        var q: Query = .{ .ctx = ctx };
        try q.path.print(ctx.alloc, fmt, args);
        return q;
    }

    fn add(q: *Query, name: []const u8, value: ?[]const u8) !void {
        const v = value orelse return;
        const sep: u8 = if (std.mem.indexOfScalar(u8, q.path.items, '?') == null) '?' else '&';
        try q.path.print(q.ctx.alloc, "{c}{s}={s}", .{ sep, name, try api.escape(q.ctx.alloc, v) });
    }
};

/// What a command prints; made before any request, so a bad field or page
/// number costs none.
const Printer = struct {
    ctx: *Ctx,
    out: ?output.Output,
    limit: u32,
    page: u32,

    fn init(ctx: *Ctx, inv: *const Invocation) !Printer {
        return .{
            .ctx = ctx,
            .out = try output.wanted(ctx, inv),
            .limit = try number(ctx, inv, "limit", 30, 1000),
            .page = try number(ctx, inv, "page", 1, 1_000_000),
        };
    }

    fn number(ctx: *Ctx, inv: *const Invocation, name: []const u8, default: u32, max: u32) !u32 {
        const text = inv.get(name) orelse return default;
        const n = std.fmt.parseInt(u32, text, 10) catch 0;
        if (n < 1 or n > max) return usage(ctx, "--{s} takes a number from 1 to {d}, not \"{s}\"", .{ name, max, text });
        return n;
    }

    fn wants(p: *const Printer, field: []const u8) bool {
        return if (p.out) |*o| o.wants(field) else false;
    }

    fn wantsReviews(p: *const Printer) bool {
        return p.wants("reviews") or p.wants("reviewers") or p.wants("reviewer_teams") or p.wants("review_decision");
    }

    /// The page asked for of the items `keep` accepts, or of all without it.
    fn fetch(p: *const Printer, client: *api.Client, path: []const u8, keep: anytype) ![]const json.Value {
        const upto = std.math.mul(u32, p.limit, p.page) catch return &.{};
        const found = if (@TypeOf(keep) == @TypeOf(null)) try client.listValues(path, upto, null) else try client.listMatching(path, upto, null, keep);
        return window(p, found);
    }

    fn window(p: *const Printer, all: []const json.Value) []const json.Value {
        const start = @min(all.len, @as(usize, p.limit) * (p.page - 1));
        return all[start..@min(all.len, start + p.limit)];
    }

    fn list(p: *const Printer, items: []const json.Value, fields: []const Field, columns: []const []const u8) !u8 {
        const alloc = p.ctx.alloc;
        if (p.out) |*o| {
            var built: std.ArrayList(json.ObjectMap) = .empty;
            for (items) |item| try built.append(alloc, try shape.build(alloc, fields, item, o.fields));
            try o.write(p.ctx, built.items, false);
            return 0;
        }
        var table: term.Table = .{};
        for (items) |item| {
            const built = try shape.build(alloc, fields, item, columns);
            var cells: std.ArrayList(term.Cell) = .empty;
            for (columns) |c| try cells.append(alloc, .{ .text = try plain(alloc, built.get(c).?) });
            try table.add(alloc, cells.items);
        }
        try table.write(p.ctx);
        return 0;
    }

    fn one(p: *const Printer, item: json.Value, fields: []const Field) !u8 {
        const ctx = p.ctx;
        if (p.out) |*o| {
            try o.write(ctx, &.{try shape.build(ctx.alloc, fields, item, o.fields)}, true);
            return 0;
        }
        const built = try shape.build(ctx.alloc, fields, item, null);
        for (built.keys(), built.values()) |name, v| {
            if (std.mem.eql(u8, name, "body")) continue;
            const text = try plain(ctx.alloc, v);
            if (text.len > 0) try ctx.out.print("{s}:\t{s}\n", .{ name, try term.clean(ctx.alloc, text, false) });
        }
        if (built.get("body")) |body| if (body.string.len > 0) try ctx.out.print("\n{s}\n", .{try term.clean(ctx.alloc, body.string, true)});
        return 0;
    }
};

fn plain(alloc: Allocator, v: json.Value) Allocator.Error![]const u8 {
    return switch (v) {
        .null => "",
        .string => |s| s,
        .bool => |b| if (b) "true" else "false",
        .integer => |n| std.fmt.allocPrint(alloc, "{d}", .{n}),
        .array => |list| {
            var parts: std.ArrayList([]const u8) = .empty;
            for (list.items) |item| try parts.append(alloc, try plain(alloc, item));
            return std.mem.join(alloc, ", ", parts.items);
        },
        .object => |o| for ([_][]const u8{ "title", "name", "full_name", "number" }) |key| {
            if (o.get(key)) |named| break plain(alloc, named);
        } else "",
        else => "",
    };
}

/// Prints the page's URL in the browser instead of the answer, for `--web`.
fn web(ctx: *Ctx, inv: *const Invocation, url: []const u8) !bool {
    if (!inv.on("web")) return false;
    try ctx.openBrowser(url);
    return true;
}

fn person(ctx: *Ctx, client: *api.Client, name: ?[]const u8) !?[]const u8 {
    const n = name orelse return null;
    return if (std.mem.eql(u8, n, "@me")) try target.me(ctx, client) else n;
}

const Reference = struct { repo: ?[]const u8 = null, number: u64 };

/// `<number>`, `#<number>` or the URL of an issue or pull request.
fn reference(arg: []const u8) ?Reference {
    const bare = if (std.mem.startsWith(u8, arg, "#")) arg[1..] else arg;
    if (std.fmt.parseInt(u64, bare, 10)) |n| return if (n > 0) .{ .number = n } else null else |_| {}
    if (std.mem.indexOf(u8, arg, "://") == null) return null;
    const url = arg[0 .. std.mem.indexOfAny(u8, arg, "?#") orelse arg.len];
    for ([_][]const u8{ "/issues/", "/pulls/" }) |kind| {
        const i = std.mem.lastIndexOf(u8, url, kind) orelse continue;
        const rest = url[i + kind.len ..];
        const n = std.fmt.parseInt(u64, rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len], 10) catch return null;
        return .{ .repo = url[0..i], .number = n };
    }
    return null;
}

const Unassigned = struct {
    pub fn keep(_: Unassigned, item: json.Value) !bool {
        return shape.elements(item, "assignees").len == 0;
    }
};

fn issueList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    const state = try choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    const kind = try choice(ctx, inv, "kind", &.{ "issues", "pulls", "all" });
    if (inv.given("assignee") and inv.on("no-assignee")) return usage(ctx, "--assignee cannot be combined with --no-assignee", .{});
    if (inv.given("mention") and inv.given("mentions")) return usage(ctx, "--mention and --mentions are the same flag; pass one", .{});
    var t = try target.repository(ctx, inv, null);
    if (try web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/issues", .{}))) return 0;
    var q = try Query.init(ctx, "/repos/{s}/{s}/issues", .{ t.repo.owner, t.repo.name });
    try q.add("state", state);
    if (!std.mem.eql(u8, kind, "all")) try q.add("type", kind);
    try q.add("q", inv.get("search"));
    for ([_][2][]const u8{ .{ "label", "labels" }, .{ "milestone", "milestones" } }) |pair| {
        const values = try listed(ctx, inv, pair[0]);
        if (values.len > 0) try q.add(pair[1], try std.mem.join(ctx.alloc, ",", values));
    }
    try q.add("created_by", try person(ctx, &t.client, inv.get("author")));
    try q.add("assigned_by", try person(ctx, &t.client, inv.get("assignee")));
    try q.add("mentioned_by", try person(ctx, &t.client, inv.get("mention") orelse inv.get("mentions")));
    const items = if (inv.on("no-assignee")) try p.fetch(&t.client, q.path.items, Unassigned{}) else try p.fetch(&t.client, q.path.items, null);
    return p.list(items, issue_fields, &.{ "number", "state", "title", "labels", "updated_at" });
}

fn issueView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    if (inv.on("comments") and p.out != null) return usage(ctx, "--comments cannot be combined with --json, --jq, --template or --csv", .{});
    const ref = reference(inv.arg(0).?) orelse return usage(ctx, "expected an issue number or URL, got \"{s}\"", .{inv.arg(0).?});
    var t = try target.repository(ctx, inv, ref.repo);
    var item = try t.client.getValue(try t.repo.path(ctx.alloc, "/issues/{d}", .{ref.number}));
    if (try web(ctx, inv, shape.text(item, "html_url"))) return 0;
    try dependencies(&p, &t, &item, ref.number);
    const code = try p.one(item, issue_fields);
    if (inv.on("comments")) try comments(ctx, &t, ref.number);
    return code;
}

/// Servers and repositories without dependencies answer 404.
fn dependencies(p: *const Printer, t: *target.Place, item: *json.Value, n: u64) !void {
    const ctx = p.ctx;
    for ([_][2][]const u8{ .{ "blocked_by", "dependencies" }, .{ "blocks", "blocks" } }) |pair| {
        if (!p.wants(pair[0])) continue;
        const path = try t.repo.path(ctx.alloc, "/issues/{d}/{s}", .{ n, pair[1] });
        const probe = try t.client.raw(.GET, path, .{});
        if (probe.status == 404) continue;
        var list: json.Array = .init(ctx.alloc);
        try list.appendSlice(try t.client.listValues(path, std.math.maxInt(u32), null));
        try item.object.put(ctx.alloc, pair[0], .{ .array = list });
    }
}

fn comments(ctx: *Ctx, t: *target.Place, n: u64) !void {
    const path = try t.repo.path(ctx.alloc, "/issues/{d}/comments", .{n});
    const all = try t.client.getValue(path);
    if (all != .array) return;
    for (all.array.items) |c| try ctx.out.print("\n{s}\t{s}\n{s}\n", .{ shape.text(c, "user.login"), shape.text(c, "created_at"), try term.clean(ctx.alloc, shape.text(c, "body"), true) });
}

const PullFilter = struct {
    merged: bool,
    draft: ?bool,
    author: ?[]const u8,
    assignee: ?[]const u8,
    unassigned: bool,
    base: ?[]const u8,
    head: ?[]const u8,
    milestone: ?[]const u8,
    labels: []const []const u8,
    search: ?[]const u8,

    fn any(f: PullFilter) bool {
        return f.merged or f.draft != null or f.author != null or f.assignee != null or f.unassigned or f.base != null or f.head != null or f.milestone != null or f.labels.len > 0 or f.search != null;
    }

    pub fn keep(f: PullFilter, v: json.Value) !bool {
        const eql = std.ascii.eqlIgnoreCase;
        if (f.merged and !shape.on(v, "merged")) return false;
        if (f.draft) |d| if (shape.on(v, "draft") != d) return false;
        if (f.author) |a| if (!eql(shape.text(v, "user.login"), a)) return false;
        if (f.assignee) |a| if (!has(v, "assignees", "login", a)) return false;
        if (f.unassigned and shape.elements(v, "assignees").len > 0) return false;
        if (f.base) |b| if (!std.mem.eql(u8, shape.text(v, "base.ref"), b)) return false;
        if (f.head) |h| {
            const colon = std.mem.indexOfScalar(u8, h, ':');
            if (!std.mem.eql(u8, headName(v), if (colon) |c| h[c + 1 ..] else h)) return false;
            const from = headRepository(v);
            if (colon) |c| if (!eql(from[0 .. std.mem.indexOfScalar(u8, from, '/') orelse from.len], h[0..c])) return false;
        }
        if (f.milestone) |m| {
            const id = std.fmt.parseInt(i64, m, 10) catch null;
            const by_id = if (id) |n| shape.at(v, "milestone") == .object and shape.int(v, "milestone.id") == n else false;
            if (!by_id and !eql(shape.text(v, "milestone.title"), m)) return false;
        }
        for (f.labels) |l| if (!has(v, "labels", "name", l)) return false;
        if (f.search) |s| if (std.ascii.findIgnoreCase(shape.text(v, "title"), s) == null and std.ascii.findIgnoreCase(shape.text(v, "body"), s) == null) return false;
        return true;
    }

    fn has(v: json.Value, list: []const u8, key: []const u8, wanted: []const u8) bool {
        for (shape.elements(v, list)) |item| if (std.ascii.eqlIgnoreCase(shape.text(item, key), wanted)) return true;
        return false;
    }
};

fn pullList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    const state = try choice(ctx, inv, "state", &.{ "open", "closed", "merged", "all" });
    const sorts = [_][]const u8{ "", "oldest", "recentupdate", "recentclose", "leastupdate", "mostcomment", "leastcomment", "priority" };
    const sort = try choice(ctx, inv, "sort", &sorts);
    if (inv.given("assignee") and inv.on("no-assignee")) return usage(ctx, "--assignee cannot be combined with --no-assignee", .{});
    var t = try target.repository(ctx, inv, null);
    if (try web(ctx, inv, try t.repo.webUrl(ctx.alloc, "/pulls", .{}))) return 0;
    const filter: PullFilter = .{
        .merged = std.mem.eql(u8, state, "merged"),
        .draft = if (inv.given("draft")) inv.on("draft") else null,
        .author = try person(ctx, &t.client, inv.get("author")),
        .assignee = try person(ctx, &t.client, inv.get("assignee")),
        .unassigned = inv.on("no-assignee"),
        .base = inv.get("base"),
        .head = inv.get("head"),
        .milestone = inv.get("milestone"),
        .labels = try listed(ctx, inv, "label"),
        .search = inv.get("search"),
    };
    var q = try Query.init(ctx, "/repos/{s}/{s}/pulls", .{ t.repo.owner, t.repo.name });
    try q.add("state", if (filter.merged) "closed" else state);
    if (sort.len > 0) try q.add("sort", sort);
    const items = try ctx.alloc.dupe(json.Value, if (filter.any()) try p.fetch(&t.client, q.path.items, filter) else try p.fetch(&t.client, q.path.items, null));
    // Lists leave out who merged a pull request and its reviews.
    for (items) |*item| {
        const n: u64 = @intCast(shape.int(item.*, "number"));
        if (p.wants("merged_by") and shape.on(item.*, "merged")) item.* = try t.client.getValue(try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}));
        if (p.wantsReviews()) try withReviews(ctx, &t, item, n);
    }
    return p.list(items, pull_fields, &.{ "number", "state", "title", "head", "updated_at" });
}

fn pullView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    if (inv.on("comments") and p.out != null) return usage(ctx, "--comments cannot be combined with --json, --jq, --template or --csv", .{});
    const ref = if (inv.arg(0)) |a| reference(a) else null;
    var t = try target.repository(ctx, inv, if (ref) |r| r.repo else null);
    const n = if (ref) |r| r.number else try pullOfBranch(ctx, &t, inv.arg(0));
    var item = try t.client.getValue(try t.repo.path(ctx.alloc, "/pulls/{d}", .{n}));
    if (try web(ctx, inv, shape.text(item, "html_url"))) return 0;
    try dependencies(&p, &t, &item, n);
    if (p.out == null or p.wantsReviews()) try withReviews(ctx, &t, &item, n);
    const code = try p.one(item, pull_fields);
    if (inv.on("comments")) try comments(ctx, &t, n);
    return code;
}

fn pullOfBranch(ctx: *Ctx, t: *target.Place, named: ?[]const u8) !u64 {
    const branch = named orelse try git.currentBranch(ctx) orelse return usage(ctx, "not on a branch; name a pull request", .{});
    const filter: PullFilter = .{ .merged = false, .draft = null, .author = null, .assignee = null, .unassigned = false, .base = null, .head = branch, .milestone = null, .labels = &.{}, .search = null };
    const path = try t.repo.path(ctx.alloc, "/pulls", .{});
    for ([_][]const u8{ "?state=open", "?state=closed" }) |state| {
        const found = try t.client.listMatching(try std.mem.concat(ctx.alloc, u8, &.{ path, state }), 2, null, filter);
        if (found.len > 1 and std.mem.eql(u8, state, "?state=open")) return ctx.fail("several open pull requests come from {s}; name one by number", .{branch});
        if (found.len > 0) return @intCast(shape.int(found[0], "number"));
    }
    return ctx.fail("no pull request for branch {s}", .{branch});
}

/// Fills in what gt works out from the reviews: who is still asked, which
/// reviews were submitted, and the decision they add up to.
fn withReviews(ctx: *Ctx, t: *target.Place, item: *json.Value, n: u64) !void {
    const alloc = ctx.alloc;
    const all = try alloc.dupe(json.Value, try t.client.listValues(try t.repo.path(alloc, "/pulls/{d}/reviews", .{n}), std.math.maxInt(u32), null));
    var submitted: json.Array = .init(alloc);
    var teams: json.Array = .init(alloc);
    for (all) |r| {
        const state = shape.text(r, "state");
        const author = shape.text(r, "user.login");
        const asked = std.mem.eql(u8, state, "REQUEST_REVIEW");
        if (author.len > 0 and !asked and !std.mem.eql(u8, state, "PENDING")) try submitted.append(r);
        const team = shape.at(r, "team");
        if (author.len == 0 and asked and team == .object) {
            for (teams.items) |seen| {
                if (std.mem.eql(u8, shape.text(seen, "name"), shape.text(team, "name"))) break;
            } else try teams.append(team);
        }
    }
    std.mem.sort(json.Value, all, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return shape.int(a, "id") < shape.int(b, "id");
        }
    }.before);
    const latest = try latestReviews(alloc, all, false);
    const decisive = try latestReviews(alloc, all, true);
    var asked: json.Array = .init(alloc);
    var requested = teams.items.len > 0;
    var approved = false;
    var changes = false;
    var official: i64 = 0;
    var fresh: i64 = 0;
    for (latest) |last| {
        if (std.mem.eql(u8, shape.text(last, "state"), "REQUEST_REVIEW")) try asked.append(shape.at(last, "user"));
        const r = for (decisive) |d| {
            if (std.mem.eql(u8, shape.text(d, "user.login"), shape.text(last, "user.login"))) break d;
        } else last;
        if (shape.on(r, "dismissed")) continue;
        const state = shape.text(r, "state");
        if (std.mem.eql(u8, state, "REQUEST_CHANGES")) changes = true;
        if (std.mem.eql(u8, state, "REQUEST_REVIEW")) requested = true;
        if (std.mem.eql(u8, state, "APPROVED")) {
            approved = true;
            if (shape.on(r, "official")) {
                official += 1;
                if (!shape.on(r, "stale")) fresh += 1;
            }
        }
    }
    var decision: []const u8 = if (changes) "changes_requested" else if (approved) "approved" else if (requested) "review_required" else "";
    if (!changes and !std.mem.eql(u8, decision, "review_required")) if (try shortOfApprovals(ctx, t, shape.text(item.*, "base.ref"), official, fresh)) {
        decision = "review_required";
    };
    try item.object.put(alloc, "gt_reviews", .{ .array = submitted });
    try item.object.put(alloc, "gt_decision", string(decision));
    try item.object.put(alloc, "requested_reviewers", .{ .array = asked });
    try item.object.put(alloc, "requested_reviewers_teams", .{ .array = teams });
}

/// Each reviewer's last review, in the order they first appeared.
fn latestReviews(alloc: Allocator, reviews: []const json.Value, skip_comments: bool) ![]const json.Value {
    var latest: std.ArrayList(json.Value) = .empty;
    next: for (reviews) |r| {
        const author = shape.text(r, "user.login");
        const state = shape.text(r, "state");
        if (author.len == 0 or std.mem.eql(u8, state, "PENDING")) continue;
        if (skip_comments and std.mem.eql(u8, state, "COMMENT")) continue;
        for (latest.items) |*l| if (std.mem.eql(u8, shape.text(l.*, "user.login"), author)) {
            l.* = r;
            continue :next;
        };
        try latest.append(alloc, r);
    }
    return latest.items;
}

fn shortOfApprovals(ctx: *Ctx, t: *target.Place, base: []const u8, official: i64, fresh: i64) !bool {
    if (base.len == 0) return false;
    const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, base)}), .{});
    if (!r.ok()) return false;
    const branch = try t.client.parseValue(r.body);
    const required = shape.int(branch, "required_approvals");
    if (official < required) return true;
    const rule = shape.text(branch, "effective_branch_protection_name");
    if (fresh >= required or rule.len == 0) return false;
    const protection = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/branch_protections/{s}", .{try api.escape(ctx.alloc, rule)}), .{});
    return protection.ok() and shape.on(try t.client.parseValue(protection.body), "ignore_stale_approvals");
}

const ReleaseFilter = struct {
    drafts: bool,
    pre: bool,

    pub fn keep(f: ReleaseFilter, v: json.Value) !bool {
        return (f.drafts or !shape.on(v, "draft")) and (f.pre or !shape.on(v, "prerelease"));
    }
};

fn releaseList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const path = try t.repo.path(ctx.alloc, "/releases", .{});
    const filter: ReleaseFilter = .{ .drafts = !inv.on("exclude-drafts"), .pre = !inv.on("exclude-pre-releases") };
    const items = if (filter.drafts and filter.pre) try p.fetch(&t.client, path, null) else try p.fetch(&t.client, path, filter);
    return p.list(items, release_fields, &.{ "tag", "title", "draft", "prerelease", "published_at" });
}

fn releaseView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const path = if (inv.arg(0)) |tag| try t.repo.path(ctx.alloc, "/releases/tags/{s}", .{try api.escape(ctx.alloc, tag)}) else try t.repo.path(ctx.alloc, "/releases/latest", .{});
    const item = try t.client.getValue(path);
    if (try web(ctx, inv, shape.text(item, "html_url"))) return 0;
    return p.one(item, release_fields);
}

const RepoFilter = struct {
    archived: ?bool,
    kind: ?[]const u8,
    language: ?[]const u8,
    topics: []const []const u8,
    visibility: ?[]const u8,

    fn any(f: RepoFilter) bool {
        return f.archived != null or f.kind != null or f.language != null or f.topics.len > 0 or f.visibility != null;
    }

    pub fn keep(f: RepoFilter, v: json.Value) !bool {
        const eql = std.ascii.eqlIgnoreCase;
        if (f.archived) |a| if (shape.on(v, "archived") != a) return false;
        if (f.language) |l| if (!eql(shape.text(v, "language"), l)) return false;
        if (f.kind) |k| {
            const fork = shape.on(v, "fork");
            const mirror = shape.on(v, "mirror");
            if (std.mem.eql(u8, k, "fork") and !fork) return false;
            if (std.mem.eql(u8, k, "mirror") and !mirror) return false;
            if (std.mem.eql(u8, k, "source") and (fork or mirror)) return false;
        }
        if (f.visibility) |wanted| {
            const is = if (shape.on(v, "internal")) "internal" else if (shape.on(v, "private")) "private" else "public";
            if (!std.mem.eql(u8, is, wanted)) return false;
        }
        for (f.topics) |t| {
            for (shape.elements(v, "topics")) |have| {
                if (have == .string and eql(have.string, t)) break;
            } else return false;
        }
        return true;
    }
};

fn repoList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    if (inv.on("starred") and inv.on("watched")) return usage(ctx, "--starred cannot be combined with --watched", .{});
    if (inv.on("archived") and inv.on("no-archived")) return usage(ctx, "--archived cannot be combined with --no-archived", .{});
    const mine = inv.on("starred") or inv.on("watched");
    if (inv.arg(0) != null and mine) return usage(ctx, "--starred and --watched list your own; leave out the owner", .{});
    const filter: RepoFilter = .{
        .archived = if (inv.on("archived")) true else if (inv.on("no-archived")) false else null,
        .kind = if (inv.given("type")) try choice(ctx, inv, "type", &.{ "fork", "source", "mirror" }) else null,
        .language = inv.get("language"),
        .topics = try listed(ctx, inv, "topic"),
        .visibility = if (inv.given("visibility")) try choice(ctx, inv, "visibility", &.{ "public", "internal", "private" }) else null,
    };
    var client = try target.server(ctx, inv);
    const path = if (inv.arg(0)) |owner| owned: {
        const name = try api.escape(ctx.alloc, owner);
        const org = try client.raw(.GET, try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}", .{name}), .{});
        break :owned try std.fmt.allocPrint(ctx.alloc, "/{s}/{s}/repos", .{ if (org.ok()) "orgs" else "users", name });
    } else if (inv.on("starred")) "/user/starred" else if (inv.on("watched")) "/user/subscriptions" else "/user/repos";
    const items = if (filter.any()) try p.fetch(&client, path, filter) else try p.fetch(&client, path, null);
    return p.list(items, repository_fields, &.{ "full_name", "description", "updated_at" });
}

fn repoView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, inv.arg(0));
    const item = try t.client.getValue(try t.repo.path(ctx.alloc, "", .{}));
    if (try web(ctx, inv, shape.text(item, "html_url"))) return 0;
    return p.one(item, repository_fields);
}

const LabelFilter = struct {
    text: []const u8,

    pub fn keep(f: LabelFilter, v: json.Value) !bool {
        return std.ascii.findIgnoreCase(shape.text(v, "name"), f.text) != null or std.ascii.findIgnoreCase(shape.text(v, "description"), f.text) != null;
    }
};

fn labelList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var client: api.Client = undefined;
    var path: []const u8 = undefined;
    var page: []const u8 = undefined;
    if (inv.get("org")) |org| {
        if (inv.given("repo")) return usage(ctx, "--org cannot be combined with --repo", .{});
        client = try target.server(ctx, inv);
        path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{try api.escape(ctx.alloc, org)});
        page = try std.fmt.allocPrint(ctx.alloc, "{s}/org/{s}/settings/labels", .{ try client.host.webBase(ctx.alloc), org });
    } else {
        const t = try target.repository(ctx, inv, null);
        client = t.client;
        path = try t.repo.path(ctx.alloc, "/labels", .{});
        page = try t.repo.webUrl(ctx.alloc, "/labels", .{});
    }
    if (try web(ctx, inv, page)) return 0;
    const items = if (inv.get("search")) |s| try p.fetch(&client, path, LabelFilter{ .text = s }) else try p.fetch(&client, path, null);
    return p.list(items, label_fields, &.{ "id", "name", "color", "description" });
}

/// The API leaves out a milestone's page.
fn milestonePage(ctx: *Ctx, t: *const target.Place, item: *json.Value) !void {
    if (item.* != .object) return;
    try item.object.put(ctx.alloc, "gt_url", string(try t.repo.webUrl(ctx.alloc, "/milestone/{d}", .{shape.int(item.*, "id")})));
}

fn milestoneList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    const state = try choice(ctx, inv, "state", &.{ "open", "closed", "all" });
    var t = try target.repository(ctx, inv, null);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&t.client, try t.repo.path(ctx.alloc, "/milestones?state={s}", .{state}), null));
    for (items) |*item| try milestonePage(ctx, &t, item);
    return p.list(items, milestone_fields, &.{ "id", "title", "state", "open_issues", "closed_issues", "due_date" });
}

fn milestoneView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    const wanted = inv.arg(0).?;
    var t = try target.repository(ctx, inv, null);
    var item: json.Value = .null;
    if (!inv.on("by-name")) if (std.fmt.parseInt(u64, wanted, 10)) |id| {
        const path = try t.repo.path(ctx.alloc, "/milestones/{d}", .{id});
        const r = try t.client.raw(.GET, path, .{});
        if (r.ok()) item = try t.client.parseValue(r.body) else if (r.status != 404) return t.client.failStatus(.GET, path, r);
    } else |_| {};
    if (item == .null) {
        for (try t.client.listValues(try t.repo.path(ctx.alloc, "/milestones?state=all", .{}), std.math.maxInt(u32), null)) |m| {
            if (!std.ascii.eqlIgnoreCase(shape.text(m, "title"), wanted)) continue;
            if (item != .null) return ctx.fail("several milestones are titled \"{s}\"; use the ID", .{wanted});
            item = m;
        }
        if (item == .null) return ctx.fail("milestone \"{s}\" was not found", .{wanted});
    }
    try milestonePage(ctx, &t, &item);
    if (try web(ctx, inv, shape.text(item, "gt_url"))) return 0;
    return p.one(item, milestone_fields);
}

fn orgList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    if (inv.on("all") and inv.given("username")) return usage(ctx, "--all cannot be combined with --username", .{});
    var client = try target.server(ctx, inv);
    const path = if (inv.get("username")) |u| try std.fmt.allocPrint(ctx.alloc, "/users/{s}/orgs", .{try api.escape(ctx.alloc, u)}) else if (inv.on("all")) "/orgs" else "/user/orgs";
    return p.list(try p.fetch(&client, path, null), organization_fields, &.{ "name", "full_name", "visibility", "description" });
}

fn sshKeyList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/user/keys", null), ssh_key_fields, &.{ "id", "title", "fingerprint", "created_at" });
}

fn gpgKeyList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    return p.list(try p.fetch(&client, "/user/gpg_keys", null), gpg_key_fields, &.{ "id", "key_id", "emails", "created_at", "expires_at" });
}

fn notificationList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    const given = try listed(ctx, inv, "status");
    const statuses: []const []const u8 = if (given.len > 0) given else &.{ "unread", "pinned" };
    for (statuses) |s| if (!surface.contains(&.{ "unread", "read", "pinned" }, s)) return usage(ctx, "--status takes unread, read, pinned, not \"{s}\"", .{s});
    const types = try listed(ctx, inv, "type");
    for (types) |s| if (!surface.contains(&.{ "issue", "pull", "commit", "repository" }, s)) return usage(ctx, "--type takes issue, pull, commit, repository, not \"{s}\"", .{s});
    var client: api.Client = undefined;
    var q: Query = undefined;
    if (inv.on("this-repo")) {
        const t = try target.repository(ctx, inv, null);
        client = t.client;
        q = try .init(ctx, "/repos/{s}/{s}/notifications", .{ t.repo.owner, t.repo.name });
    } else {
        client = try target.server(ctx, inv);
        q = try .init(ctx, "/notifications", .{});
    }
    for (statuses) |s| try q.add("status-types", s);
    for (types) |s| try q.add("subject-type", s);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&client, q.path.items, null));
    const host = try client.host.webBase(ctx.alloc);
    const user = try target.me(ctx, &client);
    for (items) |*item| if (item.* == .object) {
        try item.object.put(ctx.alloc, "gt_host", string(host));
        try item.object.put(ctx.alloc, "gt_user", string(user));
    };
    return p.list(items, notification_fields, &.{ "id", "repository", "type", "state", "title" });
}

fn searchRepos(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    if (inv.given("order") and !inv.given("sort")) return usage(ctx, "--order requires --sort", .{});
    var q = try Query.init(ctx, "/repos/search", .{});
    try q.add("q", try std.mem.join(ctx.alloc, " ", inv.positionals));
    try q.add("includeDesc", "true");
    if (inv.on("topic")) try q.add("topic", "true");
    if (inv.given("private")) try q.add("is_private", if (inv.on("private")) "true" else "false");
    if (inv.given("archived")) try q.add("archived", if (inv.on("archived")) "true" else "false");
    if (inv.given("type")) try q.add("mode", try choice(ctx, inv, "type", &.{ "fork", "source", "mirror" }));
    if (inv.given("sort")) {
        try q.add("sort", try choice(ctx, inv, "sort", &.{ "alpha", "created", "updated", "size", "stars", "forks", "id" }));
        try q.add("order", try choice(ctx, inv, "order", &.{ "asc", "desc" }));
    }
    var client = try target.server(ctx, inv);
    if (inv.get("owner")) |owner| {
        const user = try client.getValue(try std.fmt.allocPrint(ctx.alloc, "/users/{s}", .{try api.escape(ctx.alloc, owner)}));
        try q.add("uid", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(user, "id")}));
        try q.add("exclusive", "true");
    }
    if (!inv.given("sort")) {
        const user = try client.getValue("/user");
        try q.add("priority_owner_id", try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(user, "id")}));
    }
    const upto = std.math.mul(u32, p.limit, p.page) catch return usage(ctx, "--page is too large", .{});
    return p.list(p.window(try client.listValues(q.path.items, upto, "data")), repository_fields, &.{ "full_name", "description", "updated_at" });
}

const Scope = struct { client: api.Client, path: []const u8 };

fn actionsScope(ctx: *Ctx, inv: *const Invocation, comptime what: []const u8) !Scope {
    if (inv.given("org") and inv.given("repo")) return usage(ctx, "--org cannot be combined with --repo", .{});
    if (inv.on("account")) {
        if (inv.given("org") or inv.given("repo")) return usage(ctx, "--account cannot be combined with --org or --repo", .{});
        return .{ .client = try target.server(ctx, inv), .path = "/user/actions/" ++ what };
    }
    if (inv.get("org")) |org| return .{
        .client = try target.server(ctx, inv),
        .path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/actions/" ++ what, .{try api.escape(ctx.alloc, org)}),
    };
    const t = try target.repository(ctx, inv, null);
    return .{ .client = t.client, .path = try t.repo.path(ctx.alloc, "/actions/" ++ what, .{}) };
}

fn secretList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "secrets");
    return p.list(try p.fetch(&s.client, s.path, null), secret_fields, &.{ "name", "created_at" });
}

fn variableList(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "variables");
    return p.list(try p.fetch(&s.client, s.path, null), variable_fields, &.{ "name", "value" });
}

fn variableGet(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try Printer.init(ctx, inv);
    var s = try actionsScope(ctx, inv, "variables");
    const item = try s.client.getValue(try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ s.path, try api.escape(ctx.alloc, inv.arg(0).?) }));
    if (p.out != null) return p.one(item, variable_fields);
    try ctx.out.print("{s}\n", .{shape.text(item, "data")});
    return 0;
}

/// Compile-time check that every field gt prints for a command has a source.
fn covers(comptime path: []const u8, comptime fields: []const Field) void {
    @setEvalBranchQuota(200_000);
    const recorded: surface.Surface = @import("gt.zon");
    for (recorded.find(path).?.json) |name| if (!shape.has(fields, name)) @compileError(path ++ " lacks " ++ name);
}

comptime {
    covers("issue list", issue_fields);
    covers("issue view", issue_fields);
    covers("pr list", pull_fields);
    covers("pr view", pull_fields);
    covers("release list", release_fields);
    covers("release view", release_fields);
    covers("repo list", repository_fields);
    covers("repo view", repository_fields);
    covers("label list", label_fields);
    covers("milestone list", milestone_fields);
    covers("milestone view", milestone_fields);
    covers("org list", organization_fields);
    covers("ssh-key list", ssh_key_fields);
    covers("gpg-key list", gpg_key_fields);
    covers("notification list", notification_fields);
    covers("search repo", repository_fields);
    covers("secret list", secret_fields);
    covers("variable list", variable_fields);
    covers("variable get", variable_fields);
}
