//! What the webhook commands of smith and its stand-ins share: Forgejo's
//! events and types, and keeping what an edit would otherwise drop.
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;

pub const types = [_][]const u8{ "forgejo", "gitea", "gogs", "slack", "discord", "dingtalk", "telegram", "msteams", "feishu", "matrix", "wechatwork", "packagist" };

/// `issues` and `pull_request` stand for their whole group; the `_only` ones
/// for the issue or pull request itself.
pub const events = [_][]const u8{
    "create",              "delete",             "fork",                        "push",
    "issues",              "issues_only",        "issue_assign",                "issue_label",
    "issue_milestone",     "issue_comment",      "pull_request",                "pull_request_only",
    "pull_request_assign", "pull_request_label", "pull_request_milestone",      "pull_request_comment",
    "pull_request_review", "pull_request_sync",  "pull_request_review_request", "wiki",
    "repository",          "release",            "package",                     "action_run_failure",
    "action_run_recover",  "action_run_success",
};

const Group = struct { head: []const u8, members: []const []const u8 };
const groups = [_]Group{
    .{ .head = "issues", .members = &.{ "issue_assign", "issue_label", "issue_milestone", "issue_comment" } },
    .{ .head = "pull_request", .members = &.{ "pull_request_assign", "pull_request_label", "pull_request_milestone", "pull_request_comment", "pull_request_review", "pull_request_sync", "pull_request_review_request" } },
};

pub fn has(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// The events a webhook reports, named so that sending them back selects
/// the same: Forgejo reports what it delivers, but reads `issues` and
/// `pull_request` as whole groups.
pub fn sendable(alloc: Allocator, reported: []const json.Value) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (reported) |v| {
        if (v != .string) continue;
        const name = if (has(&.{ "pull_request_review_approved", "pull_request_review_rejected" }, v.string)) "pull_request_review" else if (std.mem.eql(u8, v.string, "pull_request_review_comment")) "pull_request_comment" else v.string;
        if (!has(out.items, name)) try out.append(alloc, name);
    }
    for (groups) |g| for (out.items) |*name| {
        if (!std.mem.eql(u8, name.*, g.head)) continue;
        for (g.members) |m| if (!has(out.items, m)) {
            name.* = if (std.mem.eql(u8, g.head, "issues")) "issues_only" else "pull_request_only";
            break;
        };
    };
    return out.items;
}

/// The delivery URL without the credentials it may carry: user, query and,
/// for chat services, the path.
pub fn redacted(alloc: Allocator, url: []const u8, kind: []const u8) ![]const u8 {
    const uri = std.Uri.parse(url) catch return "";
    const host = uri.host orelse return "";
    var out: std.Io.Writer.Allocating = .init(alloc);
    const w = &out.writer;
    write(w, uri, host, kind) catch return error.OutOfMemory;
    return out.written();
}

fn write(w: *std.Io.Writer, uri: std.Uri, host: std.Uri.Component, kind: []const u8) !void {
    try w.print("{s}://{s}", .{ uri.scheme, raw(host) });
    if (uri.port) |p| try w.print(":{d}", .{p});
    const path = raw(uri.path);
    const secret = path.len > 1 and has(&.{ "slack", "discord", "telegram", "msteams", "feishu" }, kind);
    try w.writeAll(if (secret) "/…" else path);
    if (uri.query != null) try w.writeAll("?…");
}

fn raw(c: std.Uri.Component) []const u8 {
    return switch (c) {
        .raw, .percent_encoded => |s| s,
    };
}

/// Whether a server can deliver to `url`; its credentials and fragment would
/// be lost or leaked.
pub fn deliverable(url: []const u8) bool {
    const uri = std.Uri.parse(url) catch return false;
    if (!std.mem.eql(u8, uri.scheme, "http") and !std.mem.eql(u8, uri.scheme, "https")) return false;
    const host = uri.host orelse return false;
    return raw(host).len > 0 and uri.user == null and uri.password == null and uri.fragment == null;
}

test sendable {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][2][]const u8{
        .{ "[\"push\",\"issues\"]", "push,issues_only" },
        .{ "[\"issues\",\"issue_assign\",\"issue_label\",\"issue_milestone\",\"issue_comment\"]", "issues,issue_assign,issue_label,issue_milestone,issue_comment" },
        .{ "[\"pull_request_comment\",\"pull_request_review_comment\"]", "pull_request_comment" },
        .{ "[\"pull_request\",\"pull_request_review_approved\",\"pull_request_review_rejected\"]", "pull_request_only,pull_request_review" },
    }) |case| {
        const v = try json.parseFromSliceLeaky(json.Value, a, case[0], .{});
        try std.testing.expectEqualStrings(case[1], try std.mem.join(a, ",", try sendable(a, v.array.items)));
    }
}

test redacted {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("https://h:1/a/b?…", try redacted(a, "https://u:p@h:1/a/b?token=x", "gitea"));
    try std.testing.expectEqualStrings("https://h/…", try redacted(a, "https://h/services/T0/x", "slack"));
    try std.testing.expectEqualStrings("", try redacted(a, "nonsense", "gitea"));
    try std.testing.expect(deliverable("http://h/x") and !deliverable("ftp://h/x") and !deliverable("http://u@h/x") and !deliverable("http://h/#x") and !deliverable("/x"));
}
