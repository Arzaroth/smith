//! `gt api`: a request as given, its pages one a line as they came.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const git = @import("../git.zig");
const api_command = @import("../cmd/api.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "api", .takes = &.{ "host", "user", "repo", "remote", "method", "input", "field", "raw-field", "header", "include", "verbose", "paginate", "slurp", "max-pages", "output-file", "silent", "jq" }, .run = request },
};

const methods = [_][]const u8{ "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS" };

fn request(ctx: *Ctx, inv: *const Invocation) !u8 {
    const saved: ?[]const u8 = if (inv.get("output-file")) |f| (if (std.mem.eql(u8, f, "-")) null else f) else null;
    const paginate = inv.on("paginate");
    const slurp = inv.on("slurp");
    const silent = inv.on("silent");
    const fields = inv.given("field") or inv.given("raw-field");
    for ([_]struct { bool, []const u8 }{
        .{ silent and inv.given("jq"), "--silent cannot be combined with --jq" },
        .{ silent and saved != null, "--silent cannot be combined with --output-file" },
        .{ ctx.dry_run != null and saved != null, "--dry-run cannot be combined with --output-file" },
        .{ inv.given("input") and inv.get("input").?.len == 0, "--input requires a file path or -" },
        .{ inv.given("input") and fields, "--input cannot be combined with API fields" },
        .{ slurp and !paginate, "--slurp requires --paginate" },
        .{ slurp and inv.given("jq"), "--slurp cannot be combined with --jq" },
        .{ inv.given("output-file") and inv.get("output-file").?.len == 0, "supply --output-file, or --output-file - for stdout" },
    }) |rule| if (rule[0]) return common.usage(ctx, "{s}", .{rule[1]});

    const method_name = try std.ascii.allocUpperString(ctx.alloc, inv.get("method") orelse if (fields or inv.given("input")) "POST" else "GET");
    if (!surface.contains(&methods, method_name)) return common.usage(ctx, "invalid HTTP method \"{s}\"; use one of GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS", .{method_name});
    const method = std.meta.stringToEnum(std.http.Method, method_name).?;
    if (paginate and (method != .GET or inv.given("input"))) return common.usage(ctx, "--paginate requires a body-free GET request", .{});
    const max_pages = if (inv.get("max-pages")) |v| std.fmt.parseInt(u32, v, 10) catch 0 else 1000;
    if (max_pages < 1) return common.usage(ctx, "--max-pages must be positive", .{});
    const file: ?[]const u8 = if (saved) |f| try newFile(ctx, f) else null;

    const headers = try requestHeaders(ctx, inv);
    const given = try requestFields(ctx, inv);
    const located = try locate(ctx, inv);
    var client = located.client;
    var endpoint = located.endpoint;
    var body: ?[]const u8 = if (inv.get("input")) |path| try common.readInput(ctx, path) else null;
    if (given.count() > 0) {
        if (method == .GET or method == .HEAD) {
            endpoint = try withQuery(ctx, endpoint, given);
        } else body = try json.Stringify.valueAlloc(ctx.alloc, json.Value{ .object = given }, .{});
    }

    ctx.jq = if (ctx.dry_run == null) inv.get("jq") else null;
    var kept: std.Io.Writer.Allocating = .init(ctx.alloc);
    const stdout = ctx.out;
    if (file != null) ctx.out = &kept.writer;
    defer ctx.out = stdout;
    var pages: Pages = .{};
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var count: u32 = 0;
    var slurped: std.ArrayList([]const u8) = .empty;
    const failed: ?u16 = while (true) {
        if (paginate and (try seen.getOrPut(ctx.alloc, endpoint)).found_existing) return ctx.fail("API pagination link repeats an earlier page", .{});
        if (inv.on("verbose")) try requestHead(&client, method, endpoint, headers);
        const r = try client.raw(method, endpoint, .{ .body = body, .extra_headers = headers });
        if (count > 0 and pages.probing and r.ok() and pages.past(r)) break null;
        if (count >= max_pages) {
            if (try stopped(ctx, inv, max_pages)) break null;
            return 1;
        }
        count += 1;
        if (inv.on("include") or inv.on("verbose")) try responseHead(ctx, r.head, inv.on("verbose"));
        const answer = if (paginate and r.ok() and std.mem.eql(u8, header(r.head, "x-total-count") orelse "", "0") and std.mem.eql(u8, trimmed(r.body), "null")) "[]" else r.body;
        if (slurp and r.ok()) {
            const page = trimmed(answer);
            if (page.len > 0) {
                if (!try json.validate(ctx.alloc, page)) return ctx.fail("--slurp needs JSON pages, but {s} did not answer with JSON", .{endpoint});
                try slurped.append(ctx.alloc, page);
            }
        } else if (!silent) {
            if (!r.ok()) ctx.jq = null;
            try write(ctx, r, answer, paginate, file != null);
        }
        if (!r.ok()) break r.status;
        if (!paginate) break null;
        const next = try pages.after(ctx, endpoint, r, answer) orelse break null;
        if (count >= max_pages and !pages.probing) {
            if (try stopped(ctx, inv, max_pages)) break null;
            return 1;
        }
        endpoint = next;
    };
    if (slurp and !silent and failed == null) {
        const all = try std.fmt.allocPrint(ctx.alloc, "[{s}]", .{try std.mem.join(ctx.alloc, ",", slurped.items)});
        try api_command.writeBody(ctx, all);
        if (!ctx.stdout_tty or file != null) try ctx.out.writeByte('\n');
    }
    if (file) |path| if (failed == null or count == 1) {
        ctx.out = stdout;
        std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = kept.written(), .flags = .{ .exclusive = true } }) catch |e| return ctx.fail("cannot write {s}: {t}", .{ path, e });
    };
    const status = failed orelse return 0;
    try ctx.err.print("the server answered HTTP {d}\n", .{status});
    return if (status == 401) error.AuthRequired else 1;
}

