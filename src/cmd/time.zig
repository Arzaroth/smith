const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");
const tracking = @import("../tracking.zig");
const common = @import("common.zig");
const search = @import("search.zig");

const issue_usage = "<issue>";
const yes_repo = &[_]cli.Flag{ cli.yes_flag, cli.repo_flag };

pub const command: cli.Command = .{
    .name = "time",
    .summary = "Log time on issues and pull requests.",
    .subs = &.{
        .{ .name = "list", .summary = "Show time entries in a repository or on one issue.", .usage = "[<issue>]", .max_args = 1, .pages = true, .flags = &.{
            .{ .long = "mine", .help = "List your entries across repositories" },
            .{ .long = "user", .value = "login", .help = "Only entries by this user" },
            cli.limit_flag,
            cli.json_flag,
            cli.repo_flag,
        }, .run = list },
        .{ .name = "status", .summary = "Show your running stopwatches.", .flags = &.{cli.json_flag}, .run = status },
        .{ .name = "create", .summary = "Log a duration such as 1h30m.", .usage = "<issue> <duration>", .min_args = 2, .max_args = 2, .flags = &.{ cli.json_flag, cli.repo_flag }, .run = create },
        .{ .name = "start", .summary = "Start a stopwatch.", .usage = issue_usage, .min_args = 1, .max_args = 1, .flags = &.{cli.repo_flag}, .run = action(.start) },
        .{ .name = "stop", .summary = "Stop a stopwatch and record its time.", .usage = issue_usage, .min_args = 1, .max_args = 1, .flags = &.{cli.repo_flag}, .run = action(.stop) },
        .{ .name = "cancel", .summary = "Discard a running stopwatch.", .usage = issue_usage, .min_args = 1, .max_args = 1, .flags = yes_repo, .run = action(.cancel) },
        .{ .name = "reset", .summary = "Delete your time entries on an issue.", .usage = issue_usage, .min_args = 1, .max_args = 1, .flags = yes_repo, .run = action(.reset) },
        .{ .name = "delete", .summary = "Delete a time entry.", .usage = "<issue> <entry-id>", .min_args = 2, .max_args = 2, .flags = yes_repo, .run = action(.delete) },
    },
};

fn positive(ctx: *Ctx, s: []const u8) !i64 {
    const n = std.fmt.parseInt(i64, s, 10) catch 0;
    if (n <= 0) return ctx.fail("expected a positive number, got {s}", .{s});
    return n;
}

fn issue(ctx: *Ctx, s: []const u8) !i64 {
    return positive(ctx, if (std.mem.startsWith(u8, s, "#")) s[1..] else s);
}

fn status(ctx: *Ctx, args: *const cli.Args) !u8 {
    var client = try search.client(ctx, args);
    const items = try client.listValues("/user/stopwatches", std.math.maxInt(u32), null);
    if (args.has("json")) {
        try api.printJson(ctx, items);
        return 0;
    }
    const Watch = struct { repo_owner_name: []const u8, repo_name: []const u8, issue_index: i64, issue_title: []const u8 = "", seconds: i64 };
    var table: term.Table = .{};
    for (try api.decodeAll(Watch, ctx, items)) |w| try table.add(ctx.alloc, &.{
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{s}/{s}#{d}", .{ w.repo_owner_name, w.repo_name, w.issue_index }), .color = .bold },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}s", .{w.seconds}) },
        .{ .text = w.issue_title },
    });
    try table.write(ctx);
    return 0;
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    var client: api.Client = undefined;
    var path: []const u8 = "/user/times";
    if (args.has("mine")) {
        if (args.has("repo") or args.has("user") or args.arg(0) != null) return ctx.fail("--mine cannot select a repository, issue or user", .{});
        client = try search.client(ctx, args);
    } else {
        const r = try repo.resolve(ctx, args);
        client = try r.client(ctx);
        path = if (args.arg(0)) |n| try r.path(ctx.alloc, "/issues/{d}/times", .{try issue(ctx, n)}) else try r.path(ctx.alloc, "/times", .{});
        path = try common.query(ctx, path, &.{.{ "user", args.get("user") }});
    }
    const items = try client.listValues(path, try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, items);
        return 0;
    }
    const Entry = struct { id: i64, time: i64, user_name: []const u8, issue: ?struct { number: i64, title: []const u8 = "", repository: ?struct { full_name: []const u8 } = null } = null };
    var table: term.Table = .{};
    for (try api.decodeAll(Entry, ctx, items)) |entry| try table.add(ctx.alloc, &.{
        .{ .text = try term.num(ctx, entry.id), .color = .dim },
        .{ .text = entry.user_name },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d}s", .{entry.time}) },
        .{ .text = if (entry.issue) |i| try std.fmt.allocPrint(ctx.alloc, "{s}#{d} {s}", .{ if (i.repository) |r| r.full_name else "", i.number, i.title }) else "" },
    });
    try table.write(ctx);
    return 0;
}

fn create(ctx: *Ctx, args: *const cli.Args) !u8 {
    const n = try issue(ctx, args.arg(0).?);
    const seconds = tracking.spent(args.arg(1).?) orelse return ctx.fail("use a positive duration in whole seconds, such as 1h30m", .{});
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const record = try tracking.record(ctx, &client, try r.path(ctx.alloc, "/issues/{d}", .{n}), seconds);
    if (args.has("json")) try api.printJson(ctx, record) else try ctx.err.print("Logged {d}s on #{d}\n", .{ seconds, n });
    return 0;
}

fn action(comptime verb: tracking.Action) cli.RunFn {
    return struct {
        fn run(ctx: *Ctx, args: *const cli.Args) !u8 {
            const n = try issue(ctx, args.arg(0).?);
            const id: ?i64 = if (verb == .delete) try positive(ctx, args.arg(1).?) else null;
            const r = try repo.resolve(ctx, args);
            var client = try r.client(ctx);
            if (verb != .start and verb != .stop) {
                const what = switch (verb) {
                    .delete => try std.fmt.allocPrint(ctx.alloc, "Delete entry {d}", .{id.?}),
                    .reset => "Delete your time entries",
                    .cancel => "Discard your stopwatch",
                    else => unreachable,
                };
                if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "{s} on {s}#{d}?", .{ what, try r.fullName(ctx.alloc), n }), args.has("yes"))) return 1;
            }
            try tracking.apply(ctx, &client, try r.path(ctx.alloc, "/issues/{d}", .{n}), verb, id);
            return 0;
        }
    }.run;
}
