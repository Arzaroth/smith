const std = @import("std");
const Ctx = @import("../Ctx.zig");
const cli = @import("../cli.zig");
const git = @import("../git.zig");
const File = @import("../state.zig").File;
const publish = @import("stack_publish.zig");
const Str = []const u8;
const Args = cli.Args;
const fmt = std.fmt.allocPrint;
fn eq(a: Str, b: Str) bool {
    return std.mem.eql(u8, a, b);
}
const base_flags = [_]cli.Flag{cli.repo_flag};
const all = cli.Flag{ .long = "all", .short = 'a', .help = "Stage modified and deleted tracked files" };
const hooks = cli.Flag{ .long = "no-verify", .help = "Skip Git hooks" };
const save_flags = base_flags ++ [_]cli.Flag{ all, hooks, .{ .long = "message", .short = 'm', .value = "text", .help = "Commit message" }, .{ .long = "description", .short = 'd', .value = "text", .help = "Alias for --message" } };
fn sub(comptime name: Str, summary: Str, usage: Str, min: usize, max: usize, flags: []const cli.Flag) cli.Command {
    return .{ .name = name, .summary = summary, .usage = usage, .flags = flags, .min_args = min, .max_args = max, .run = struct {
        fn run(ctx: *Ctx, args: *const Args) anyerror!u8 {
            return execute(ctx, args, name);
        }
    }.run };
}
pub const command = cli.Command{ .name = "stack", .summary = "Manage a chain of branches and pull requests", .subs = &.{
    sub("create", "Start a stack on the current branch", "[<name>]", 0, 1, &base_flags),
    sub("save", "Commit a new layer", "[<path>...]", 0, std.math.maxInt(usize), &save_flags),
    sub("amend", "Amend the current layer", "[<path>...]", 0, std.math.maxInt(usize), &(save_flags ++ [_]cli.Flag{.{ .long = "reword", .help = "Only change the message" }})),
    sub("list", "List stacks and their branches", "", 0, 0, &base_flags),
    sub("switch", "Check out the tip of a stack", "[<name>]", 0, 1, &base_flags),
    sub("delete", "Forget a stack and keep its branches", "[<name>]", 0, 1, &.{ cli.repo_flag, cli.yes_flag }),
    sub("infer", "Create a stack from a linear range", "<base>..<tip>", 1, 1, &.{ cli.repo_flag, .{ .long = "all", .short = 'a', .help = "Include every commit" }, .{ .long = "name", .short = 'n', .value = "name", .help = "Stack name" } }),
    sub("first", "Check out the first layer", "", 0, 0, &base_flags),
    sub("last", "Check out the last layer", "", 0, 0, &base_flags),
    sub("prev", "Check out the previous layer", "", 0, 0, &base_flags),
    sub("next", "Check out the next layer", "", 0, 0, &base_flags),
    sub("move", "Choose a layer to check out", "", 0, 0, &base_flags),
    sub("reorder", "Replay layers in a new order", "[<branch>...]", 0, std.math.maxInt(usize), &.{ cli.repo_flag, .{ .long = "abort", .help = "Cancel a replay" }, .{ .long = "continue", .help = "Resume after resolving conflicts" } }),
    sub("sync", "Restack branches, push and reconcile pull requests", "", 0, 0, &.{ cli.repo_flag, hooks, .{ .long = "update-base", .help = "Replay onto the latest base" }, .{ .long = "skip-push", .help = "Only restack locally" }, .{ .long = "skip-mr-creation", .help = "Do not create pull requests" }, .{ .long = "skip-mr-retargeting", .help = "Keep existing pull request targets" }, .{ .long = "template", .value = "file", .help = "Pull request template name or local path" }, .{ .long = "label", .short = 'l', .value = "label", .help = "Label new pull requests" }, .{ .long = "assignee", .short = 'a', .value = "login", .help = "Assign new pull requests" }, .{ .long = "reviewer", .value = "login", .help = "Request a review" } }),
} };
pub const Layer = struct { branch: Str, parent: Str, pushed: Str = "", pending_push: Str = "", pull: i64 = 0, pending_reviewers: []const Str = &.{} };
pub const Stack = struct {
    name: Str,
    base: Str,
    root: Str,
    layers: []Layer = &.{},
    next: usize = 1,
    repository: Str = "",
    fn index(s: Stack, branch: Str) ?usize {
        for (s.layers, 0..) |l, i| if (eq(l.branch, branch)) return i;
        return null;
    }
    fn newBranch(s: Stack, ctx: *Ctx) !Str {
        return fmt(ctx.alloc, "smith/{s}/{d}", .{ s.name, s.next });
    }
};
const Replay = struct { stack: Str, original: Str, worktree: Str, root: Str, order: []Layer, old: []Str, tips: []Str, step: usize = 0, waiting: bool = false, token: Str = "" };
pub const State = struct {
    stacks: []Stack = &.{},
    selected: Str = "",
    replay: ?Replay = null,
    fn find(self: State, name: Str) ?*Stack {
        for (self.stacks) |*s| if (eq(s.name, name)) return s;
        return null;
    }
    fn current(self: State, branch: Str) ?*Stack {
        const active = self.find(self.selected);
        if (active) |s| if (eq(s.base, branch) and s.layers.len == 0) return s;
        for (self.stacks) |*s| if (s.index(branch) != null) return s;
        if (active) |s| if (eq(s.base, branch)) return s;
        return null;
    }
};
pub fn capture(ctx: *Ctx, argv: []const Str) !Str {
    return try git.capture(ctx, argv) orelse ctx.fail("git {s} failed", .{try std.mem.join(ctx.alloc, " ", argv)});
}
pub fn rev(ctx: *Ctx, name: Str) !Str {
    return capture(ctx, &.{ "rev-parse", "--verify", "--end-of-options", try fmt(ctx.alloc, "{s}^{{commit}}", .{name}) });
}
pub fn branchTip(ctx: *Ctx, name: Str) !Str {
    return rev(ctx, try fmt(ctx.alloc, "refs/heads/{s}", .{try git.safeName(ctx, "branch", name)}));
}
pub fn clean(ctx: *Ctx) !void {
    if ((try capture(ctx, &.{ "status", "--porcelain" })).len != 0) return ctx.fail("commit or stash local changes before replaying a stack", .{});
}
fn checkout(ctx: *Ctx, name: Str) !void {
    try git.run(ctx, &.{ "switch", "--no-guess", "--", try git.safeName(ctx, "branch", name) });
}
fn ask(ctx: *Ctx, label: Str) !Str {
    if (!ctx.interactive()) return ctx.fail("missing {s}", .{label});
    return ctx.prompt(label);
}
fn add(ctx: *Ctx, state: *State, name: Str, base: Str, root: Str) !*Stack {
    _ = try git.safeName(ctx, "stack", name);
    if (try git.capture(ctx, &.{ "check-ref-format", try fmt(ctx.alloc, "refs/heads/smith/{s}/1", .{name}) }) == null) return ctx.fail("invalid stack name", .{});
    if (state.find(name) != null) return ctx.fail("stack {s} already exists", .{name});
    state.selected = name;
    state.stacks = try std.mem.concat(ctx.alloc, Stack, &.{ state.stacks, &.{.{ .name = name, .base = base, .root = root }} });
    return &state.stacks[state.stacks.len - 1];
}
fn show(ctx: *Ctx, s: Stack, branch: Str) !void {
    try ctx.out.print("{s} ({s})\n", .{ s.name, s.base });
    for (s.layers, 1..) |l, i| try ctx.out.print(" {s} {d} {s}\n", .{ if (eq(branch, l.branch)) @as(Str, "*") else " ", i, l.branch });
}
pub fn storage(ctx: *Ctx) !File {
    const dir = try capture(ctx, &.{ "rev-parse", "--path-format=absolute", "--git-common-dir" });
    return File.open(ctx, dir, "smith-stacks.json");
}
fn execute(ctx: *Ctx, args: *const Args, op: Str) !u8 {
    const file = try storage(ctx);
    defer file.close();
    var state = try file.read(State, .{});
    const branch = try git.currentBranch(ctx) orelse "";
    if (eq(op, "list")) {
        for (state.stacks) |s| try show(ctx, s, branch);
        return 0;
    }
    if (state.replay != null or args.has("abort") or args.has("continue")) {
        if (!eq(op, "reorder") or args.has("abort") == args.has("continue") or args.positionals.len != 0) return ctx.fail("use stack reorder --continue or --abort to finish the replay", .{});
        try resumeReplay(ctx, file, &state, args.has("abort"));
        return 0;
    }
    if (try rebasing(ctx)) return ctx.fail("finish the current Git rebase first", .{});
    if (eq(op, "create")) {
        if (branch.len == 0) return ctx.fail("start on a local base branch", .{});
        const s = try add(ctx, &state, args.arg(0) orelse try ask(ctx, "stack name"), branch, try rev(ctx, "HEAD"));
        try file.write(state);
        try show(ctx, s.*, branch);
        return 0;
    }
    if (eq(op, "infer")) {
        try infer(ctx, file, &state, args, branch);
        return 0;
    }
    const requested = if (eq(op, "switch")) args.arg(0) orelse try ask(ctx, "stack name") else if (eq(op, "delete")) args.arg(0) else null;
    const s = if (requested) |name| state.find(name) orelse return ctx.fail("unknown stack {s}", .{name}) else state.current(branch) orelse return ctx.fail("no active stack, use stack create or switch", .{});
    if (eq(op, "delete")) {
        if (!try ctx.confirm(try fmt(ctx.alloc, "Forget stack {s} and keep its branches?", .{s.name}), args.has("yes"))) return 1;
        if (eq(s.name, state.selected)) state.selected = "";
        s.* = state.stacks[state.stacks.len - 1];
        state.stacks = state.stacks[0 .. state.stacks.len - 1];
        try file.write(state);
        return 0;
    }
    state.selected = s.name;
    const n = s.layers.len;
    if (eq(op, "save") or eq(op, "amend")) {
        try commit(ctx, args, s, branch, eq(op, "amend"));
    } else if (eq(op, "switch")) {
        try checkout(ctx, if (n == 0) s.base else s.layers[n - 1].branch);
    } else {
        if (n == 0) return ctx.fail("stack is empty", .{});
        if (eq(op, "sync") or eq(op, "reorder")) {
            if (branch.len == 0) return ctx.fail("check out a branch before replay", .{});
            const sync = eq(op, "sync");
            const root = if (sync) try publish.prepare(ctx, args, s, file, &state, branch) else s.root;
            if (s.layers.len == 0) return 0;
            const order = if (sync) try ctx.alloc.dupe(Layer, s.layers) else try reordered(ctx, args, s);
            try replay(ctx, file, &state, s, branch, root, order);
            if (sync and !args.has("skip-push")) try publish.push(ctx, args, s, file, &state);
        } else {
            const i = if (eq(op, "first")) 0 else if (eq(op, "last")) n - 1 else if (eq(op, "move")) blk: {
                try show(ctx, s.*, branch);
                const input = try ask(ctx, "branch or layer number");
                break :blk s.index(input) orelse (std.fmt.parseUnsigned(usize, input, 10) catch 0) -% 1;
            } else blk: {
                const here = s.index(branch) orelse return ctx.fail("check out a layer first", .{});
                break :blk if (eq(op, "next")) here + 1 else here -% 1;
            };
            if (i >= n) return ctx.fail("no such layer", .{});
            try checkout(ctx, s.layers[i].branch);
        }
    }
    try file.write(state);
    return 0;
}

