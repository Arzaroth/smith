//! A repository's wiki through the API, for smith and its stand-ins.
const Wiki = @This();

const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("Ctx.zig");
const api = @import("api.zig");
const Repo = @import("repo.zig").Repo;

client: *api.Client,
repo: Repo,

/// What the API calls the page titled `title`: it reads `-` as a space and
/// drops `.md`, unless the name ends in `.-`.
pub fn pageName(alloc: Allocator, title: []const u8) ![]const u8 {
    const literal = std.mem.indexOfScalar(u8, title, '-') != null or std.mem.endsWith(u8, title, ".md");
    return api.escape(alloc, if (literal) try std.fmt.allocPrint(alloc, "{s}.-", .{title}) else title);
}

pub fn path(w: Wiki, comptime suffix: []const u8, args: anytype) ![]const u8 {
    return w.repo.path(w.client.ctx.alloc, "/wiki" ++ suffix, args);
}

fn get(w: Wiki, name: []const u8) !?json.Value {
    const at = try w.path("/page/{s}", .{name});
    const r = try w.client.raw(.GET, at, .{});
    if (r.status == 404) return null;
    return if (r.ok()) try w.client.parseValue(r.body) else w.client.failStatus(.GET, at, r);
}

pub const By = enum {
    title,
    /// Also as page URLs write it, `Getting-Started` for "Getting Started".
    title_or_url,
};

/// The page named, or null. A change must find it by its title: the page of
/// a like-looking URL is another page.
pub fn find(w: Wiki, name: []const u8, by: By) !?json.Value {
    const alloc = w.client.ctx.alloc;
    const title = std.mem.trim(u8, name, " \t\r\n");
    if (try w.get(try pageName(alloc, title))) |page| return page;
    if (std.mem.indexOfScalar(u8, title, '-') == null) return null;
    const other = try w.get(try api.escape(alloc, title)) orelse return null;
    const spaced = try std.mem.replaceOwned(u8, alloc, title, "-", " ");
    if (!std.mem.eql(u8, text(other, "title"), spaced)) return null;
    if (by == .title_or_url) return other;
    return w.client.ctx.fail("no wiki page \"{s}\" in {s}/{s}; did you mean \"{s}\"?", .{ title, w.repo.owner, w.repo.name, spaced });
}

pub fn require(w: Wiki, name: []const u8, by: By) !json.Value {
    if (try w.find(name, by)) |page| return page;
    try w.checkEnabled();
    return w.client.ctx.fail("no wiki page \"{s}\" in {s}/{s}", .{ name, w.repo.owner, w.repo.name });
}

/// The API answers a disabled wiki, one without pages and a missing
/// repository alike, with 404.
pub fn checkEnabled(w: Wiki) !void {
    const info = try w.client.getValue(try w.repo.path(w.client.ctx.alloc, "", .{}));
    const on = if (info == .object) info.object.get("has_wiki") orelse .null else .null;
    if (on == .bool and !on.bool) return w.client.ctx.fail("the wiki of {s}/{s} is disabled", .{ w.repo.owner, w.repo.name });
}

/// Up to `limit` pages, without their contents.
pub fn list(w: Wiki, limit: usize) ![]json.Value {
    const alloc = w.client.ctx.alloc;
    var all: std.ArrayList(json.Value) = .empty;
    const size = @max(2, @min(50, w.client.host.page_size orelse try w.client.maxPageSize() orelse 50));
    var window: usize = 1;
    // A window counts files, not pages, so a short or empty one is not the last.
    while (all.items.len < limit) : (window += 1) {
        const at = try w.path("/pages?page={d}&limit={d}", .{ window, size });
        const r = try w.client.raw(.GET, at, .{});
        if (r.status == 404 and window == 1) {
            try w.checkEnabled();
            break;
        }
        if (!r.ok()) return w.client.failStatus(.GET, at, r);
        const found = try w.client.parseValue(r.body);
        if (found == .array) try all.appendSlice(alloc, found.array.items);
        if (window * size >= files(r.head)) break;
    }
    return all.items[0..@min(all.items.len, limit)];
}

