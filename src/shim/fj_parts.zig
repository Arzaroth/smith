//! What fj's organization and user commands share: flag values, pages,
//! questions, labels and dates as fj prints them to a pipe.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("fj_common.zig");
const render = @import("fj_render.zig");
const shape = @import("shape.zig");
const term = @import("../term.zig");
const Invocation = @import("surface.zig").Invocation;

/// A flag that takes one of a few words; anything else is a usage error.
pub fn choice(ctx: *Ctx, inv: *const Invocation, comptime T: type, flag: []const u8) !?T {
    const word = inv.get(flag) orelse return null;
    return std.meta.stringToEnum(T, word) orelse common.usage(ctx, "invalid value \"{s}\" for --{s}: use one of {s}", .{ word, flag, comptime names(T) });
}

fn names(comptime T: type) []const u8 {
    comptime var out: []const u8 = "";
    inline for (std.meta.fieldNames(T), 0..) |name, i| out = out ++ (if (i > 0) ", " else "") ++ name;
    return out;
}

pub fn boolean(ctx: *Ctx, inv: *const Invocation, flag: []const u8) !?bool {
    return if (try choice(ctx, inv, enum { true, false }, flag)) |b| b == .true else null;
}

pub fn page(ctx: *Ctx, inv: *const Invocation) !u32 {
    const text = inv.get("page") orelse return 1;
    return std.fmt.parseInt(u32, text, 10) catch common.usage(ctx, "invalid value \"{s}\" for --page", .{text});
}

pub fn id(ctx: *Ctx, inv: *const Invocation) !i64 {
    const text = inv.arg(0).?;
    return std.fmt.parseInt(i64, text, 10) catch common.usage(ctx, "invalid id \"{s}\"", .{text});
}

/// Every value of a flag given several times.
pub fn all(ctx: *Ctx, inv: *const Invocation, flag: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| if (std.mem.eql(u8, n, flag)) try out.append(ctx.alloc, v);
    return out.items;
}

/// An API path whose arguments are escaped.
pub fn path(ctx: *Ctx, comptime fmt: []const u8, args: anytype) ![]const u8 {
    var escaped: @TypeOf(args) = args;
    inline for (&escaped) |*a| a.* = try api.escape(ctx.alloc, a.*);
    return std.fmt.allocPrint(ctx.alloc, fmt, escaped);
}

pub const Listed = struct { items: []const json.Value, total: u64 };

/// One page as the server cuts it, and how many items it says there are.
pub fn list(client: *api.Client, at: []const u8) !Listed {
    const r = try client.call(.GET, at, .{});
    const v = try client.parseValue(r.body);
    return .{ .items = if (v == .array) v.array.items else &.{}, .total = count(r.head) orelse 0 };
}

pub fn count(head: []const u8) ?u64 {
    var headers = std.mem.splitSequence(u8, head, "\r\n");
    while (headers.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(line[0..colon], "x-total-count")) return std.fmt.parseInt(u64, std.mem.trim(u8, line[colon + 1 ..], " "), 10) catch null;
    }
    return null;
}

pub fn pages(total: u64, size: u64) u64 {
    return total / size + @as(u64, @intFromBool(total % size != 0));
}

/// fj's yes or no: the question goes to standard output with nothing after
/// it, and whatever is not a yes, the end of input included, is a no.
pub fn agreed(ctx: *Ctx, comptime question: []const u8, args: anytype) !bool {
    try ctx.out.print(question, args);
    try ctx.out.flush();
    var discard: std.Io.Writer.Discarding = .init(&.{});
    const err = ctx.err;
    ctx.err = &discard.writer;
    defer ctx.err = err;
    const answer = try ctx.promptOrEnd("") orelse return false;
    for ([_][]const u8{ "Yes", "yes", "Y", "y" }) |yes| if (std.mem.eql(u8, answer, yes)) return true;
    return false;
}

pub fn me(ctx: *Ctx, client: *api.Client) ![]const u8 {
    const login = shape.text(try client.getValue("/user"), "login");
    return if (login.len > 0) login else ctx.fail("the server did not say who you are", .{});
}

