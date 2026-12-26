const std = @import("std");
const json = std.json;
const api = @import("../api.zig");
const actions = @import("../actions.zig");
const git = @import("../git.zig");
const Ctx = @import("../Ctx.zig");
const Tool = @import("Tool.zig");
const Invocation = Tool.Invocation;
const common = @import("gt_common.zig");
const target = @import("gt_target.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const Poll = @import("gt_run.zig").Poll;

pub const answers = [_]Tool.Answer{
    .{ .path = "workflow list", .takes = &common.write_flags, .run = list },
    .{ .path = "workflow view", .takes = &(common.view_flags ++ .{ "ref", "yaml" }), .run = view },
    .{ .path = "workflow run", .takes = &(common.write_flags ++ .{ "ref", "field", "follow", "interval", "timeout" }), .run = dispatch },
};

const fields = shape.sorted(&.{
    .{ .name = "id" }, .{ .name = "name" }, .{ .name = "path" }, .{ .name = "state" }, .{ .name = "url" },
});
const started = shape.sorted(&.{ .{ .name = "id", .as = .int }, .{ .name = "url", .as = .text_or_null } });

fn row(ctx: *Ctx, w: actions.Workflow) !json.Value {
    var o: json.ObjectMap = .empty;
    for (fields, [_][]const u8{ w.file, w.name, w.path, "active", w.url }) |f, v| try o.put(ctx.alloc, f.name, .{ .string = v });
    return .{ .object = o };
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const all = try actions.workflows(&t.client, t.repo, null);
    const items = try ctx.alloc.alloc(json.Value, all.len);
    for (all, items) |w, *item| item.* = try row(ctx, w);
    return p.list(items, fields, &.{ "name", "state", "path" });
}

fn view(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    if (inv.on("yaml") and (inv.on("web") or p.out != null)) return common.usage(ctx, "--yaml requires text output without --web", .{});
    var t = try target.repository(ctx, inv, null);
    const w = try actions.require(&t.client, t.repo, inv.arg(0).?, inv.get("ref"));
    if (inv.on("web")) {
        try ctx.openBrowser(w.url);
    } else if (inv.on("yaml")) {
        try ctx.out.writeAll(if (ctx.stdout_tty) try @import("../term.zig").clean(ctx.alloc, w.text, true) else w.text);
        if (!std.mem.endsWith(u8, w.text, "\n")) try ctx.out.writeByte('\n');
    } else return p.one(try row(ctx, w), fields);
    return 0;
}

fn inputs(ctx: *Ctx, inv: *const Invocation, specs: []const actions.Input) !json.Value {
    var values: json.ObjectMap = .empty;
    for (inv.names, inv.values) |name, pair| {
        if (!std.mem.eql(u8, name, "field")) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse return common.usage(ctx, "use --field NAME=VALUE", .{});
        const key = pair[0..eq];
        for (specs) |spec| {
            if (std.mem.eql(u8, spec.name, key)) break;
        } else return common.usage(ctx, "unknown workflow input {s}", .{key});
        try values.put(ctx.alloc, key, .{ .string = pair[eq + 1 ..] });
    }
    for (specs) |spec| {
        const needed = spec.required and spec.default.len == 0;
        var val = if (values.get(spec.name)) |v| v.string else if (ctx.interactive() and (needed or !inv.given("field"))) blk: {
            const answer = try ctx.prompt(spec.name);
            if (answer.len == 0 and spec.default.len == 0 and !spec.required) continue;
            break :blk if (answer.len == 0) spec.default else answer;
        } else if (needed) return common.usage(ctx, "supply --field {s}=VALUE", .{spec.name}) else continue;
        if (spec.required and val.len == 0) return common.usage(ctx, "input {s} requires a value", .{spec.name});
        if (std.mem.eql(u8, spec.type, "choice") and !surface.contains(spec.options, val)) return common.usage(ctx, "invalid choice for {s}", .{spec.name});
        if (std.mem.eql(u8, spec.type, "number")) _ = std.fmt.parseFloat(f64, val) catch return common.usage(ctx, "input {s} requires a number", .{spec.name});
        if (std.mem.eql(u8, spec.type, "boolean")) {
            const b = surface.boolean(val) orelse return common.usage(ctx, "input {s} requires true or false", .{spec.name});
            val = if (b) "true" else "false";
        }
        try values.put(ctx.alloc, spec.name, .{ .string = val });
    }
    return .{ .object = values };
}

fn dispatch(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const follow = inv.on("follow");
    if (follow and p.out != null) return common.usage(ctx, "--follow requires text output", .{});
    if (!follow and (inv.given("interval") or inv.given("timeout"))) return common.usage(ctx, "--interval and --timeout require --follow", .{});
    const poll = try Poll.init(ctx, inv);
    var t = try target.repository(ctx, inv, null);
    const ref = inv.get("ref") orelse blk: {
        if (!inv.given("repo") and ctx.getenv("GITEA_CLI_REPO") == null) {
            if (try git.currentBranch(ctx)) |branch| {
                _ = try t.client.getValue(try t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, branch)}));
                break :blk branch;
            }
        }
        break :blk shape.text(try t.client.getValue(try t.repo.path(ctx.alloc, "", .{})), "default_branch");
    };
    if (ref.len == 0) return common.usage(ctx, "supply a nonempty --ref", .{});
    const w = try actions.require(&t.client, t.repo, inv.arg(0).?, ref);
    const specs = try actions.dispatchInputs(ctx, w) orelse return ctx.fail("{s} has no workflow_dispatch trigger", .{w.file});
    const values = try inputs(ctx, inv, specs);
    const answer = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/actions/workflows/{s}/dispatches", .{try api.escape(ctx.alloc, w.file)}), .{ .ref = ref, .inputs = values, .return_run_info = true });
    if (ctx.dry_run != null) return 0;
    const id = if (shape.int(answer, "id") > 0) shape.int(answer, "id") else shape.int(answer, "workflow_run_id");
    if (follow) {
        if (id < 1) return ctx.fail("workflow dispatched, but the server did not return a run ID", .{});
        return poll.follow(ctx, .{ .place = &t, .id = @intCast(id) }, null, null);
    }
    var result: json.ObjectMap = .empty;
    try result.put(ctx.alloc, "id", .{ .integer = id });
    try result.put(ctx.alloc, "url", shape.at(answer, "html_url"));
    return p.one(.{ .object = result }, started);
}