/// Whether reaching `--max-pages` is what was asked for.
fn stopped(ctx: *Ctx, inv: *const Invocation, pages: u32) !bool {
    const s = if (pages == 1) "" else "s";
    if (!inv.given("max-pages")) return ctx.fail("--paginate stopped after {d} page{s} and more pages exist; raise --max-pages", .{ pages, s });
    try common.warn(ctx, "Stopped after {d} page{s} as --max-pages asks; more pages exist", .{ pages, s });
    return true;
}

fn newFile(ctx: *Ctx, given: []const u8) ![]const u8 {
    const cwd = std.Io.Dir.cwd();
    const path = try common.inCwd(ctx, given);
    if (cwd.statFile(ctx.io, path, .{})) |s| {
        if (s.kind == .directory) return common.usage(ctx, "{s} is a directory; pass a file path inside it", .{given});
        return common.usage(ctx, "{s} already exists", .{given});
    } else |_| {}
    const dir = std.fs.path.dirname(path) orelse ".";
    const s = cwd.statFile(ctx.io, dir, .{}) catch return common.usage(ctx, "{s} is not an existing directory", .{dir});
    if (s.kind != .directory) return common.usage(ctx, "{s} is not an existing directory", .{dir});
    return path;
}

const Located = struct { client: api.Client, endpoint: []const u8 };