/// `Full Name (name)`, or the name alone.
pub fn named(ctx: *Ctx, item: json.Value, key: []const u8) ![]const u8 {
    const name = try render.line(ctx, item, key);
    const full = try render.line(ctx, item, "full_name");
    return if (full.len == 0) name else std.fmt.allocPrint(ctx.alloc, "{s} ({s})", .{ full, name });
}

/// A label on its colour, which fj writes to a pipe as well; an exclusive
/// one has its scope on a darker shade.
pub fn label(ctx: *Ctx, item: json.Value) ![]const u8 {
    const name = try render.line(ctx, item, "name");
    const hex = std.mem.trimStart(u8, shape.text(item, "color"), "#");
    var rgb: [3]u8 = undefined;
    if (hex.len != 6 or !valid: {
        _ = std.fmt.hexToBytes(&rgb, hex) catch break :valid false;
        break :valid true;
    }) return ctx.fail("the label {s} has no colour", .{name});
    const slash = if (shape.on(item, "exclusive")) std.mem.indexOfScalar(u8, name, '/') else null;
    const cut = slash orelse return painted(ctx, rgb, name);
    var dark = rgb;
    for (&dark) |*c| c.* = @intCast(@as(u32, c.*) * 85 / 100);
    return std.mem.concat(ctx.alloc, u8, &.{ try painted(ctx, dark, name[0..cut]), try painted(ctx, rgb, name[cut + 1 ..]) });
}

fn painted(ctx: *Ctx, rgb: [3]u8, text: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, "\x1b[48;2;{d};{d};{d}m {s} ", .{ rgb[0], rgb[1], rgb[2], text });
}

const Clock = struct { year: u16, month: u8, day: u8, hour: u8, minute: u8, second: u8 };

/// The day and time a timestamp spells out, in its own offset.
fn clock(text: []const u8) ?Clock {
    if (text.len < 19) return null;
    var out: Clock = .{ .year = std.fmt.parseInt(u16, text[0..4], 10) catch return null, .month = 0, .day = 0, .hour = 0, .minute = 0, .second = 0 };
    inline for (.{ "month", "day", "hour", "minute", "second" }, 0..) |field, i|
        @field(out, field) = std.fmt.parseInt(u8, text[5 + i * 3 ..][0..2], 10) catch return null;
    return if (out.month >= 1 and out.month <= 12) out else null;
}

/// `Dec 26, 2026`
pub fn date(ctx: *Ctx, text: []const u8) ![]const u8 {
    const c = clock(text) orelse return "?";
    const months = "JanFebMarAprMayJunJulAugSepOctNovDec";
    return std.fmt.allocPrint(ctx.alloc, "{s} {d}, {d}", .{ months[(c.month - 1) * 3 ..][0..3], c.day, c.year });
}

/// `1/2/26, 12:04:05 AM`, with the narrow space CLDR puts before AM.
pub fn moment(ctx: *Ctx, text: []const u8) ![]const u8 {
    const c = clock(text) orelse return "?";
    return std.fmt.allocPrint(ctx.alloc, "{d}/{d}/{d:0>2}, {d}:{d:0>2}:{d:0>2}\u{202f}{s}", .{ c.month, c.day, c.year % 100, if (c.hour % 12 == 0) 12 else c.hour % 12, c.minute, c.second, if (c.hour < 12) "AM" else "PM" });
}

/// Repositories by name, one a line.
pub fn repositories(ctx: *Ctx, items: []const json.Value) !void {
    for (items) |r| try ctx.out.print("- {s}\n", .{try render.line(ctx, r, "full_name")});
}

/// The last lines of a list cut into pages of twenty by fj itself.
pub fn footer(ctx: *Ctx, first: u64, returned: usize, total: u64, page_number: u32, size: u64) !void {
    const end = first + returned;
    const results = @max(total, end);
    try ctx.out.print("Showing {d}\u{2014}{d} of {d} results ({d}/{d})\n{s}\n", .{ first + 1, end, results, page_number, pages(results, size), if (results > size) "View more with the --page flag" else "" });
}

