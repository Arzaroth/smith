//! `--select` on gt's lists: pick an item, see it, choose what to do next.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const term = @import("../term.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const Kind = enum { issue, pull, release, repository };
const Action = struct { label: []const u8, argv: []const []const u8 };

/// Whether `--select` is on; refused where nobody can answer.
pub fn asked(ctx: *Ctx, inv: *const Invocation) !bool {
    if (!inv.on("select")) return false;
    for ([_][]const u8{ "json", "jq", "csv", "template", "web", "local" }) |f| if (inv.given(f)) return common.usage(ctx, "--select cannot be combined with --{s}", .{f});
    if (!ctx.interactive()) return common.usage(ctx, "--select requires a terminal where smith can prompt", .{});
    return true;
}

/// `at` is the repository the items are in, as `HOST/OWNER/NAME`.
pub fn run(ctx: *Ctx, inv: *const Invocation, kind: Kind, items: []const json.Value, at: []const u8) !u8 {
    if (items.len == 0) {
        try ctx.err.writeAll("nothing to select from\n");
        return 0;
    }
    const labels = try ctx.alloc.alloc([]const u8, items.len);
    for (labels, items) |*l, item| l.* = try term.clean(ctx.alloc, try label(ctx, kind, item), false);
    const item = items[try choose(ctx, "Select one", labels) orelse return error.Canceled];
    const actions = try follow(ctx, kind, item, at);
    const code = try again(ctx, inv, actions[0].argv);
    if (code != 0) return code;
    const next = try ctx.alloc.alloc([]const u8, actions.len);
    for (next[0 .. actions.len - 1], actions[1..]) |*n, a| n.* = a.label;
    next[actions.len - 1] = "Done";
    const chosen = try choose(ctx, "What next?", next) orelse return 0;
    if (chosen == actions.len - 1) return 0;
    return again(ctx, inv, actions[chosen + 1].argv);
}

fn label(ctx: *Ctx, kind: Kind, item: json.Value) ![]const u8 {
    return switch (kind) {
        .issue => std.fmt.allocPrint(ctx.alloc, "#{d} {s}", .{ shape.int(item, "number"), shape.text(item, "title") }),
        .pull => std.fmt.allocPrint(ctx.alloc, "#{d} {s} ({s})", .{ shape.int(item, "number"), shape.text(item, "title"), shapes.headName(item) }),
        .release => std.fmt.allocPrint(ctx.alloc, "{s} {s}", .{ shape.text(item, "tag_name"), shape.text(item, "name") }),
        .repository => shape.text(item, "full_name"),
    };
}

/// What can be done with an item; the first shows it.
fn follow(ctx: *Ctx, kind: Kind, item: json.Value, at: []const u8) ![]const Action {
    var all: std.ArrayList(Action) = .empty;
    const pull = kind == .pull or shape.at(item, "pull_request") == .object;
    switch (kind) {
        .issue, .pull => {
            const group: []const u8 = if (pull) "pr" else "issue";
            const n = try std.fmt.allocPrint(ctx.alloc, "{d}", .{shape.int(item, "number")});
            const merged = shape.on(item, "merged") or shape.on(item, "pull_request.merged");
            const open = std.mem.eql(u8, shape.text(item, "state"), "open");
            try add(ctx, &all, "View", &.{ group, "view", n, "-R", at });
            if (pull) {
                try add(ctx, &all, "Check out", &.{ group, "checkout", n, "-R", at });
                try add(ctx, &all, "Show the diff", &.{ group, "diff", n, "-R", at });
                if (open) {
                    try add(ctx, &all, "Review", &.{ group, "review", n, "-R", at });
                    try add(ctx, &all, "Merge", &.{ group, "merge", n, "-R", at });
                }
            }
            try add(ctx, &all, "Comment", &.{ group, "comment", n, "-R", at });
            if (open) try add(ctx, &all, "Close", &.{ group, "close", n, "-R", at }) else if (!merged) try add(ctx, &all, "Reopen", &.{ group, "reopen", n, "-R", at });
            try add(ctx, &all, "Open in the browser", &.{ group, "view", n, "--web", "-R", at });
        },
        .release => {
            const tag = shape.text(item, "tag_name");
            if (tag.len == 0 or tag[0] == '-') return ctx.fail("invalid release tag for selection", .{});
            try add(ctx, &all, "View", &.{ "release", "view", tag, "-R", at });
            try add(ctx, &all, "Download its assets", &.{ "release", "download", tag, "-R", at });
            try add(ctx, &all, "Open in the browser", &.{ "release", "view", tag, "--web", "-R", at });
        },
        .repository => {
            const name = shape.text(item, "full_name");
            if (name.len == 0 or name[0] == '-') return ctx.fail("invalid repository name for selection", .{});
            try add(ctx, &all, "View", &.{ "repo", "view", name });
            try add(ctx, &all, "Clone", &.{ "repo", "clone", name });
            try add(ctx, &all, "Open in the browser", &.{ "repo", "view", name, "--web" });
        },
    }
    return all.items;
}

fn add(ctx: *Ctx, all: *std.ArrayList(Action), name: []const u8, argv: []const []const u8) !void {
    try all.append(ctx.alloc, .{ .label = name, .argv = try ctx.alloc.dupe([]const u8, argv) });
}

/// Runs a gt command for the selection, on the same server and account.
fn again(ctx: *Ctx, inv: *const Invocation, argv: []const []const u8) !u8 {
    var full: std.ArrayList([]const u8) = .empty;
    try full.appendSlice(ctx.alloc, argv);
    for ([_][]const u8{ "host", "user", "sudo", "cwd" }) |f| if (inv.get(f)) |v| {
        try full.append(ctx.alloc, try std.fmt.allocPrint(ctx.alloc, "--{s}={s}", .{ f, v }));
    };
    if (inv.on("dry-run")) try full.append(ctx.alloc, "--dry-run");
    return Tool.byName("gt").?.run(ctx, full.items);
}

/// A number picks, other text narrows the list; null when nothing is picked.
pub fn choose(ctx: *Ctx, question: []const u8, all: []const []const u8) !?usize {
    var filter: []const u8 = "";
    while (true) {
        for (all, 1..) |l, i| if (filter.len == 0 or std.ascii.findIgnoreCase(l, filter) != null) try ctx.err.print("{d:>3}  {s}\n", .{ i, l });
        const said = std.mem.trim(u8, try ctx.promptOrEnd(try std.fmt.allocPrint(ctx.alloc, "{s} (a number, or text to filter by): ", .{question})) orelse return null, " \t\r");
        if (said.len == 0) return null;
        const n = std.fmt.parseInt(usize, said, 10) catch {
            filter = said;
            continue;
        };
        if (n >= 1 and n <= all.len and (filter.len == 0 or std.ascii.findIgnoreCase(all[n - 1], filter) != null)) return n - 1;
        try ctx.err.print("there is no {d}\n", .{n});
    }
}