fn locate(ctx: *Ctx, inv: *const Invocation) !Located {
    var endpoint = inv.arg(0).?;
    const placeholders = [_][]const u8{ "{owner}", "{repo}", "{branch}" };
    var bare = endpoint;
    for (placeholders) |p| bare = try std.mem.replaceOwned(u8, ctx.alloc, bare, p, "");
    if (std.mem.indexOfAny(u8, bare, "{}") != null) return common.usage(ctx, "unsupported API placeholder; use {{owner}}, {{repo}}, and {{branch}}", .{});
    var values = [_][]const u8{ "", "", "" };
    if (std.mem.indexOf(u8, endpoint, "{branch}") != null) {
        values[2] = try git.currentBranch(ctx) orelse "";
        if (values[2].len == 0) return common.usage(ctx, "{{branch}} requires a checked-out Git branch", .{});
    }
    var client: api.Client = undefined;
    if (inv.given("repo") or inv.given("remote") or (ctx.getenv("GITEA_CLI_REPO") orelse @as([]const u8, "")).len != 0 or
        std.mem.indexOf(u8, endpoint, "{owner}") != null or std.mem.indexOf(u8, endpoint, "{repo}") != null)
    {
        const t = try target.repository(ctx, inv, null);
        client = t.client;
        values[0] = t.repo.owner;
        values[1] = t.repo.name;
    } else client = try api.Client.init(ctx, try target.requireLogin(ctx, inv));
    for (placeholders, values) |p, v| endpoint = try std.mem.replaceOwned(u8, ctx.alloc, endpoint, p, try api.escape(ctx.alloc, v));

    if (std.mem.indexOf(u8, endpoint, "://") != null) {
        const base = try client.host.apiBase(ctx.alloc);
        if (!std.ascii.startsWithIgnoreCase(endpoint, base) or !std.mem.startsWith(u8, endpoint[base.len..], "/"))
            return common.usage(ctx, "expected a URL under {s}/, got {s}", .{ base, endpoint });
        endpoint = endpoint[base.len..];
    } else {
        endpoint = std.mem.trimStart(u8, endpoint, "/");
        if (std.mem.startsWith(u8, endpoint, "api/v1/")) endpoint = endpoint["api/v1/".len..];
        endpoint = try std.fmt.allocPrint(ctx.alloc, "/{s}", .{endpoint});
    }
    return .{ .client = client, .endpoint = endpoint };
}

fn requestHeaders(ctx: *Ctx, inv: *const Invocation) ![]const std.http.Header {
    const framing = [_][]const u8{ "authorization", "proxy-authorization", "host", "content-length", "transfer-encoding", "connection", "upgrade", "trailer", "te" };
    var headers: std.ArrayList(std.http.Header) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, "header")) continue;
        const colon = std.mem.indexOfScalar(u8, v, ':') orelse 0;
        if (colon == 0) return common.usage(ctx, "API headers require Name: value", .{});
        const name = v[0..colon];
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) == null) return common.usage(ctx, "invalid API header name", .{});
        for (v[colon + 1 ..]) |c| if (std.ascii.isControl(c) and c != '\t') return common.usage(ctx, "invalid API header value", .{});
        if (surface.contains(&framing, try std.ascii.allocLowerString(ctx.alloc, name))) return common.usage(ctx, "API headers cannot override authentication, host, or transport framing", .{});
        try headers.append(ctx.alloc, .{ .name = name, .value = std.mem.trim(u8, v[colon + 1 ..], " \t") });
    }
    return headers.items;
}

fn requestFields(ctx: *Ctx, inv: *const Invocation) !json.ObjectMap {
    var fields: json.ObjectMap = .empty;
    var stdin_read = false;
    for (inv.names, inv.values) |n, v| {
        const typed = std.mem.eql(u8, n, "field");
        if (!typed and !std.mem.eql(u8, n, "raw-field")) continue;
        const eq = std.mem.indexOfScalar(u8, v, '=') orelse {
            if (!std.mem.endsWith(u8, v, "[]")) return common.usage(ctx, "API fields require name=value", .{});
            try put(ctx, &fields, v[0 .. v.len - 2], .{ .array = .init(ctx.alloc) });
            continue;
        };
        const text = v[eq + 1 ..];
        var value: json.Value = .{ .string = text };
        if (typed and std.mem.startsWith(u8, text, "@")) {
            if (text.len == 1) return common.usage(ctx, "file-backed API fields require @PATH or @-", .{});
            if (std.mem.eql(u8, text, "@-")) {
                if (stdin_read) return common.usage(ctx, "only one API field may read stdin", .{});
                stdin_read = true;
            }
            value = .{ .string = try common.readInput(ctx, text[1..]) };
        } else if (typed) {
            value = json.parseFromSliceLeaky(json.Value, ctx.alloc, text, .{}) catch value;
        }
        try put(ctx, &fields, v[0..eq], value);
    }
    return fields;
}