fn commit(ctx: *Ctx, args: *const Args, s: *Stack, branch: Str, amend: bool) !void {
    if (args.has("message") and args.has("description")) return ctx.fail("choose --message or --description", .{});
    const reword = args.has("reword");
    if (reword and (args.has("all") or args.positionals.len != 0)) return ctx.fail("--reword takes no files or --all", .{});
    const current = s.index(branch);
    const parent = try rev(ctx, "HEAD");
    if (amend) {
        if (current == null) return ctx.fail("check out a layer to amend", .{});
    } else if (if (s.layers.len == 0) !eq(s.base, branch) or !eq(parent, s.root) else current != s.layers.len - 1) return ctx.fail("save from the tip of the stack", .{});
    var cmd: std.ArrayList(Str) = .empty;
    try cmd.append(ctx.alloc, "commit");
    if (amend) try cmd.append(ctx.alloc, "--amend");
    if (args.has("no-verify")) try cmd.append(ctx.alloc, "--no-verify");
    if (reword) try cmd.append(ctx.alloc, "--only");
    if (args.has("all")) try cmd.append(ctx.alloc, "--all");
    var msg = args.get("message") orelse args.get("description");
    if (msg == null and (!amend or reword)) {
        if (!ctx.interactive()) return ctx.fail("provide a commit message with -m", .{});
        msg = try ctx.editText("commit.txt", if (amend) try capture(ctx, &.{ "log", "-1", "--format=%B" }) else "");
    }
    if (msg) |m| {
        if (std.mem.trim(u8, m, " \r\n\t").len == 0) return ctx.fail("empty commit message", .{});
        try cmd.appendSlice(ctx.alloc, &.{ "-m", m });
    } else try cmd.append(ctx.alloc, "--no-edit");
    if (args.positionals.len != 0) try git.run(ctx, try std.mem.concat(ctx.alloc, Str, &.{ &.{ "add", "--" }, args.positionals }));
    if (amend) return git.run(ctx, cmd.items);
    const name = try s.newBranch(ctx);
    try git.run(ctx, &.{ "switch", "-c", name });
    git.run(ctx, cmd.items) catch |e| {
        if (eq(try rev(ctx, "HEAD"), parent)) {
            try checkout(ctx, branch);
            try git.run(ctx, &.{ "update-ref", "-d", try fmt(ctx.alloc, "refs/heads/{s}", .{name}), parent });
        }
        return e;
    };
    s.layers = try std.mem.concat(ctx.alloc, Layer, &.{ s.layers, &.{.{ .branch = name, .parent = parent }} });
    s.next += 1;
}
fn infer(ctx: *Ctx, file: File, state: *State, args: *const Args, branch: Str) !void {
    const range = args.arg(0).?;
    const sep = std.mem.indexOf(u8, range, "..") orelse return ctx.fail("expected <base>..<tip>", .{});
    const base = try git.safeName(ctx, "base branch", range[0..sep]);
    const root = try branchTip(ctx, base);
    const tip = try rev(ctx, if (range.len == sep + 2) "HEAD" else range[sep + 2 ..]);
    const span = try fmt(ctx.alloc, "{s}..{s}", .{ root, tip });
    const log = try capture(ctx, &.{ "rev-list", "--reverse", "--parents", span });
    if (log.len == 0) return ctx.fail("empty revision range", .{});
    const name = args.get("name") orelse if (branch.len > 0) branch else try ask(ctx, "stack name");
    const s = try add(ctx, state, name, base, root);
    var refs: std.Io.Writer.Allocating = .init(ctx.alloc);
    var lines = std.mem.tokenizeScalar(u8, log, '\n');
    var parent = root;
    var boundary = root;
    var layers: std.ArrayList(Layer) = .empty;
    while (lines.next()) |line| {
        const split = std.mem.indexOfScalar(u8, line, ' ') orelse return ctx.fail("range must descend from the base branch", .{});
        const sha = line[0..split];
        if (!eq(line[split + 1 ..], parent)) return ctx.fail("expected a linear range without merge commits", .{});
        parent = sha;
        if (!args.has("all") and !try ctx.confirm(try fmt(ctx.alloc, "End a layer at {s}?", .{try capture(ctx, &.{ "log", "-1", "--format=%h %s", sha })}), false)) continue;
        const b = try s.newBranch(ctx);
        try refs.writer.print("create refs/heads/{s} {s}\n", .{ b, sha });
        try layers.append(ctx.alloc, .{ .branch = b, .parent = boundary });
        boundary = sha;
        s.next += 1;
    }
    if (layers.items.len == 0) return ctx.fail("no layers selected", .{});
    s.layers = layers.items;
    try git.updateRefs(ctx, refs.written());
    try file.write(state.*);
    try checkout(ctx, s.layers[s.layers.len - 1].branch);
    try show(ctx, s.*, s.layers[s.layers.len - 1].branch);
}
fn reordered(ctx: *Ctx, args: *const Args, s: *Stack) ![]Layer {
    var names = args.positionals;
    if (names.len == 0) {
        if (!ctx.interactive()) return ctx.fail("provide the branches in the desired order", .{});
        var initial: std.Io.Writer.Allocating = .init(ctx.alloc);
        for (s.layers) |l| try initial.writer.print("{s}\n", .{l.branch});
        const edited = try ctx.editText("stack.txt", initial.written());
        var it = std.mem.tokenizeAny(u8, edited, " \r\n\t");
        var list: std.ArrayList(Str) = .empty;
        while (it.next()) |n| try list.append(ctx.alloc, n);
        names = list.items;
    }
    if (names.len != s.layers.len) return ctx.fail("include each branch exactly once", .{});
    const order = try ctx.alloc.alloc(Layer, names.len);
    for (names, 0..) |n, i| {
        const index = s.index(n) orelse return ctx.fail("unknown layer {s}", .{n});
        for (order[0..i]) |prior| if (eq(prior.branch, n)) return ctx.fail("duplicate layer {s}", .{n});
        order[i] = s.layers[index];
    }
    return order;
}
fn worktree(ctx: *Ctx) !Str {
    return capture(ctx, &.{ "rev-parse", "--absolute-git-dir" });
}
pub fn checkWorktrees(ctx: *Ctx, order: []Layer, original: Str) !void {
    var lines = std.mem.tokenizeScalar(u8, try capture(ctx, &.{ "worktree", "list", "--porcelain" }), '\n');
    const prefix = "branch refs/heads/";
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        const b = line[prefix.len..];
        if (eq(b, original)) continue;
        for (order) |l| if (eq(b, l.branch)) return ctx.fail("{s} is checked out in another worktree", .{b});
    }
}
fn replay(ctx: *Ctx, file: File, state: *State, s: *Stack, branch: Str, root: Str, order: []Layer) !void {
    const old = try ctx.alloc.alloc(Str, order.len);
    var parent = root;
    var changed = false;
    for (order, 0..) |l, i| {
        old[i] = try branchTip(ctx, l.branch);
        if (!eq(parent, l.parent)) changed = true;
        if (eq(l.parent, old[i]) or try git.capture(ctx, &.{ "merge-base", "--is-ancestor", l.parent, old[i] }) == null) return ctx.fail("layer {s} no longer descends from its recorded parent", .{l.branch});
        parent = old[i];
    }
    if (!changed) return;
    for (order, old) |l, tip| {
        const span = try fmt(ctx.alloc, "{s}..{s}", .{ l.parent, tip });
        if ((try capture(ctx, &.{ "rev-list", "--merges", "-1", span })).len != 0)
            return ctx.fail("layer {s} contains merge commits, replay requires linear history", .{l.branch});
    }
    try clean(ctx);
    try checkWorktrees(ctx, order, branch);
    state.replay = .{ .stack = s.name, .original = branch, .worktree = try worktree(ctx), .root = root, .order = order, .old = old, .tips = try ctx.alloc.alloc(Str, order.len) };
    @memset(state.replay.?.tips, "");
    try file.write(state.*);
    try resumeReplay(ctx, file, state, false);
}
fn rebasing(ctx: *Ctx) !bool {
    for ([_]Str{ "rebase-merge", "rebase-apply" }) |dir| {
        const path = try std.fs.path.join(ctx.alloc, &.{ try worktree(ctx), dir });
        std.Io.Dir.cwd().access(ctx.io, path, .{}) catch |e| switch (e) {
            error.FileNotFound => continue,
            else => return e,
        };
        return true;
    }
    return false;
}
fn rebaseFile(ctx: *Ctx, r: *const Replay, name: Str) !Str {
    return std.fs.path.join(ctx.alloc, &.{ r.worktree, "rebase-merge", name });
}
fn matchesRange(ctx: *Ctx, r: *const Replay) !bool {
    const span = try fmt(ctx.alloc, "{s}..{s}", .{ r.order[r.step].parent, r.old[r.step] });
    var commits = std.mem.tokenizeAny(u8, try capture(ctx, &.{ "rev-list", "--reverse", span }), "\r\n");
    if (commits.peek() == null) return false;
    for ([_]Str{ "done", "git-rebase-todo" }) |name| {
        const path = try rebaseFile(ctx, r, name);
        const data = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(16 * 1024 * 1024)) catch return false;
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        while (lines.next()) |line| {
            var fields = std.mem.tokenizeAny(u8, line, " \t");
            const action = fields.next() orelse continue;
            if (!eq(action, "pick") and !eq(action, "p")) return false;
            if (!eq(fields.next() orelse return false, commits.next() orelse return false)) return false;
        }
    }
    return commits.next() == null;
}
fn checkStep(ctx: *Ctx, r: *const Replay) !void {
    if (r.token.len == 0 or r.step >= r.order.len or r.step >= r.old.len or r.step > r.tips.len) return ctx.fail("invalid replay step", .{});
    const dir = std.Io.Dir.cwd();
    const marker = try rebaseFile(ctx, r, "smith-step");
    if (dir.readFileAlloc(ctx.io, marker, ctx.alloc, .limited(128))) |saved| {
        if (!eq(saved, r.token)) return ctx.fail("another rebase is in progress", .{});
        return;
    } else |err| if (err != error.FileNotFound) return err;

    const parent = if (r.step == 0) r.root else r.tips[r.step - 1];
    const expected = [_]Str{ parent, r.old[r.step], "detached HEAD" };
    for ([_]Str{ "onto", "orig-head", "head-name" }, expected) |name, value| {
        const data = dir.readFileAlloc(ctx.io, try rebaseFile(ctx, r, name), ctx.alloc, .limited(128)) catch return ctx.fail("cannot verify the active rebase belongs to this stack", .{});
        if (!eq(std.mem.trimEnd(u8, data, "\r\n"), value)) return ctx.fail("another rebase is in progress", .{});
    }
    if (!try matchesRange(ctx, r)) return ctx.fail("active rebase does not match the saved replay range", .{});
    try dir.writeFile(ctx.io, .{ .sub_path = marker, .data = r.token, .flags = .{ .exclusive = true } });
}
fn committed(ctx: *Ctx, r: *const Replay) !bool {
    var before = true;
    var after = true;
    for (r.order, r.old, r.tips) |l, old, new| {
        const tip = try branchTip(ctx, l.branch);
        before = before and eq(tip, old);
        after = after and eq(tip, new);
    }
    if (!before and !after) return ctx.fail("stack branches changed during replay, inspect the saved and current tips before recovery", .{});
    return after;
}
fn resumeReplay(ctx: *Ctx, file: File, state: *State, abort: bool) !void {
    const r = if (state.replay) |*p| p else return ctx.fail("no stack replay in progress", .{});
    if (!eq(try worktree(ctx), r.worktree)) return ctx.fail("resume from the worktree that started this replay", .{});
    const s = state.find(r.stack) orelse return ctx.fail("stack state is incomplete", .{});
    const active = try rebasing(ctx);
    if (active) {
        if (!r.waiting) return ctx.fail("another rebase is in progress", .{});
        try checkStep(ctx, r);
    }
    if (abort) {
        if (r.step == r.order.len and try committed(ctx, r)) return ctx.fail("branch updates already committed, use stack reorder --continue", .{});
        if (active) try git.run(ctx, &.{ "rebase", "--abort" });
    } else {
        while (r.step < r.order.len) {
            const i = r.step;
            const l = &r.order[i];
            const parent = if (i == 0) r.root else r.tips[i - 1];
            if (eq(parent, l.parent)) {
                r.tips[i] = r.old[i];
            } else {
                if (r.waiting) {
                    if (!active) return ctx.fail("interrupted replay has no active rebase, use stack reorder --abort", .{});
                    try git.run(ctx, &.{ "-c", "core.editor=true", "rebase", "--continue" });
                } else {
                    if (try rebasing(ctx)) return ctx.fail("another rebase is in progress", .{});
                    r.waiting = true;
                    r.token = try ctx.nonce();
                    try file.write(state.*);
                    git.run(ctx, &.{ "rebase", "--merge", "--no-rebase-merges", "--no-update-refs", "--reapply-cherry-picks", "--keep-empty", "--empty=keep", "--onto", parent, l.parent, r.old[i] }) catch {
                        if (try rebasing(ctx)) try checkStep(ctx, r);
                        return ctx.fail("resolve and stage conflicts, then run stack reorder --continue, or use --abort", .{});
                    };
                }
                const tip = try rev(ctx, "HEAD");
                if (try git.currentBranch(ctx) != null or eq(tip, parent) or try git.capture(ctx, &.{ "merge-base", "--is-ancestor", parent, tip }) == null) return ctx.fail("unexpected replay result, use stack reorder --abort", .{});
                l.parent = parent;
                r.tips[i] = tip;
                r.waiting = false;
                r.token = "";
            }
            r.step += 1;
            try file.write(state.*);
        }
        if (!try committed(ctx, r)) {
            try checkWorktrees(ctx, r.order, "");
            var refs: std.Io.Writer.Allocating = .init(ctx.alloc);
            for (r.order, r.tips, r.old) |l, new, old| try refs.writer.print("update refs/heads/{s} {s} {s}\n", .{ try git.safeName(ctx, "branch", l.branch), new, old });
            try git.updateRefs(ctx, refs.written());
        }
        s.layers = r.order;
        s.root = r.root;
    }
    try checkout(ctx, r.original);
    state.replay = null;
    try file.write(state.*);
}
