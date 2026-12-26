const std = @import("std");
const Ctx = @import("../Ctx.zig");
const Args = @import("../cli.zig").Args;
const git = @import("../git.zig");
const repo = @import("../repo.zig");
const api = @import("../api.zig");
const shape = @import("../shim/shape.zig");
const common = @import("common.zig");
const stack = @import("stack.zig");
const File = @import("../state.zig").File;
const Str = []const u8;
const fmt = std.fmt.allocPrint;
const same = std.ascii.eqlIgnoreCase;

fn remote(ctx: *Ctx, r: repo.Repo) !Str {
    const name = r.remote orelse try repo.remoteFor(ctx, r.host, r.owner, r.name) orelse return ctx.fail("no remote for this repository", .{});
    _ = try git.safeName(ctx, "remote", name);
    const url = try stack.capture(ctx, &.{ "remote", "get-url", "--push", "--all", name });
    const u = git.parseRemoteUrl(url) orelse return ctx.fail("unrecognized push URL", .{});
    if (std.mem.indexOfScalar(u8, url, '\n') != null or !r.host.matches(u.host) or !same(r.owner, u.owner) or !same(r.name, u.repo)) return ctx.fail("push URL does not match the selected repository", .{});
    return name;
}
pub fn latest(ctx: *Ctx, args: *const Args, s: *stack.Stack) !Str {
    if (args.has("skip-push") and !args.has("repo")) return stack.branchTip(ctx, s.base);
    const name = try remote(ctx, try repo.resolve(ctx, args));
    try git.run(ctx, &.{ "fetch", "--no-tags", name, try fmt(ctx.alloc, "refs/heads/{s}", .{try git.safeName(ctx, "base", s.base)}) });
    return stack.rev(ctx, "FETCH_HEAD");
}
fn values(ctx: *Ctx, args: *const Args, key: Str) ![]const Str {
    var list: std.ArrayList(Str) = .empty;
    for (try args.all(ctx.alloc, key)) |item| {
        var it = std.mem.tokenizeScalar(u8, item, ',');
        while (it.next()) |v| try list.append(ctx.alloc, std.mem.trim(u8, v, " \t"));
    }
    return list.items;
}
fn template(ctx: *Ctx, args: *const Args) !Str {
    const name = args.get("template") orelse return "";
    const path = try std.fs.path.join(ctx.alloc, &.{ ctx.cwd orelse ".", name });
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, if (std.fs.path.isAbsolute(name)) name else path, ctx.alloc, .limited(1024 * 1024)) catch |e| switch (e) {
        error.FileNotFound => stack.capture(ctx, &.{ "show", try fmt(ctx.alloc, "HEAD:.forgejo/PULL_REQUEST_TEMPLATE/{s}.md", .{try common.fileName(ctx, name)}) }),
        else => return e,
    };
}
pub fn push(ctx: *Ctx, args: *const Args, s: *stack.Stack, file: File, state: *stack.State) !void {
    const r = try repo.resolve(ctx, args);
    const target = try remote(ctx, r);
    const create = !args.has("skip-mr-creation");
    const retarget = !args.has("skip-mr-retargeting");
    var client = try r.client(ctx);
    const preamble = if (create) try template(ctx, args) else "";
    const labels = if (create) try common.labelIds(ctx, &client, r, try values(ctx, args, "label")) else &.{};
    const assignees = try values(ctx, args, "assignee");
    const reviewers = try values(ctx, args, "reviewer");
    const pulls = if (create or retarget) try client.listValues(try r.path(ctx.alloc, "/pulls?state=open", .{}), std.math.maxInt(u32), null) else &.{};
    const full = try r.fullName(ctx.alloc);
    var cmd: std.ArrayList(Str) = .empty;
    try cmd.appendSlice(ctx.alloc, &.{ "push", "--atomic" });
    if (args.has("no-verify")) try cmd.append(ctx.alloc, "--no-verify");
    const tips = try ctx.alloc.alloc(Str, s.layers.len);
    for (s.layers, tips) |l, *tip| {
        tip.* = try stack.branchTip(ctx, l.branch);
        try cmd.append(ctx.alloc, try fmt(ctx.alloc, "--force-with-lease=refs/heads/{s}:{s}", .{ l.branch, l.pushed }));
    }
    try cmd.append(ctx.alloc, target);
    for (s.layers, tips) |l, tip| try cmd.append(ctx.alloc, try fmt(ctx.alloc, "{s}:refs/heads/{s}", .{ tip, l.branch }));
    try git.run(ctx, cmd.items);
    for (s.layers, tips) |*l, tip| l.pushed = tip;
    try file.write(state.*);
    var base = s.base;
    for (s.layers, tips) |l, tip| {
        defer base = l.branch;
        for (pulls) |p| {
            if (!std.mem.eql(u8, shape.text(p, "head.ref"), l.branch) or !same(shape.text(p, "head.repo.full_name"), full)) continue;
            if (retarget and !std.mem.eql(u8, shape.text(p, "base.ref"), base))
                try client.sendNoContent(.PATCH, try r.path(ctx.alloc, "/pulls/{d}", .{shape.int(p, "number")}), .{ .base = base });
            break;
        } else if (create) {
            const title = try stack.capture(ctx, &.{ "log", "-1", "--format=%s", tip });
            const text = try stack.capture(ctx, &.{ "log", "-1", "--format=%b", tip });
            const body = if (preamble.len == 0) text else try fmt(ctx.alloc, "{s}\n\n{s}", .{ preamble, text });
            const made = try client.sendValue(.POST, try r.path(ctx.alloc, "/pulls", .{}), .{ .head = l.branch, .base = base, .title = title, .body = body, .labels = labels, .assignees = assignees });
            try ctx.out.print("{s}\n", .{shape.text(made, "html_url")});
            if (reviewers.len != 0) try client.sendNoContent(.POST, try r.path(ctx.alloc, "/pulls/{d}/requested_reviewers", .{shape.int(made, "number")}), .{ .reviewers = reviewers });
        }
    }
}
