const shared = @import("shared.zig");
const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");

pub const command: cli.Command = .{
    .name = "tag",
    .summary = "Manage a repository's tags on the server.",
    .subs = &.{
        .{ .name = "list", .pages = true, .summary = "List tags.", .flags = &.{ cli.limit_flag, cli.json_flag, cli.repo_flag }, .run = list },
        .{ .name = "view", .summary = "View a tag.", .usage = "<tag>", .min_args = 1, .max_args = 1, .flags = &.{ cli.web_flag, cli.json_flag, cli.repo_flag }, .run = view },
        .{
            .name = "create",
            .summary = "Create a tag.",
            .usage = "<tag>",
            .min_args = 1,
            .max_args = 1,
            .flags = &.{
                .{ .long = "target", .value = "ref", .help = "Branch or commit to tag (default: the default branch)" },
                .{ .long = "message", .short = 'm', .value = "string", .help = "Message of an annotated tag" },
                cli.json_flag,
                cli.repo_flag,
            },
            .run = create,
        },
        .{ .name = "delete", .summary = "Delete a tag.", .usage = "<tag>", .min_args = 1, .max_args = 1, .flags = &.{ cli.yes_flag, cli.repo_flag }, .run = delete },
        shared.command("tag protect", "<pattern>...", "Set tag protection rules."),
        shared.command("tag unprotect", "<pattern>...", "Remove tag protection rules."),
        shared.group("protection", "Inspect tag protection.", &.{shared.command("tag protection list", "", "List protected tag patterns.")}),
    },
};

const Tag = struct {
    name: []const u8,
    id: []const u8 = "",
    message: []const u8 = "",
    commit: ?struct { sha: []const u8 = "", created: ?[]const u8 = null } = null,
    tarball_url: []const u8 = "",
    zipball_url: []const u8 = "",

    fn sha(t: Tag) []const u8 {
        return if (t.commit) |c| c.sha else "";
    }

    /// The API gives a lightweight tag the message of its commit.
    fn annotation(t: Tag) ?[]const u8 {
        return if (std.mem.eql(u8, t.id, t.sha())) null else t.message;
    }
};

fn tagPath(ctx: *Ctx, r: repo.Repo, name: []const u8) ![]const u8 {
    return r.path(ctx.alloc, "/tags/{s}", .{try api.escape(ctx.alloc, name)});
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const values = try client.listValues(try r.path(ctx.alloc, "/tags", .{}), try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.print("No tags in {s}\n", .{try r.fullName(ctx.alloc)});
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Tag, ctx, values)) |t| {
        const message = t.annotation() orelse "";
        const sha = t.sha();
        try table.add(ctx.alloc, &.{
            .{ .text = t.name, .color = .bold },
            .{ .text = sha[0..@min(sha.len, 10)], .color = .dim },
            .{ .text = try term.fit(ctx, message[0 .. std.mem.indexOfScalar(u8, message, '\n') orelse message.len], 60) },
        });
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const value = try client.getValue(try tagPath(ctx, r, args.arg(0).?));
    if (args.has("web")) {
        const path = try std.mem.replaceOwned(u8, ctx.alloc, try api.escape(ctx.alloc, args.arg(0).?), "%2F", "/");
        try ctx.openBrowser(try r.webUrl(ctx.alloc, "/src/tag/{s}", .{path}));
        return 0;
    }
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const t = try api.decode(Tag, ctx, value);
    try term.paint(ctx, ctx.out, .bold, t.name);
    try ctx.out.print("\ncommit:\t{s}\ntarball:\t{s}\nzip:\t{s}\n", .{ t.sha(), t.tarball_url, t.zipball_url });
    if (t.annotation()) |m| try ctx.out.print("\n{s}\n", .{try term.clean(ctx.alloc, std.mem.trimEnd(u8, m, "\n"), true)});
    return 0;
}

fn create(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const Body = struct { tag_name: []const u8, target: ?[]const u8, message: ?[]const u8 };
    const value = try client.sendValue(.POST, try r.path(ctx.alloc, "/tags", .{}), Body{ .tag_name = args.arg(0).?, .target = args.get("target"), .message = args.get("message") });
    if (args.has("json")) try api.printJson(ctx, value);
    try ctx.err.print("✓ Created tag {s} in {s}\n", .{ args.arg(0).?, try r.fullName(ctx.alloc) });
    return 0;
}

fn delete(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const name = args.arg(0).?;
    _ = try client.getValue(try tagPath(ctx, r, name));
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete tag {s} from {s}?", .{ name, try r.fullName(ctx.alloc) }), args.has("yes"))) return 1;
    const path = try tagPath(ctx, r, name);
    const resp = try client.raw(.DELETE, path, .{});
    if (resp.status == 409) return ctx.fail("tag {s} belongs to a release; delete both with `smith release delete {s} --cleanup-tag`", .{ name, name });
    if (!resp.ok()) return client.failStatus(.DELETE, path, resp);
    try ctx.err.print("✓ Deleted tag {s} from {s}\n", .{ name, try r.fullName(ctx.alloc) });
    return 0;
}