/// `name`, `name[key]`, `name[key][]` and so on.
fn put(ctx: *Ctx, fields: *json.ObjectMap, key: []const u8, value: json.Value) !void {
    const open = std.mem.indexOfScalar(u8, key, '[') orelse {
        if (key.len == 0 or std.mem.indexOfScalar(u8, key, ']') != null) return invalidField(ctx, key);
        if (fields.contains(key)) return common.usage(ctx, "API field \"{s}\" is given more than once", .{key});
        return fields.put(ctx.alloc, key, value);
    };
    if (open == 0) return invalidField(ctx, key);
    const entry = try fields.getOrPut(ctx.alloc, key[0..open]);
    if (!entry.found_existing) entry.value_ptr.* = .null else if (entry.value_ptr.* == .null) return invalidField(ctx, key);
    try putAt(ctx, entry.value_ptr, key[open..], key, value);
}

fn putAt(ctx: *Ctx, at: *json.Value, rest: []const u8, key: []const u8, value: json.Value) !void {
    if (rest.len == 0) {
        if (at.* != .null) return common.usage(ctx, "API field \"{s}\" is given more than once", .{key});
        at.* = value;
        return;
    }
    const close = std.mem.indexOfScalar(u8, rest, ']') orelse return invalidField(ctx, key);
    if (rest[0] != '[') return invalidField(ctx, key);
    const name = rest[1..close];
    if (std.mem.indexOfScalar(u8, name, '[') != null) return invalidField(ctx, key);
    const after = rest[close + 1 ..];
    if (name.len == 0) {
        if (at.* == .null) at.* = .{ .array = .init(ctx.alloc) };
        if (at.* != .array) return invalidField(ctx, key);
        if (after.len == 0) return at.array.append(value);
        // An object of the list goes on until it is given a name it has.
        const end = std.mem.indexOfScalar(u8, after, ']') orelse return invalidField(ctx, key);
        if (after[0] != '[' or end < 2) return invalidField(ctx, key);
        const items = at.array.items;
        const goes_on = items.len > 0 and items[items.len - 1] == .object and
            (!items[items.len - 1].object.contains(after[1..end]) or items[items.len - 1].object.get(after[1..end]).? == .array);
        if (!goes_on) try at.array.append(.{ .object = .empty });
        return putAt(ctx, &at.array.items[at.array.items.len - 1], after, key, value);
    }
    if (at.* == .null) at.* = .{ .object = .empty };
    if (at.* != .object) return invalidField(ctx, key);
    const entry = try at.object.getOrPut(ctx.alloc, name);
    if (!entry.found_existing) entry.value_ptr.* = .null else if (entry.value_ptr.* == .null) return invalidField(ctx, key);
    return putAt(ctx, entry.value_ptr, after, key, value);
}

fn invalidField(ctx: *Ctx, key: []const u8) error{Usage} {
    return common.usage(ctx, "invalid API field \"{s}\"; use name, name[key] or name[]", .{key});
}