/// What someone did, one line each; what fj has no words for is left out.
pub fn activities(ctx: *Ctx, feed: []const json.Value) !void {
    for (feed) |a| try activity(ctx, a);
}

fn activity(ctx: *Ctx, a: json.Value) !void {
    const Op = enum { create_repo, rename_repo, star_repo, watch_repo, commit_repo, create_issue, create_pull_request, transfer_repo, push_tag, comment_issue, merge_pull_request, auto_merge_pull_request, close_issue, reopen_issue, close_pull_request, reopen_pull_request, delete_tag, delete_branch, approve_pull_request, reject_pull_request, comment_pull, publish_release };
    const op = std.meta.stringToEnum(Op, shape.text(a, "op_type")) orelse return;
    const w = ctx.out;
    const who = try render.line(ctx, a, "act_user.login");
    const where = try render.line(ctx, a, "repo.full_name");
    const content = try render.line(ctx, a, "content");
    const ref = try render.line(ctx, a, "ref_name");
    const branch = if (std.mem.startsWith(u8, ref, "refs/heads/")) ref["refs/heads/".len..] else ref;
    const did: []const u8 = switch (op) {
        .create_repo => {
            const parent = try render.line(ctx, a, "repo.parent.full_name");
            if (parent.len > 0) return w.print("{s} forked repository {s} to {s}\n", .{ who, parent, where });
            return w.print("{s} created {s} {s}\n", .{ who, if (shape.on(a, "repo.mirror")) "mirror" else "repository", where });
        },
        .rename_repo => return w.print("{s} renamed repository from \\\"{s}\\\" to {s}\n", .{ who, content, where }),
        .transfer_repo => return w.print("{s} transferred repository \\\"{s}\\\" to {s}\n", .{ who, content, where }),
        .star_repo => return w.print("{s} starred repository {s}\n", .{ who, where }),
        .watch_repo => return w.print("{s} watched repository {s}\n", .{ who, where }),
        .commit_repo => return if (content.len > 0) w.print("{s} pushed to {s} on {s}\n", .{ who, branch, where }),
        .push_tag => return w.print("{s} pushed tag {s} to {s}\n", .{ who, branch, where }),
        .delete_tag => return w.print("{s} deleted tag {s} from {s}\n", .{ who, branch, where }),
        .delete_branch => return w.print("{s} deleted branch {s} from {s}\n", .{ who, branch, where }),
        .publish_release => return w.print("{s} created release {s} on {s}\n", .{ who, content, where }),
        .create_issue => "opened issue",
        .create_pull_request => "created pull request",
        .comment_issue => "commented on issue",
        .merge_pull_request, .auto_merge_pull_request => "merged pull request",
        .close_issue => "closed issue",
        .reopen_issue => "reopened issue",
        .close_pull_request => "closed pr",
        .reopen_pull_request => "reopened pr",
        .approve_pull_request => "approved",
        .reject_pull_request => "suggested changes for",
        .comment_pull => "commented on pull request",
    };
    try w.print("{s} {s} {s}#{s}\n", .{ who, did, where, try term.clean(ctx.alloc, try number(ctx, shape.text(a, "content")), false) });
}

/// The issue number in an activity's content: `["5","title"]`, or `5|title`
/// from older servers.
pub fn number(ctx: *Ctx, content: []const u8) ![]const u8 {
    if (json.parseFromSliceLeaky(json.Value, ctx.alloc, content, .{})) |v| {
        if (v == .array and v.array.items.len > 0 and v.array.items[0] == .string) return v.array.items[0].string;
    } else |_| {}
    return content[0 .. std.mem.indexOfScalar(u8, content, '|') orelse content.len];
}

test count {
    try std.testing.expectEqual(41, count("HTTP/1.1 200 OK\r\nX-Total-Count: 41\r\n\r\n").?);
    try std.testing.expectEqual(null, count("HTTP/1.1 200 OK\r\n\r\n"));
    try std.testing.expectEqual(3, pages(41, 20));
    try std.testing.expectEqual(0, pages(0, 20));
}