fn files(head: []const u8) usize {
    var lines = std.http.HeaderIterator.init(head);
    while (lines.next()) |h| if (std.ascii.eqlIgnoreCase(h.name, "x-total-count")) return std.fmt.parseInt(usize, h.value, 10) catch 0;
    return 0;
}

pub const Content = struct { title: []const u8, body: []const u8, message: []const u8 = "" };

fn encoded(w: Wiki, c: Content) !struct { title: []const u8, content_base64: []const u8, message: []const u8 } {
    const Encoder = std.base64.standard.Encoder;
    const buf = try w.client.ctx.alloc.alloc(u8, Encoder.calcSize(c.body.len));
    return .{ .title = c.title, .content_base64 = Encoder.encode(buf, c.body), .message = c.message };
}

pub fn create(w: Wiki, c: Content) !json.Value {
    const at = try w.path("/new", .{});
    const r = try w.client.raw(.POST, at, .{ .body = try json.Stringify.valueAlloc(w.client.ctx.alloc, try w.encoded(c), .{}) });
    if (r.status == 404) try w.checkEnabled();
    return if (r.ok()) w.client.parseValue(r.body) else w.client.failStatus(.POST, at, r);
}

fn revision(page: json.Value) []const u8 {
    if (page != .object) return "";
    return text(page.object.get("last_commit") orelse .null, "sha");
}

pub fn checkRevision(w: Wiki, name: []const u8, page: json.Value) !void {
    const old = revision(page);
    const fresh = try w.require(name, .title);
    if (old.len == 0 or !std.mem.eql(u8, revision(fresh), old)) return w.client.ctx.fail("wiki page \"{s}\" changed or its revision could not be verified", .{name});
}

/// Replaces `page`, as `find` returned it. The API would overwrite the page
/// `c.title` already names, so that is refused.
pub fn edit(w: Wiki, page: json.Value, c: Content) !json.Value {
    const current = text(page, "title");
    if (!std.mem.eql(u8, current, c.title)) if (try w.get(try pageName(w.client.ctx.alloc, c.title))) |there| {
        if (!std.mem.eql(u8, text(there, "title"), current)) return w.client.ctx.fail("there is already a wiki page \"{s}\" in {s}/{s}", .{ c.title, w.repo.owner, w.repo.name });
    };
    return w.client.sendValue(.PATCH, try w.path("/page/{s}", .{try pageName(w.client.ctx.alloc, current)}), try w.encoded(c));
}

pub fn delete(w: Wiki, page: json.Value) !void {
    _ = try w.client.call(.DELETE, try w.path("/page/{s}", .{try pageName(w.client.ctx.alloc, text(page, "title"))}), .{});
}

/// `{"commits": [...], "count": n}`, a page of the server's own size.
pub fn revisions(w: Wiki, page: json.Value, number: u32) !json.Value {
    return w.client.getValue(try w.path("/revisions/{s}?page={d}", .{ try pageName(w.client.ctx.alloc, text(page, "title")), number }));
}

/// The text in one of a page's base64 fields.
pub fn decoded(w: Wiki, page: json.Value, field: []const u8) ![]const u8 {
    const alloc = w.client.ctx.alloc;
    const Decoder = std.base64.standard.Decoder;
    const source = text(page, field);
    const size = Decoder.calcSizeForSlice(source) catch return w.client.ctx.fail("the server sent a wiki page that is not base64", .{});
    const buf = try alloc.alloc(u8, size);
    Decoder.decode(buf, source) catch return w.client.ctx.fail("the server sent a wiki page that is not base64", .{});
    return buf;
}

pub fn text(v: json.Value, key: []const u8) []const u8 {
    const x = if (v == .object) v.object.get(key) orelse .null else .null;
    return if (x == .string) x.string else "";
}

test pageName {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("Getting%20Started", try pageName(a, "Getting Started"));
    try std.testing.expectEqualStrings("how-to.-", try pageName(a, "how-to"));
    try std.testing.expectEqualStrings("a.md.-", try pageName(a, "a.md"));
}