fn withQuery(ctx: *Ctx, endpoint: []const u8, fields: json.ObjectMap) ![]const u8 {
    const mark = std.mem.indexOfScalar(u8, endpoint, '?');
    var q: std.ArrayList(u8) = .empty;
    try q.appendSlice(ctx.alloc, endpoint[0 .. mark orelse endpoint.len]);
    var sep: u8 = '?';
    if (mark) |m| {
        var kept = std.mem.tokenizeScalar(u8, endpoint[m + 1 ..], '&');
        while (kept.next()) |part| {
            if (fields.contains(part[0 .. std.mem.indexOfScalar(u8, part, '=') orelse part.len])) continue;
            try q.print(ctx.alloc, "{c}{s}", .{ sep, part });
            sep = '&';
        }
    }
    var it = fields.iterator();
    while (it.next()) |e| {
        const text = if (e.value_ptr.* == .string) e.value_ptr.string else try json.Stringify.valueAlloc(ctx.alloc, e.value_ptr.*, .{});
        try q.print(ctx.alloc, "{c}{s}={s}", .{ sep, try api.escape(ctx.alloc, e.key_ptr.*), try api.escape(ctx.alloc, text) });
        sep = '&';
    }
    return q.items;
}

fn write(ctx: *Ctx, r: api.Client.Response, body: []const u8, paginate: bool, to_file: bool) !void {
    if (body.len == 0) return;
    const pretty = ctx.stdout_tty and !to_file;
    if (ctx.jq != null or pretty) return api_command.writeBody(ctx, body);
    try ctx.out.writeAll(body);
    const kind = header(r.head, "content-type") orelse "";
    const media = std.mem.trim(u8, kind[0 .. std.mem.indexOfScalar(u8, kind, ';') orelse kind.len], " ");
    const is_json = std.ascii.eqlIgnoreCase(media, "application/json") or std.ascii.endsWithIgnoreCase(media, "+json");
    if (body[body.len - 1] != '\n' and (is_json or paginate)) try ctx.out.writeByte('\n');
}

fn requestHead(client: *api.Client, method: std.http.Method, endpoint: []const u8, headers: []const std.http.Header) !void {
    const ctx = client.ctx;
    try ctx.err.print("> {t} {s}{s}\n", .{ method, client.base, endpoint[0 .. std.mem.indexOfScalar(u8, endpoint, '?') orelse endpoint.len] });
    try ctx.err.writeAll("> Authorization: (hidden)\n");
    for (headers) |h| {
        const hidden = api.sensitive(h.name) or std.ascii.eqlIgnoreCase(h.name, "sudo");
        try ctx.err.print("> {s}: {s}\n", .{ h.name, if (hidden) "(hidden)" else h.value });
    }
    try ctx.err.writeAll(">\n");
}

fn responseHead(ctx: *Ctx, head: []const u8, marked: bool) !void {
    const end = if (marked) "\n" else "\r\n";
    var lines = std.mem.splitSequence(u8, std.mem.trimEnd(u8, head, "\r\n"), "\r\n");
    while (lines.next()) |line| {
        if (marked) try ctx.err.writeAll("< ");
        if (std.mem.indexOfScalar(u8, line, ':')) |c| {
            const name = line[0..c];
            const value = line[c + 1 ..];
            try ctx.err.writeAll(line[0 .. c + 1]);
            if (api.sensitive(name)) {
                try ctx.err.writeAll(" (hidden)");
            } else if (std.ascii.eqlIgnoreCase(name, "location") or std.ascii.eqlIgnoreCase(name, "content-location")) {
                try ctx.err.writeAll(try api.displayUrl(ctx.alloc, value));
            } else if (std.ascii.eqlIgnoreCase(name, "link")) {
                var rest = value;
                while (std.mem.indexOfScalar(u8, rest, '<')) |start| {
                    const stop = std.mem.indexOfScalarPos(u8, rest, start, '>') orelse break;
                    try ctx.err.writeAll(rest[0 .. start + 1]);
                    try ctx.err.writeAll(try api.displayUrl(ctx.alloc, rest[start + 1 .. stop]));
                    rest = rest[stop..];
                }
                try ctx.err.writeAll(rest);
            } else try ctx.err.writeAll(value);
        } else try ctx.err.writeAll(line);
        try ctx.err.writeAll(end);
    }
    if (marked) try ctx.err.writeByte('<');
    try ctx.err.writeAll(end);
}

