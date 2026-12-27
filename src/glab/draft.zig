const std = @import("std");
const Ctx = @import("../Ctx.zig");
const File = @import("../state.zig").File;
const config = @import("../config.zig");
const Tool = @import("../shim/Tool.zig");
const shape = @import("../shim/shape.zig");
const common = @import("common.zig");
const mr = @import("mr.zig");
const Str = []const u8;
const Draft = struct { id: i64, body: Str, head: Str, path: Str = "", new_position: i64 = 0, old_position: i64 = 0 };
const Pending = struct { publishing: bool = false, next: i64 = 1, notes: []Draft = &.{} };
pub const answers = [_]Tool.Answer{
    .{ .path = "mr note draft create", .takes = &.{ "repo", "message", "file", "line", "old-line" }, .run = run },
    .{ .path = "mr note draft list", .takes = &(common.read_flags ++ [_]Str{"file"}), .run = run },
    .{ .path = "mr note draft update", .takes = &.{ "repo", "message" }, .run = run },
    .{ .path = "mr note draft delete", .takes = &.{ "repo", "yes" }, .run = run },
    .{ .path = "mr note draft publish", .takes = &.{ "repo", "message", "yes", "reviewer-state" }, .run = run },
};
fn run(ctx: *Ctx, inv: *const Tool.Invocation) !u8 {
    const op = inv.path()["mr note draft ".len..];
    const by_id = common.eql(op, "delete") or common.eql(op, "update");
    const id = if (by_id) try common.id(ctx, inv.positionals[inv.positionals.len - 1], "draft id") else 0;
    const m = try mr.find(ctx, inv, if (by_id and inv.positionals.len == 1) null else inv.arg(0));
    const account = shape.text(try m.at.client.getValue("/user"), "login");
    if (account.len == 0) return ctx.fail("cannot identify the draft owner", .{});
    const key = try std.fmt.allocPrint(ctx.alloc, "{s}\x00{s}\x00{d}\x00{d}", .{ try m.at.spec(), account, m.number, shape.int(m.value, "id") });
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(key, &digest, .{});
    var file = try File.open(ctx, try config.dir(ctx), try std.fmt.allocPrint(ctx.alloc, "drafts-{x}.json", .{digest}));
    defer file.close();
    file.protect = true;
    var pending = try file.read(Pending, .{});
    if (pending.publishing and !common.eql(op, "list") and !common.eql(op, "delete"))
        return ctx.fail("a previous publication may have succeeded, check the review on Forgejo before deleting or recreating these drafts", .{});
    if (common.eql(op, "list")) {
        const json = try common.wantsJson(ctx, inv);
        var selected: std.ArrayList(Draft) = .empty;
        for (pending.notes) |d| {
            if (inv.get("file")) |path| if (!common.eql(path, d.path)) continue;
            if (json) try selected.append(ctx.alloc, d) else {
                try ctx.out.print("{d}\t", .{d.id});
                if (d.path.len != 0) try ctx.out.print("{s}:{d}\t", .{ try common.clean(ctx, d.path), if (d.new_position > 0) d.new_position else -d.old_position });
                try ctx.out.print("{s}\n", .{try common.clean(ctx, d.body)});
            }
        }
        if (json) try @import("../api.zig").printJson(ctx, selected.items);
        return 0;
    }
    if (common.eql(op, "create")) {
        try common.exclusive(ctx, inv, &.{ "line", "old-line" });
        const path = inv.get("file") orelse "";
        const line = inv.get("line") orelse inv.get("old-line");
        if ((path.len > 0) != (line != null)) return common.usage(ctx, "inline drafts require --file and --line or --old-line", .{});
        if (line != null and m.head().len == 0) return ctx.fail("cannot pin a draft without a head commit", .{});
        const pos = if (line) |v| try common.id(ctx, v, "line number") else 0;
        const d = Draft{ .id = pending.next, .body = try common.message(ctx, inv, ""), .head = m.head(), .path = path, .new_position = if (inv.given("line")) pos else 0, .old_position = if (inv.given("old-line")) pos else 0 };
        pending.notes = try std.mem.concat(ctx.alloc, Draft, &.{ pending.notes, &.{d} });
        pending.next += 1;
        try file.write(pending);
        try ctx.out.print("Saved draft {d} for !{d}\n", .{ d.id, m.number });
        return 0;
    }
    if (by_id) {
        for (pending.notes, 0..) |*d, i| {
            if (d.id != id) continue;
            if (common.eql(op, "delete")) {
                if (!try ctx.confirm("Delete this draft?", inv.on("yes"))) return error.Canceled;
                pending.notes = try std.mem.concat(ctx.alloc, Draft, &.{ pending.notes[0..i], pending.notes[i + 1 ..] });
                if (pending.notes.len == 0) pending.publishing = false;
            } else d.body = try common.message(ctx, inv, d.body);
            try file.write(pending);
            return 0;
        }
        return ctx.fail("no draft {d} for !{d}", .{ id, m.number });
    }
    if (pending.notes.len == 0) return ctx.fail("no drafts for !{d}", .{m.number});
    const reviewer_state = try common.choice(ctx, inv, "reviewer-state", &.{ "reviewed", "requested_changes" });
    const event: Str = if (common.eql(reviewer_state, "requested_changes")) "REQUEST_CHANGES" else "COMMENT";
    const Comment = struct { path: Str, body: Str, new_position: i64, old_position: i64 };
    var comments: std.ArrayList(Comment) = .empty;
    var parts: std.ArrayList(Str) = .empty;
    if (inv.get("message")) |msg| try parts.append(ctx.alloc, msg);
    for (pending.notes) |d| {
        if (d.path.len == 0) try parts.append(ctx.alloc, d.body) else {
            if (!common.eql(d.head, m.head())) return ctx.fail("the head changed, recreate inline draft {d} before publishing", .{d.id});
            try comments.append(ctx.alloc, .{ .path = d.path, .body = d.body, .new_position = d.new_position, .old_position = d.old_position });
        }
    }
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Publish {d} drafts on !{d}?", .{ pending.notes.len, m.number }), inv.on("yes"))) return error.Canceled;
    const path = try m.at.path("/pulls/{d}/reviews", .{m.number});
    const body = try std.json.Stringify.valueAlloc(ctx.alloc, .{ .event = event, .commit_id = m.head(), .body = try std.mem.join(ctx.alloc, "\n\n", parts.items), .comments = comments.items }, .{});
    pending.publishing = true;
    try file.write(pending);
    const response = try m.at.client.raw(.POST, path, .{ .body = body });
    if (!response.ok()) {
        if (response.status >= 400 and response.status < 500 and response.status != 408) {
            pending.publishing = false;
            try file.write(pending);
        }
        return m.at.client.failStatus(.POST, path, response);
    }
    const made = try m.at.client.parseValue(response.body);
    const number = shape.int(made, "id");
    pending.notes = &.{};
    pending.publishing = false;
    file.write(pending) catch return ctx.fail("Forgejo accepted review {d} on !{d}, but local cleanup failed. Do not publish it again", .{ number, m.number });
    try ctx.out.print("Published review {d} on !{d}\n", .{ number, m.number });
    return 0;
}
