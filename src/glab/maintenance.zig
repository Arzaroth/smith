const std = @import("std");
const Ctx = @import("../Ctx.zig");
const git = @import("../git.zig");
const stack = @import("../cmd/stack.zig");
const actions = @import("../actions.zig");
const term = @import("../term.zig");
const yaml = @import("../yaml.zig");
const Tool = @import("../shim/Tool.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const common = @import("common.zig");
const Str = []const u8;
const Invocation = Tool.Invocation;
const fmt = std.fmt.allocPrint;
const eq = common.eql;
pub const answers = [_]Tool.Answer{
    .{ .path = "schedule list", .takes = &common.list_flags, .run = schedules },
    .{ .path = "repo prune", .takes = &.{ "merged", "yes", "exclude" }, .run = prune, .local_dry_run = true },
    .{ .path = "changelog generate", .takes = &.{ "from", "to", "trailer", "version", "date" }, .run = changelog },
};

fn schedules(ctx: *Ctx, inv: *const Invocation) !u8 {
    const json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    var at = try common.place(ctx, inv, null);
    var rows: std.ArrayList(std.json.Value) = .empty;
    for (try actions.workflows(&at.client, at.repo, null)) |w| {
        const workflow = yaml.parse(ctx.alloc, w.text) catch {
            try ctx.err.print("could not parse {s}, skipping its schedules\n", .{try common.clean(ctx, w.path)});
            continue;
        };
        for (shape.elements(workflow, "on.schedule")) |entry| {
            const cron = shape.text(entry, "cron");
            if (cron.len == 0) continue;
            var row = try shapes.build(ctx, &.{.{ .name = "cron" }}, entry);
            try shapes.put(ctx, &row, "description", w.name);
            try shapes.put(ctx, &row, "path", w.path);
            try shapes.put(ctx, &row, "web_url", w.url);
            try rows.append(ctx.alloc, row);
        }
    }
    const selected = page.window(rows.items);
    if (json) return common.printJson(ctx, try common.array(ctx, selected));
    for (selected) |v| try ctx.out.print("{s}\t{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, "cron")), try common.clean(ctx, shape.text(v, "description")), try common.clean(ctx, shape.text(v, "path")) });
    return 0;
}
fn prune(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try common.place(ctx, inv, null);
    const base = shape.text(try at.get("", .{}), "default_branch");
    _ = try git.safeName(ctx, "default branch", base);
    const rules = try at.client.listValues(try at.path("/branch_protections", .{}), std.math.maxInt(u32), null);
    const exclude = try common.listed(ctx, inv, "exclude");
    const full = try at.name();
    const merged = inv.on("merged");
    const pulls = if (merged) &.{} else try at.client.listValues(try at.path("/pulls?state=closed", .{}), std.math.maxInt(u32), null);
    const ref = try fmt(ctx.alloc, "refs/heads/{s}", .{base});
    const target = if (merged) try stack.rev(ctx, ref) else "";
    const branches = try stack.capture(ctx, &.{ "for-each-ref", "--format=%(objectname) %(refname:strip=2) %(worktreepath)", "refs/heads" });
    const lock = try stack.storage(ctx);
    defer lock.close();
    const state = try lock.read(stack.State, .{});
    var lines = std.mem.tokenizeScalar(u8, branches, '\n');
    var deletes: std.Io.Writer.Allocating = .init(ctx.alloc);
    var selected: std.StringHashMapUnmanaged(Str) = .empty;
    outer: while (lines.next()) |line| {
        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const sha = it.next() orelse continue;
        const name = it.next() orelse continue;
        if (it.next() != null or eq(name, base)) continue;
        for (state.stacks) |s| {
            if (eq(name, s.base)) continue :outer;
            for (s.layers) |l| if (eq(l.branch, name)) continue :outer;
        }
        for (exclude) |pat| if (term.glob(pat, name)) continue :outer;
        for (rules) |rule| {
            const current = shape.text(rule, "rule_name");
            const pattern = if (current.len > 0) current else shape.text(rule, "branch_name");
            if (pattern.len == 0 or std.mem.indexOfAny(u8, pattern, "[{") != null) return ctx.fail("cannot verify branch protection rules", .{});
            if (term.glob(pattern, name)) continue :outer;
        }
        if (merged) {
            if (try git.capture(ctx, &.{ "merge-base", "--is-ancestor", sha, target }) == null) continue;
        } else {
            for (pulls) |p| {
                if (shape.on(p, "merged") and eq(shape.text(p, "head.ref"), name) and eq(shape.text(p, "head.sha"), sha) and std.ascii.eqlIgnoreCase(shape.text(p, "head.repo.full_name"), full)) break;
            } else continue;
        }
        try deletes.writer.print("delete refs/heads/{s} {s}\n", .{ try git.safeName(ctx, "branch", name), sha });
        try selected.put(ctx.alloc, name, sha);
        try ctx.out.print("{s}\n", .{name});
    }
    const count = selected.count();
    if (count == 0 or inv.on("dry-run")) return 0;
    if (!try ctx.confirm(try fmt(ctx.alloc, "Delete {d} local branches?", .{count}), inv.on("yes"))) return error.Canceled;
    if (!eq(branches, try stack.capture(ctx, &.{ "for-each-ref", "--format=%(objectname) %(refname:strip=2) %(worktreepath)", "refs/heads" }))) return ctx.fail("branch list changed, run prune again", .{});
    try git.updateRefs(ctx, deletes.written());
    var worktrees = std.mem.tokenizeScalar(u8, try stack.capture(ctx, &.{ "worktree", "list", "--porcelain" }), '\n');
    const prefix = "branch refs/heads/";
    var restored = false;
    while (worktrees.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        const name = line[prefix.len..];
        const sha = selected.get(name) orelse continue;
        try git.updateRefs(ctx, try fmt(ctx.alloc, "create refs/heads/{s} {s}\n", .{ name, sha }));
        restored = true;
    }
    if (restored) return ctx.fail("a branch was checked out during pruning and has been restored", .{});
    return 0;
}
fn changelog(ctx: *Ctx, inv: *const Invocation) !u8 {
    const key = inv.get("trailer") orelse "Changelog";
    if (key.len == 0) return ctx.fail("missing trailer key", .{});
    for (key) |c| if (!std.ascii.isAlphanumeric(c) and c != '-') return ctx.fail("invalid Git trailer key", .{});
    const to = try stack.rev(ctx, inv.get("to") orelse "HEAD");
    const version = inv.get("version") orelse try git.capture(ctx, &.{ "describe", "--tags", to }) orelse return ctx.fail("no tags found, pass --version", .{});
    const date = inv.get("date") orelse try shape.timestamp(ctx.alloc, ctx.now);
    if (date.len < 10 or term.parseTime(date) == null) return ctx.fail("expected an ISO 8601 release date", .{});
    const previous = if (inv.get("from")) |start| try stack.rev(ctx, start) else try git.capture(ctx, &.{ "describe", "--tags", "--abbrev=0", try fmt(ctx.alloc, "{s}^", .{to}) });
    const range = if (previous) |start| try fmt(ctx.alloc, "{s}..{s}", .{ try stack.rev(ctx, start), to }) else to;
    const format = try fmt(ctx.alloc, "--format=%h%x00%s%x00%(trailers:key={s},valueonly,separator=%x2C)%x00", .{key});
    const log = try stack.capture(ctx, &.{ "log", "--no-merges", format, range, "--" });
    var it = std.mem.splitScalar(u8, log, 0);
    var groups: std.StringArrayHashMapUnmanaged(std.ArrayList(Str)) = .empty;
    while (it.next()) |sha| {
        const subject = it.next() orelse break;
        const trailers = it.next() orelse break;
        var categories = std.mem.tokenizeScalar(u8, trailers, ',');
        while (categories.next()) |category| {
            const name = std.mem.trim(u8, category, " \r\n\t");
            if (name.len == 0) continue;
            const group = try groups.getOrPutValue(ctx.alloc, name, .empty);
            try group.value_ptr.append(ctx.alloc, try fmt(ctx.alloc, "- {s} (`{s}`)\n", .{ try common.clean(ctx, subject), std.mem.trim(u8, sha, "\r\n") }));
        }
    }
    try ctx.out.print("## {s} ({s})\n", .{ try common.clean(ctx, version), date[0..10] });
    for (groups.keys(), groups.values()) |key_name, entries| {
        const title = try ctx.alloc.dupe(u8, try common.clean(ctx, key_name));
        if (title.len == 0) continue;
        title[0] = std.ascii.toUpper(title[0]);
        try ctx.out.print("\n### {s}\n\n", .{title});
        for (entries.items) |entry| try ctx.out.writeAll(entry);
    }
    return 0;
}