fn trimmed(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn header(head: []const u8, name: []const u8) ?[]const u8 {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    _ = lines.next();
    while (lines.next()) |l| {
        const colon = std.mem.indexOfScalar(u8, l, ':') orelse continue;
        if (std.ascii.eqlIgnoreCase(l[0..colon], name)) return std.mem.trim(u8, l[colon + 1 ..], " \t");
    }
    return null;
}

/// Finds the page after one: the `rel="next"` link, else, for a list counted
/// in X-Total-Count without links, the next number until the count is reached.
const Pages = struct {
    listed: u64 = 0,
    last: []const u8 = "",
    probing: bool = false,

    fn past(p: *const Pages, r: api.Client.Response) bool {
        const body = trimmed(r.body);
        return body.len == 0 or std.mem.eql(u8, body, "null") or std.mem.eql(u8, body, "[]") or std.mem.eql(u8, r.body, p.last);
    }

    fn after(p: *Pages, ctx: *Ctx, endpoint: []const u8, r: api.Client.Response, body: []const u8) !?[]const u8 {
        p.probing = false;
        const mark = std.mem.indexOfScalar(u8, endpoint, '?') orelse endpoint.len;
        const path = endpoint[0..mark];
        if (header(r.head, "link")) |links| {
            const url = nextLink(links) orelse return null;
            const q = std.mem.indexOfScalar(u8, url, '?') orelse return null;
            if (!std.mem.endsWith(u8, url[0..q], path)) return ctx.fail("the next page link points elsewhere: {s}", .{try api.displayUrl(ctx.alloc, url)});
            const next = try std.fmt.allocPrint(ctx.alloc, "{s}{s}", .{ path, url[q..] });
            if (std.mem.eql(u8, next, endpoint)) return ctx.fail("API pagination link repeats an earlier page", .{});
            return next;
        }
        const total = std.fmt.parseInt(u64, header(r.head, "x-total-count") orelse return null, 10) catch return null;
        const parsed = json.parseFromSliceLeaky(json.Value, ctx.alloc, body, .{}) catch return null;
        const items = switch (parsed) {
            .array => |a| a.items,
            .object => shape.elements(parsed, "data"),
            else => return null,
        };
        if (items.len == 0) return null;
        p.listed += items.len;
        p.last = r.body;
        // A timeline counts the page rather than the list.
        if (p.listed >= total and !(items.len == total and std.mem.endsWith(u8, path, "/timeline"))) return null;
        var page: u64 = 1;
        var q: std.ArrayList(u8) = .empty;
        var parts = std.mem.tokenizeScalar(u8, if (mark < endpoint.len) endpoint[mark + 1 ..] else "", '&');
        while (parts.next()) |part| {
            if (std.mem.startsWith(u8, part, "page=")) {
                page = std.fmt.parseInt(u64, part["page=".len..], 10) catch return null;
            } else try q.print(ctx.alloc, "&{s}", .{part});
        }
        if (page == std.math.maxInt(u64)) return ctx.fail("API page number overflow", .{});
        p.probing = true;
        return try std.fmt.allocPrint(ctx.alloc, "{s}?page={d}{s}", .{ path, page + 1, q.items });
    }
};

fn nextLink(links: []const u8) ?[]const u8 {
    var rest = links;
    while (std.mem.indexOfScalar(u8, rest, '<')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open, '>') orelse return null;
        const end = std.mem.indexOfScalarPos(u8, rest, close, '<') orelse rest.len;
        if (std.mem.indexOf(u8, rest[close..end], "rel=\"next\"") != null) return rest[open + 1 .. close];
        rest = rest[end..];
    }
    return null;
}

test nextLink {
    const links = "<http://x/a?page=1>; rel=\"prev\",<http://x/a?page=3>; rel=\"next\",<http://x/a?page=9>; rel=\"last\"";
    try std.testing.expectEqualStrings("http://x/a?page=3", nextLink(links).?);
    try std.testing.expectEqual(null, nextLink("<http://x/a?page=1>; rel=\"prev\""));
}
