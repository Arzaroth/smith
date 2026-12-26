const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};

const place = common.repo_flags ++ [_][]const u8{ "host", "user" };
const destructive = place ++ [_][]const u8{"yes"};
pub const answers = [_]Tool.Answer{
    .{ .path = "time list", .takes = &(common.in_repo ++ [_][]const u8{ "issue", "mine", "since", "total", "until", "username" }), .run = list },
    .{ .path = "time status", .takes = &(@import("output.zig").flags ++ [_][]const u8{ "host", "user" }), .run = status },
    .{ .path = "time create", .takes = &common.write_flags, .run = change },
    .{ .path = "time delete", .takes = &destructive, .run = change },
    .{ .path = "time reset", .takes = &destructive, .run = change },
    .{ .path = "time start", .takes = &place, .run = change },
    .{ .path = "time stop", .takes = &place, .run = change },
    .{ .path = "time cancel", .takes = &destructive, .run = change },
};

const records = shape.sorted(&.{
    .{ .name = "created_at", .from = "created", .as = .time },
    .{ .name = "id", .as = .int },
    .{ .name = "issue_number", .as = .int },
    .{ .name = "issue_title", .from = "issue.title" },
    .{ .name = "issue_url", .from = "issue.html_url" },
    .{ .name = "repository" },
    .{ .name = "seconds", .from = "time", .as = .int },
    .{ .name = "user", .from = "user_name" },
});
const watches = shape.sorted(&.{
    .{ .name = "issue_number", .from = "issue_index", .as = .int },
    .{ .name = "issue_title" },
    .{ .name = "repository" },
    .{ .name = "seconds", .as = .int },
    .{ .name = "started_at", .from = "created", .as = .time },
});

fn status(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    const items = try client.listValues("/user/stopwatches", std.math.maxInt(u32), null);
    for (items) |*item| {
        if (item.* != .object) return ctx.fail("invalid stopwatch", .{});
        try item.object.put(ctx.alloc, "repository", shapes.string(try std.fmt.allocPrint(ctx.alloc, "{s}/{s}", .{ shape.text(item.*, "repo_owner_name"), shape.text(item.*, "repo_name") })));
    }
    return p.list(items, watches, &.{ "repository", "issue_number", "issue_title", "seconds" });
}

fn enrich(ctx: *Ctx, item: *json.Value, repo: []const u8, number: ?u64) !void {
    if (item.* != .object) return ctx.fail("invalid time record", .{});
    const full = shape.text(item.*, "issue.repository.full_name");
    try item.object.put(ctx.alloc, "repository", shapes.string(if (full.len == 0) repo else full));
    try item.object.put(ctx.alloc, "issue_number", .{ .integer = if (number) |n| std.math.cast(i64, n) orelse return common.usage(ctx, "issue number is too large", .{}) else shape.int(item.*, "issue.number") });
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("total") and p.out != null) return common.usage(ctx, "--total requires text output", .{});
    const range = try common.range(ctx, inv);
    var client: api.Client = undefined;
    var repo: []const u8 = "";
    var path: []const u8 = "/user/times";
    if (inv.on("mine")) {
        if (inv.given("repo") or inv.given("remote") or inv.given("issue") or inv.given("username") or ctx.getenv("GITEA_CLI_REPO") != null) return common.usage(ctx, "--mine cannot select a repository, issue or user", .{});
        client = try target.server(ctx, inv);
    } else {
        const selected = try common.references(ctx, inv, if (inv.get("issue")) |arg| &.{arg} else &.{});
        const r = selected.place.repo;
        repo = try r.fullName(ctx.alloc);
        path = if (selected.numbers.len == 1) try r.path(ctx.alloc, "/issues/{d}/times", .{selected.numbers[0]}) else try r.path(ctx.alloc, "/times", .{});
        client = selected.place.client;
    }
    var q = try common.Query.init(ctx, "{s}", .{path});
    try q.add("user", try common.person(ctx, &client, inv.get("username")));
    try q.add("since", range.since);
    try q.add("before", range.until);
    const items = try ctx.alloc.dupe(json.Value, try p.fetch(&client, q.path.items, null));
    var total: i128 = 0;
    for (items) |*item| {
        try enrich(ctx, item, repo, null);
        total += shape.int(item.*, "time");
    }
    _ = try p.list(items, records, &.{ "id", "repository", "issue_number", "user", "seconds", "issue_title" });
    if (inv.on("total") or (ctx.stdout_tty and p.out == null and items.len > 0)) {
        const seconds = @abs(total);
        try ctx.out.writeAll(if (total < 0) "Total: -" else "Total: ");
        if (seconds >= 3600) try ctx.out.print("{d}h", .{seconds / 3600});
        if (seconds >= 60) try ctx.out.print("{d}m", .{seconds / 60 % 60});
        try ctx.out.print("{d}s\n", .{seconds % 60});
    }
    return 0;
}

fn spent(raw: []const u8) ?i64 {
    var total: f64 = 0;
    var i: usize = 0;
    while (i < raw.len) {
        if (std.ascii.isWhitespace(raw[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < raw.len and (std.ascii.isDigit(raw[i]) or raw[i] == '.')) i += 1;
        if (start == i or i == raw.len) return null;
        const n = std.fmt.parseFloat(f64, raw[start..i]) catch return null;
        total += n * switch (raw[i]) {
            'h' => @as(f64, 3600),
            'm' => @as(f64, 60),
            's' => @as(f64, 1),
            else => return null,
        };
        i += 1;
    }
    return if (total > 0 and total <= 9223372036 and total == @floor(total)) @intFromFloat(total) else null;
}

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const sel = try common.references(ctx, inv, inv.positionals[0..1]);
    var t = sel.place;
    const n = sel.numbers[0];
    const base = try t.repo.path(ctx.alloc, "/issues/{d}", .{n});
    const verb = inv.path()["time ".len..];
    if (eql(u8, verb, "create")) {
        const seconds = spent(inv.arg(1).?) orelse return common.usage(ctx, "expected a positive duration in whole seconds, such as 1h25m", .{});
        var item = try t.client.sendValue(.POST, try std.mem.concat(ctx.alloc, u8, &.{ base, "/times" }), .{ .time = seconds });
        if (ctx.dry_run != null) return 0;
        try enrich(ctx, &item, try t.repo.fullName(ctx.alloc), n);
        return p.one(item, records);
    }
    const running = eql(u8, verb, "start") or eql(u8, verb, "stop");
    const suffix = if (eql(u8, verb, "delete")) blk: {
        const id = std.fmt.parseInt(i64, inv.arg(1).?, 10) catch 0;
        if (id <= 0) return common.usage(ctx, "expected a positive time record ID", .{});
        break :blk try std.fmt.allocPrint(ctx.alloc, "/times/{d}", .{id});
    } else if (eql(u8, verb, "reset")) "/times" else if (running) try std.mem.concat(ctx.alloc, u8, &.{ "/stopwatch/", verb }) else "/stopwatch/delete";
    if (!running) try common.confirm(ctx, inv, "{s} for {s}#{d}?", .{ inv.path(), try t.repo.fullName(ctx.alloc), n });
    _ = try t.client.call(if (running) .POST else .DELETE, try std.mem.concat(ctx.alloc, u8, &.{ base, suffix }), .{});
    return 0;
}
