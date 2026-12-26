//! gt's commits: listing, reading, comparing, and what CI said of them.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const code = @import("gt_code.zig");
const common = @import("gt_common.zig");
const diffs = @import("gt_pull_diff.zig");
const read = @import("gt_read.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

const place_flags = common.repo_flags ++ [_][]const u8{ "host", "user" };

pub const answers = [_]Tool.Answer{
    .{ .path = "commit list", .takes = &(common.in_repo ++ [_][]const u8{ "not", "path" }), .run = list },
    .{ .path = "commit view", .takes = &common.view_flags, .run = view },
    .{ .path = "commit diff", .takes = &(place_flags ++ diffs.flags ++ [_][]const u8{ "patch", "web" }), .run = diff },
    .{ .path = "commit compare", .takes = &common.write_flags, .run = compare },
    .{ .path = "commit status", .takes = &common.write_flags, .run = status },
    .{ .path = "commit pr", .takes = &common.write_flags, .run = pull },
};

pub const refusals = [_]Tool.Refusal{};

const commit_fields = shape.sorted(&.{
    .{ .name = "additions", .from = "stats.additions", .as = .int },
    .{ .name = "author", .from = "commit.author.name" },
    .{ .name = "author_email", .from = "commit.author.email" },
    .{ .name = "author_login", .from = "author", .as = .login_or_null },
    .{ .name = "authored_at", .from = "commit.author.date", .as = .time },
    .{ .name = "committed_at", .from = "commit.committer.date", .as = .time },
    .{ .name = "committer", .from = "commit.committer.name" },
    .{ .name = "committer_email", .from = "commit.committer.email" },
    .{ .name = "committer_login", .from = "committer", .as = .login_or_null },
    .{ .name = "deletions", .from = "stats.deletions", .as = .int },
    .{ .name = "files", .as = .{ .each = "filename" } },
    .{ .name = "message", .from = "commit.message" },
    .{ .name = "parents", .as = .{ .each = "sha" } },
    .{ .name = "sha" },
    .{ .name = "url", .from = "html_url" },
    .{ .name = "verification_reason", .from = "commit.verification.reason" },
    .{ .name = "verified", .from = "commit.verification.verified", .as = .boolean },
});

const compare_fields = shape.sorted(&.{
    .{ .name = "base" },
    .{ .name = "commits", .as = .{ .many = commit_fields } },
    .{ .name = "head" },
    .{ .name = "merge_base_commit", .as = .{ .one = commit_fields } },
    .{ .name = "total_commits", .as = .int },
});

const status_fields = shape.sorted(&.{
    .{ .name = "created_at", .as = .time },
    .{ .name = "description" },
    .{ .name = "id", .as = .int },
    .{ .name = "name", .from = "context" },
    .{ .name = "sha" },
    .{ .name = "state", .from = "status" },
    .{ .name = "updated_at", .as = .time },
    .{ .name = "url", .from = "target_url" },
});

comptime {
    code.covers("commit list", commit_fields);
    code.covers("commit view", commit_fields);
    code.covers("commit compare", compare_fields);
    code.covers("commit status", status_fields);
}

fn commitAt(ctx: *Ctx, t: *target.Place, ref: []const u8) !json.Value {
    return t.client.getValue(try t.repo.path(ctx.alloc, "/git/commits/{s}", .{try api.escape(ctx.alloc, ref)}));
}

fn shaOf(ctx: *Ctx, t: *target.Place, ref: []const u8) ![]const u8 {
    const sha = shape.text(try commitAt(ctx, t, ref), "sha");
    return if (sha.len > 0) sha else ctx.fail("the server did not say which commit {s} is", .{ref});
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "ref", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const path = inv.get("path") orelse "";
    var q = try common.Query.init(ctx, "{s}", .{try t.repo.path(ctx.alloc, "/commits", .{})});
    try q.add("sha", inv.arg(0));
    if (inv.get("not")) |not| if (not.len > 0) try q.add("not", not);
    try q.add("stat", if (p.wants("additions") or p.wants("deletions")) "true" else "false");
    try q.add("files", if (p.wants("files")) "true" else "false");
    try q.add("verification", if (p.wants("verified") or p.wants("verification_reason")) "true" else "false");

    const without_path = q.path.items.len;
    if (path.len > 0) try q.add("path", path);
    var said: std.Io.Writer.Allocating = .init(ctx.alloc);
    const err = ctx.err;
    ctx.err = &said.writer;
    const fetched = p.fetch(&t.client, q.path.items, null);
    ctx.err = err;
    const items = fetched catch |e| none: {
        if (e == error.Reported and try holdsNothing(&t, q.path.items, without_path)) {
            said.clearRetainingCapacity();
            break :none &[_]json.Value{};
        }
        try ctx.err.writeAll(said.written());
        return e;
    };
    try ctx.err.writeAll(said.written());
    return p.list(items, commit_fields, &.{ "sha", "message", "author", "committed_at" });
}

/// Whether listing failed only because the repository is empty (a 409) or
/// no commit touched the path at the requested revision.
fn holdsNothing(t: *target.Place, query: []const u8, without_path: usize) !bool {
    const r = try t.client.raw(.GET, query, .{});
    if (r.status == 409) return true;
    if (without_path == query.len or r.status != 404) return false;
    return code.exists(t, query[0..without_path]);
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "ref", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const commit = try commitAt(ctx, &t, inv.arg(0).?);
    if (try common.web(ctx, inv, shape.text(commit, "html_url"))) return 0;
    return p.one(commit, commit_fields);
}

fn diff(ctx: *Ctx, inv: *const Invocation) !u8 {
    try code.requireText(ctx, "ref", inv.positionals);
    const options = try diffs.Options.read(ctx, inv);
    const patch = inv.on("patch");
    if (patch and (options.narrowed() or options.summary())) return common.usage(ctx, "--patch cannot be combined with --path, --exclude, --name-only, --name-status or --stat", .{});
    var t = try target.repository(ctx, inv, null);
    const commit = try commitAt(ctx, &t, inv.arg(0).?);
    if (try common.web(ctx, inv, shape.text(commit, "html_url"))) return 0;
    const path = try t.repo.path(ctx.alloc, "/git/commits/{s}.{s}", .{ shape.text(commit, "sha"), if (patch) "patch" else "diff" });
    return options.write(ctx, (try t.client.call(.GET, path, .{ .accept = "text/plain" })).body);
}

fn compare(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const first = inv.arg(0).?;
    const cut = std.mem.indexOf(u8, first, "...");
    const base = if (inv.arg(1) == null and cut != null) first[0..cut.?] else first;
    const head = inv.arg(1) orelse if (cut) |i| first[i + 3 ..] else "";
    for ([_][]const u8{ base, head }) |ref| if (code.blank(ref) or std.mem.indexOf(u8, ref, "..") != null)
        return common.usage(ctx, "compare requires <base>...<head> or two refs", .{});
    var t = try target.repository(ctx, inv, null);
    const path = try t.repo.path(ctx.alloc, "/compare/{s}...{s}", .{ try api.escape(ctx.alloc, base), try api.escape(ctx.alloc, head) });
    const value = try t.client.getValue(path);
    if (value != .object) return ctx.fail("unexpected response from {s}", .{path});
    var found = value.object;
    try found.put(ctx.alloc, "base", .{ .string = base });
    try found.put(ctx.alloc, "head", .{ .string = head });
    if (p.out == null) return p.list(shape.elements(.{ .object = found }, "commits"), commit_fields, &.{ "sha", "message", "author", "committed_at" });
    return p.one(.{ .object = found }, compare_fields);
}

fn status(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "ref", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const checks = try latest(ctx, &t, try shaOf(ctx, &t, inv.arg(0).?));
    if (checks.len == 0 and p.out == null) {
        try common.warn(ctx, "no statuses reported for {s}", .{inv.arg(0).?});
        return 0;
    }
    _ = try p.list(checks, status_fields, &.{ "name", "state", "description", "url" });
    var pending = false;
    for (checks) |check| {
        const state = shape.text(check, "status");
        if (surface.contains(&.{ "error", "failure", "warning" }, state)) return 1;
        if (!surface.contains(&.{ "success", "skipped" }, state)) pending = true;
    }
    return if (pending) 8 else 0;
}

/// The last status each context reported, by context.
fn latest(ctx: *Ctx, t: *target.Place, sha: []const u8) ![]const json.Value {
    const all = try t.client.listValues(try t.repo.path(ctx.alloc, "/commits/{s}/statuses", .{sha}), std.math.maxInt(u32), null);
    var kept: std.ArrayList(json.Value) = .empty;
    next: for (all) |item| {
        if (item != .object) return ctx.fail("unexpected commit status for {s}", .{sha});
        var one = try item.object.clone(ctx.alloc);
        try one.put(ctx.alloc, "sha", .{ .string = sha });
        const url = shape.text(item, "target_url");
        if (url.len > 0 and url[0] == '/' and !std.mem.startsWith(u8, url, "//")) {
            const web = try t.repo.host.webBase(ctx.alloc);
            const origin = web[0 .. std.mem.indexOfScalarPos(u8, web, std.mem.indexOf(u8, web, "://").? + 3, '/') orelse web.len];
            try one.put(ctx.alloc, "target_url", .{ .string = try std.mem.concat(ctx.alloc, u8, &.{ origin, url }) });
        }
        for (kept.items) |*k| if (std.mem.eql(u8, shape.text(k.*, "context"), shape.text(item, "context"))) {
            if (shape.int(item, "id") > shape.int(k.*, "id")) k.* = .{ .object = one };
            continue :next;
        };
        try kept.append(ctx.alloc, .{ .object = one });
    }
    std.mem.sort(json.Value, kept.items, {}, struct {
        fn before(_: void, a: json.Value, b: json.Value) bool {
            return std.mem.lessThan(u8, shape.text(a, "context"), shape.text(b, "context"));
        }
    }.before);
    return kept.items;
}

fn pull(ctx: *Ctx, inv: *const Invocation) !u8 {
    _ = try common.Printer.init(ctx, inv);
    try code.requireText(ctx, "sha", inv.positionals);
    var t = try target.repository(ctx, inv, null);
    const found = try t.client.getValue(try t.repo.path(ctx.alloc, "/commits/{s}/pull", .{try shaOf(ctx, &t, inv.arg(0).?)}));
    var shown = inv.*;
    shown.positionals = &.{try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(found, "number")})};
    for (read.answers) |a| if (std.mem.eql(u8, a.path, "pr view")) return a.run(ctx, &shown);
    unreachable;
}
