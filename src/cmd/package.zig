const std = @import("std");
const Ctx = @import("../Ctx.zig");
const cli = @import("../cli.zig");
const api = @import("../api.zig");
const Registry = @import("../packages.zig");
const owner = cli.Flag{ .long = "owner", .value = "name", .help = "Package owner (default your account)" };
const host = cli.Flag{ .long = "hostname", .value = "host", .help = "Forgejo server" };
const scope = [_]cli.Flag{ owner, host };
const read = scope ++ [_]cli.Flag{cli.json_flag};
const paged = read ++ [_]cli.Flag{cli.limit_flag};

pub const command: cli.Command = .{ .name = "package", .summary = "Manage packages in a Forgejo registry.", .subs = &.{
    .{ .name = "list", .summary = "List package versions.", .flags = &(paged ++ [_]cli.Flag{ .{ .long = "type", .value = "type", .help = "Filter by package type" }, .{ .long = "search", .value = "text", .help = "Search package names" } }), .run = run(.list) },
    .{ .name = "versions", .summary = "List versions of a package.", .usage = "<type> <name>", .min_args = 2, .max_args = 2, .flags = &paged, .run = run(.versions) },
    .{ .name = "view", .summary = "Show a package and its files.", .usage = "<type> <name> [version]", .min_args = 2, .max_args = 3, .flags = &read, .run = run(.view) },
    .{ .name = "upload", .summary = "Upload files to a generic package.", .usage = "<name> <version> <file>...", .min_args = 3, .max_args = std.math.maxInt(usize), .flags = &scope, .run = run(.upload) },
    .{ .name = "delete", .summary = "Delete one package version.", .usage = "<type> <name> <version>", .min_args = 3, .max_args = 3, .flags = &(scope ++ [_]cli.Flag{cli.yes_flag}), .run = run(.delete) },
    .{ .name = "link", .summary = "Link a package to a repository of its owner.", .usage = "<type> <name> <repository>", .min_args = 3, .max_args = 3, .flags = &scope, .run = run(.link) },
    .{ .name = "unlink", .summary = "Remove a package's repository link.", .usage = "<type> <name>", .min_args = 2, .max_args = 2, .flags = &scope, .run = run(.unlink) },
} };
const Action = enum { list, versions, view, upload, delete, link, unlink };
fn run(comptime action: Action) *const fn (*Ctx, *const cli.Args) anyerror!u8 {
    return struct {
        fn execute(ctx: *Ctx, args: *const cli.Args) !u8 {
            var client = try @import("search.zig").client(ctx, args);
            const login = args.get("owner") orelse client.host.user orelse (try api.decode(struct { login: []const u8 }, ctx, try client.getValue("/user"))).login;
            const reg = Registry{ .client = &client, .owner = login };
            const kind = args.arg(0) orelse "";
            const name = args.arg(1) orelse "";
            switch (action) {
                .list, .versions => {
                    const items = try reg.list(if (action == .list) args.get("type") else kind, args.get("search"), if (action == .versions) name else null, try args.int("limit", 30));
                    if (args.has("json")) try api.printJson(ctx, items) else for (items) |item| try show(ctx, item);
                },
                .view => {
                    const item = try reg.view(kind, name, args.arg(2));
                    if (args.has("json")) try api.printJson(ctx, item) else {
                        try show(ctx, item);
                        const data = try api.decode(struct { files: []const struct { name: []const u8 } }, ctx, item);
                        for (data.files) |f| try ctx.out.print("  {s}\n", .{try @import("../term.zig").clean(ctx.alloc, f.name, false)});
                    }
                },
                .upload => {
                    const paths = try ctx.alloc.dupe([]const u8, args.positionals[2..]);
                    if (ctx.cwd) |dir| for (paths) |*path| {
                        if (!std.fs.path.isAbsolute(path.*)) path.* = try std.fs.path.join(ctx.alloc, &.{ dir, path.* });
                    };
                    try reg.upload(kind, name, paths);
                },
                .link, .unlink => try reg.link(kind, name, args.arg(2)),
                .delete => {
                    if (!args.has("yes") and !try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete {s}/{s}/{s}@{s}?", .{ login, kind, name, args.arg(2).? }), false)) return error.Canceled;
                    try reg.delete(kind, name, args.arg(2));
                },
            }
            return 0;
        }
    }.execute;
}

fn show(ctx: *Ctx, v: std.json.Value) !void {
    const item = try api.decode(struct { type: []const u8, name: []const u8, version: []const u8 }, ctx, v);
    const line = try std.mem.join(ctx.alloc, "\t", &.{ item.type, item.name, item.version });
    try ctx.out.print("{s}\n", .{try @import("../term.zig").clean(ctx.alloc, line, false)});
}
