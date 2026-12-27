const std = @import("std");
const json = std.json;
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const app = @import("../app.zig");
const config = @import("../config.zig");
const repo = @import("../repo.zig");
const shape = @import("../shim/shape.zig");
const surface = @import("../shim/surface.zig");
const term = @import("../term.zig");
const Invocation = surface.Invocation;

pub const out_flags = [_][]const u8{ "output", "jq" };
pub const page_flags = [_][]const u8{ "page", "per-page" };
pub const read_flags = [_][]const u8{"repo"} ++ out_flags;
pub const list_flags = read_flags ++ page_flags;

pub fn usage(ctx: *Ctx, comptime fmt: []const u8, args: anytype) error{Usage} {
    ctx.err.print(fmt ++ "\n", args) catch {};
    return error.Usage;
}

pub fn string(s: []const u8) json.Value {
    return .{ .string = s };
}

pub fn clean(ctx: *Ctx, s: []const u8) ![]const u8 {
    return term.clean(ctx.alloc, s, false);
}

pub const Place = struct {
    ctx: *Ctx,
    client: api.Client,
    repo: repo.Repo,

    pub fn path(p: *const Place, comptime suffix: []const u8, args: anytype) ![]const u8 {
        return p.repo.path(p.ctx.alloc, suffix, args);
    }

    pub fn name(p: *const Place) ![]const u8 {
        return p.repo.fullName(p.ctx.alloc);
    }

    pub fn spec(p: *const Place) ![]const u8 {
        return std.fmt.allocPrint(p.ctx.alloc, "{s}/{s}/{s}", .{ p.repo.host.name, p.repo.owner, p.repo.name });
    }

    pub fn get(p: *Place, comptime suffix: []const u8, args: anytype) !json.Value {
        return p.client.getValue(try p.path(suffix, args));
    }

    pub fn send(p: *Place, method: api.Client.Method, comptime suffix: []const u8, args: anytype, body: anytype) !json.Value {
        return p.client.sendValue(method, try p.path(suffix, args), body);
    }

    pub fn delete(p: *Place, comptime suffix: []const u8, args: anytype) !void {
        _ = try p.client.call(.DELETE, try p.path(suffix, args), .{});
    }
};

pub fn place(ctx: *Ctx, inv: *const Invocation, named: ?[]const u8) !Place {
    const r = if (named orelse inv.get("repo")) |text| try parseRepo(ctx, text) else try repo.resolve(ctx, &.{ .positionals = &.{}, .names = &.{}, .values = &.{} });
    if (named != null) if (inv.get("repo")) |spec| {
        try sameRepo(ctx, r, spec);
    };
    for ([_][]const u8{ r.owner, r.name }) |part| if (part.len == 0 or eql(part, ".") or eql(part, "..") or std.mem.indexOfAny(u8, part, "/?#%\\") != null) return usage(ctx, "invalid repository path", .{});
    return .{ .ctx = ctx, .client = try r.client(ctx), .repo = r };
}

fn sameRepo(ctx: *Ctx, r: repo.Repo, spec: []const u8) !void {
    const other = try parseRepo(ctx, spec);
    if (!std.ascii.eqlIgnoreCase(r.host.name, other.host.name) or !std.ascii.eqlIgnoreCase(r.owner, other.owner) or !std.ascii.eqlIgnoreCase(r.name, other.name)) return usage(ctx, "the URL and selected repository disagree", .{});
}

pub fn linked(at: *Place, arg: []const u8, sigil: u8) !i64 {
    const ref = reference(arg, sigil);
    if (ref.repo) |spec| try sameRepo(at.ctx, at.repo, spec);
    const n = ref.number orelse return usage(at.ctx, "invalid reference \"{s}\"", .{arg});
    if (n == 0) return usage(at.ctx, "expected a positive reference number", .{});
    return n;
}

fn parseRepo(ctx: *Ctx, text: []const u8) !repo.Repo {
    const cfg = try config.load(ctx);
    if (text.len > 0 and std.mem.indexOfAny(u8, text, "/:@") == null) {
        const h = try repo.hostFor(ctx, cfg, hostName(ctx, cfg));
        var client = try api.Client.init(ctx, h);
        return .{ .host = h, .owner = try me(ctx, &client), .name = text };
    }
    const s = repo.parseSpec(text) orelse return usage(ctx, "expected OWNER/REPO, HOST/OWNER/REPO or a URL, got \"{s}\"", .{text});
    return .{ .host = try repo.hostFor(ctx, cfg, s.host orelse hostName(ctx, cfg)), .owner = s.owner, .name = s.name };
}

fn hostName(ctx: *Ctx, cfg: config.Config) ?[]const u8 {
    var name = ctx.getenv("GITLAB_HOST") orelse return null;
    if (std.mem.indexOf(u8, name, "://")) |i| name = name[i + 3 ..];
    name = std.mem.trimEnd(u8, name, "/");
    return if (cfg.find(name) != null) name else null;
}

pub fn hostClient(ctx: *Ctx, hostname: ?[]const u8) !api.Client {
    const cfg = try config.load(ctx);
    if (hostname orelse hostName(ctx, cfg)) |name| return api.Client.init(ctx, try repo.hostFor(ctx, cfg, name));
    if ((try @import("../git.zig").remotes(ctx)).len > 0) {
        var discard: std.Io.Writer.Discarding = .init(&.{});
        const saved = ctx.err;
        ctx.err = &discard.writer;
        defer ctx.err = saved;
        if (repo.resolve(ctx, &.{ .positionals = &.{}, .names = &.{}, .values = &.{} })) |r| return r.client(ctx) else |_| {}
    }
    return api.Client.init(ctx, try repo.hostFor(ctx, cfg, null));
}

pub fn me(ctx: *Ctx, client: *api.Client) ![]const u8 {
    if (client.host.user) |u| return u;
    const login = shape.text(try client.getValue("/user"), "login");
    if (login.len == 0) return ctx.fail("the server did not say whose token this is", .{});
    client.host.user = login;
    return login;
}

pub fn person(ctx: *Ctx, client: *api.Client, name: []const u8) ![]const u8 {
    if (std.mem.eql(u8, name, "@me")) return me(ctx, client);
    return if (std.mem.startsWith(u8, name, "@")) name[1..] else name;
}

pub fn listed(ctx: *Ctx, inv: *const Invocation, name: []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    for (inv.names, inv.values) |n, v| {
        if (!std.mem.eql(u8, n, name)) continue;
        var it = std.mem.splitScalar(u8, v, ',');
        while (it.next()) |part| {
            const one = std.mem.trim(u8, part, " ");
            if (one.len > 0) try all.append(ctx.alloc, one);
        }
    }
    return all.items;
}

pub fn choice(ctx: *Ctx, inv: *const Invocation, name: []const u8, allowed: []const []const u8) ![]const u8 {
    const v = inv.get(name) orelse return allowed[0];
    if (surface.contains(allowed, v)) return v;
    return usage(ctx, "smith supports {s} for --{s} here, not \"{s}\"", .{ try std.mem.join(ctx.alloc, ", ", allowed), name, v });
}

pub fn exclusive(ctx: *Ctx, inv: *const Invocation, names: []const []const u8) !void {
    var first: ?[]const u8 = null;
    for (names) |n| if (inv.given(n)) {
        if (first) |f| return usage(ctx, "--{s} cannot be combined with --{s}", .{ f, n });
        first = n;
    };
}

pub fn wantsJson(ctx: *Ctx, inv: *const Invocation) !bool {
    const is_json = std.mem.eql(u8, try choice(ctx, inv, "output", &.{ "text", "json" }), "json");
    ctx.jq = inv.get("jq");
    if (ctx.jq != null and !is_json) return usage(ctx, "--jq needs --output json", .{});
    return is_json;
}

pub fn printJson(ctx: *Ctx, value: json.Value) !u8 {
    if (ctx.jq != null) {
        try api.printJson(ctx, value);
        return 0;
    }
    try json.Stringify.value(value, .{}, ctx.out);
    try ctx.out.writeByte('\n');
    return 0;
}

pub const Page = struct {
    per: u32,
    number: u32,

    pub fn init(ctx: *Ctx, inv: *const Invocation) !Page {
        return .{ .per = try read(ctx, inv, "per-page", 30, 1000), .number = try read(ctx, inv, "page", 1, 1_000_000) };
    }

    fn read(ctx: *Ctx, inv: *const Invocation, name: []const u8, default: u32, max: u32) !u32 {
        const text = inv.get(name) orelse return default;
        const n = std.fmt.parseInt(u32, text, 10) catch 0;
        if (n < 1 or n > max) return usage(ctx, "--{s} takes a number from 1 to {d}, not \"{s}\"", .{ name, max, text });
        return n;
    }

    pub fn fetch(p: Page, client: *api.Client, path: []const u8, field: ?[]const u8, filter: anytype) ![]const json.Value {
        return p.window(try client.listMatching(path, p.upTo(), field, filter));
    }

    pub fn all(p: Page, client: *api.Client, path: []const u8, field: ?[]const u8) ![]const json.Value {
        return p.window(try client.listValues(path, p.upTo(), field));
    }

    fn upTo(p: Page) u32 {
        return p.per *| p.number;
    }

    pub fn window(p: Page, found: []const json.Value) []const json.Value {
        const start = @min(found.len, @as(usize, p.per) * (p.number - 1));
        return found[start..@min(found.len, start + p.per)];
    }
};

pub fn heading(ctx: *Ctx, count: usize, comptime noun: []const u8, kind: []const u8, where: []const u8, filtered: bool, page: Page) !void {
    const gap = if (kind.len > 0) " " else "";
    if (count > 0) {
        try ctx.out.print("Showing {d} {s}{s}" ++ noun ++ "{s} on {s}. (Page {d})\n\n", .{ count, kind, gap, if (count == 1) "" else "s", where, page.number });
    } else if (filtered) {
        try ctx.out.print("No {s}{s}" ++ noun ++ "s match your search in {s}.\n", .{ kind, gap, where });
    } else try ctx.out.print("No {s}{s}" ++ noun ++ "s available on {s}.\n", .{ kind, gap, where });
}

pub const Ref = struct { repo: ?[]const u8 = null, number: ?i64 = null, branch: ?[]const u8 = null };

pub fn reference(arg: []const u8, sigil: u8) Ref {
    const bare = if (arg.len > 1 and arg[0] == sigil) arg[1..] else arg;
    if (std.fmt.parseInt(u63, bare, 10)) |n| return .{ .number = n } else |_| {}
    if (std.mem.indexOf(u8, arg, "://") == null) return .{ .branch = arg };
    const url = arg[0 .. std.mem.indexOfAny(u8, arg, "?#") orelse arg.len];
    for ([_][]const u8{ "/pulls/", "/-/merge_requests/", "/merge_requests/", "/-/issues/", "/issues/", "/-/work_items/" }) |kind| {
        if ((sigil == '!') != (std.mem.indexOf(u8, kind, "issues") == null and std.mem.indexOf(u8, kind, "work_items") == null)) continue;
        const i = std.mem.lastIndexOf(u8, url, kind) orelse continue;
        const rest = url[i + kind.len ..];
        const n = std.fmt.parseInt(u63, rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len], 10) catch continue;
        return .{ .repo = url[0..i], .number = n };
    }
    return .{ .branch = arg };
}

test reference {
    const check = std.testing.expectEqualStrings;
    try std.testing.expectEqual(5, reference("!5", '!').number.?);
    try std.testing.expectEqual(5, reference("5", '!').number.?);
    try check("fix/5", reference("fix/5", '!').branch.?);
    try check("#5", reference("#5", '!').branch.?);
    const theirs = reference("https://git.test/o/r/-/merge_requests/7/diffs?x=1", '!');
    try check("https://git.test/o/r", theirs.repo.?);
    try std.testing.expectEqual(7, theirs.number.?);
    const ours = reference("https://git.test/o/r/issues/8#issuecomment-1", '#');
    try check("https://git.test/o/r", ours.repo.?);
    try std.testing.expectEqual(8, ours.number.?);
}

pub fn several(ctx: *Ctx, args: []const []const u8) ![]const []const u8 {
    if (args.len != 1 or std.mem.indexOf(u8, args[0], "://") != null) return args;
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeAny(u8, args[0], ", ");
    while (it.next()) |p| try parts.append(ctx.alloc, p);
    return parts.items;
}

pub fn id(ctx: *Ctx, text: []const u8, comptime what: []const u8) !i64 {
    const n = std.fmt.parseInt(u63, text, 10) catch 0;
    if (n == 0) return usage(ctx, "invalid " ++ what ++ " \"{s}\"", .{text});
    return n;
}

pub fn description(ctx: *Ctx, inv: *const Invocation, file: []const u8, current: []const u8) !?[]const u8 {
    try exclusive(ctx, inv, &.{ "description", "description-file" });
    if (inv.get("description")) |text| {
        if (!std.mem.eql(u8, text, "-")) return text;
        if (!ctx.interactive()) return usage(ctx, "--description - opens an editor, which needs a terminal; use --description-file - for standard input", .{});
        return try ctx.editText(file, current);
    }
    return try readFile(ctx, inv.get("description-file") orelse return null);
}

pub fn readFile(ctx: *Ctx, path: []const u8) ![]const u8 {
    if (std.mem.eql(u8, path, "-")) return ctx.readStdin();
    return std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.alloc, .limited(64 << 20)) catch |e| ctx.fail("cannot read {s}: {t}", .{ path, e });
}

pub fn message(ctx: *Ctx, inv: *const Invocation, current: []const u8) ![]const u8 {
    const text = if (inv.get("message")) |m| m else if (ctx.interactive()) try ctx.editText("COMMENT.md", current) else try ctx.readStdin();
    if (std.mem.trim(u8, text, " \r\n\t").len == 0) return ctx.fail("a comment needs text; pass --message", .{});
    return text;
}

pub const Moment = struct {
    pub fn flag(ctx: *Ctx, inv: *const Invocation, name: []const u8) !?i64 {
        const text = inv.get(name) orelse return null;
        if (text.len >= 2) {
            const days: i64 = switch (text[text.len - 1]) {
                'd' => 1,
                'w' => 7,
                else => 0,
            };
            if (days > 0) {
                const count = std.fmt.parseInt(i32, text[0 .. text.len - 1], 10) catch return usage(ctx, "invalid relative date for --{s}", .{name});
                return ctx.now + @as(i64, count) * days * 86400;
            }
        }
        const full = if (text.len == 10) try std.fmt.allocPrint(ctx.alloc, "{s}T00:00:00Z", .{text}) else text;
        return term.parseTime(full) orelse usage(ctx, "--{s} takes a date (2026-12-31) or a time (2026-12-31T10:00:00Z), not \"{s}\"", .{ name, text });
    }
};

pub fn between(item: json.Value, field: []const u8, after: ?i64, before: ?i64) bool {
    if (after == null and before == null) return true;
    const t = term.parseTime(shape.text(item, field)) orelse return false;
    return (after == null or t >= after.?) and (before == null or t <= before.?);
}

pub fn labelled(item: json.Value, wanted: []const []const u8, unwanted: []const []const u8) bool {
    const labels = shape.elements(item, "labels");
    for (wanted) |w| {
        if (std.ascii.eqlIgnoreCase(w, "none")) {
            if (labels.len > 0) return false;
        } else if (std.ascii.eqlIgnoreCase(w, "any")) {
            if (labels.len == 0) return false;
        } else if (!holds(labels, "name", w)) return false;
    }
    for (unwanted) |u| if (holds(labels, "name", u)) return false;
    return true;
}

pub fn holds(items: []const json.Value, key: []const u8, wanted: []const u8) bool {
    for (items) |item| if (std.ascii.eqlIgnoreCase(shape.text(item, key), wanted)) return true;
    return false;
}

pub fn inMilestone(item: json.Value, wanted: ?[]const u8) bool {
    const w = wanted orelse return true;
    const title = shape.text(item, "milestone.title");
    if (std.ascii.eqlIgnoreCase(w, "none")) return title.len == 0;
    if (std.ascii.eqlIgnoreCase(w, "any")) return title.len > 0;
    return std.mem.eql(u8, title, w);
}

pub fn mentions(item: json.Value, search: ?[]const u8, title: bool, body: bool) bool {
    var words = std.mem.tokenizeScalar(u8, search orelse return true, ' ');
    while (words.next()) |w| {
        const found = (title and std.ascii.findIgnoreCase(shape.text(item, "title"), w) != null) or
            (body and std.ascii.findIgnoreCase(shape.text(item, "body"), w) != null);
        if (!found) return false;
    }
    return true;
}

pub fn people(ctx: *Ctx, client: *api.Client, flag: []const u8, given: []const []const u8, current: []const json.Value) ![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    var relative: ?bool = null;
    for (given) |g| {
        const sign = std.mem.indexOfScalar(u8, "+!-", g[0]) != null;
        if (relative != null and relative.? != sign) return usage(ctx, "--{s} takes either names, or names with a + or ! prefix, not both", .{flag});
        if (relative == null and sign) for (current) |u| try names.append(ctx.alloc, shape.text(u, "login"));
        relative = sign;
        const name = try person(ctx, client, if (sign) g[1..] else g);
        if (name.len == 0) return usage(ctx, "--{s} needs a login", .{flag});
        const at = for (names.items, 0..) |n, i| {
            if (std.ascii.eqlIgnoreCase(n, name)) break i;
        } else null;
        if (sign and g[0] != '+') {
            if (at) |i| _ = names.orderedRemove(i);
        } else if (at == null) try names.append(ctx.alloc, name);
    }
    return names.items;
}

pub fn confirmed(ctx: *Ctx, inv: *const Invocation, comptime fmt: []const u8, args: anytype) !bool {
    if (inv.on("yes") or !ctx.interactive()) return true;
    return ctx.confirm(try std.fmt.allocPrint(ctx.alloc, fmt, args), false);
}

pub fn smith(ctx: *Ctx, argv: []const []const u8) !u8 {
    return app.execute(ctx, &app.root, argv);
}

pub const Argv = struct {
    ctx: *Ctx,
    list: std.ArrayList([]const u8) = .empty,

    pub fn init(ctx: *Ctx, words: []const []const u8) !Argv {
        var a: Argv = .{ .ctx = ctx };
        try a.list.appendSlice(ctx.alloc, words);
        return a;
    }

    pub fn add(a: *Argv, word: []const u8) !void {
        try a.list.append(a.ctx.alloc, word);
    }

    pub fn flag(a: *Argv, comptime name: []const u8, value: ?[]const u8) !void {
        if (value) |v| try a.add(try std.fmt.allocPrint(a.ctx.alloc, "--" ++ name ++ "={s}", .{v}));
    }

    pub fn on(a: *Argv, comptime name: []const u8, wanted: bool) !void {
        if (wanted) try a.add("--" ++ name);
    }

    pub fn run(a: *Argv) !u8 {
        return smith(a.ctx, a.list.items);
    }
};

pub fn line(ctx: *Ctx, comptime name: []const u8, value: []const u8) !void {
    try ctx.out.print(name ++ ":\t{s}\n", .{try clean(ctx, value)});
}

pub fn joined(ctx: *Ctx, items: []const json.Value, key: []const u8) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (items) |i| try names.append(ctx.alloc, shape.text(i, key));
    return std.mem.join(ctx.alloc, ", ", names.items);
}

pub fn prose(ctx: *Ctx, text: []const u8) !void {
    try ctx.out.print("{s}\n", .{try term.clean(ctx.alloc, text, true)});
}

pub fn show(ctx: *Ctx, value: json.Value, sigil: u8, detail: []const u8) !void {
    const url = shape.text(value, "html_url");
    if (!ctx.stdout_tty) return ctx.out.print("{s}\n", .{url});
    try ctx.out.print("{c}{d} {s} ({s})\n {s}\n", .{ sigil, shape.int(value, "number"), try clean(ctx, shape.text(value, "title")), try clean(ctx, detail), url });
}

pub fn array(ctx: *Ctx, items: []const json.Value) !json.Value {
    var values: json.Array = .init(ctx.alloc);
    try values.appendSlice(items);
    return .{ .array = values };
}

pub fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

pub fn required(ctx: *Ctx, inv: *const Invocation, comptime name: []const u8) ![]const u8 {
    if (inv.get(name)) |v| if (v.len > 0) return v;
    return usage(ctx, "--" ++ name ++ " is required", .{});
}

pub fn only(ctx: *Ctx, inv: *const Invocation, allowed: []const []const u8) !void {
    for (inv.names) |n| if (!surface.contains(allowed, n)) return usage(ctx, "--{s} cannot be applied in this mode", .{n});
}

pub const Attachments = struct {
    const discussion = @import("../shim/gt_discussion.zig");
    ctx: *Ctx,
    files: []const discussion.Upload,

    pub fn open(ctx: *Ctx, inv: *const Invocation) !Attachments {
        const paths = try discussion.repeated(ctx, inv, "attach");
        for (paths) |path| if (eql(path, "-")) return usage(ctx, "pass a local filename to --attach on Forgejo", .{});
        return .{ .ctx = ctx, .files = try discussion.openFiles(ctx, paths) };
    }

    pub fn close(a: Attachments) void {
        discussion.closeFiles(a.ctx, a.files);
    }

    pub fn send(a: Attachments, at: *Place, id_: i64, target: enum { issue, comment }) !void {
        if (a.files.len == 0) return;
        if (id_ <= 0) return a.ctx.fail("Forgejo did not return an ID for the attachment target", .{});
        const path = switch (target) {
            .issue => try at.path("/issues/{d}/assets", .{id_}),
            .comment => try at.path("/issues/comments/{d}/assets", .{id_}),
        };
        for (a.files) |file| _ = try discussion.upload(a.ctx, &at.client, path, file);
    }
};

pub fn template(at: *Place, inv: *const Invocation, comptime folder: []const u8) !?[]const u8 {
    const name = inv.get("template") orelse return null;
    const ctx = at.ctx;
    try exclusive(ctx, inv, &.{ "template", "description", "description-file", "fill" });
    if (name.len == 0) return usage(ctx, "--template needs a name or path", .{});
    if (std.mem.indexOfAny(u8, name, "/\\") != null) {
        const path = if (std.mem.startsWith(u8, name, "~/")) try std.fs.path.join(ctx.alloc, &.{ ctx.getenv("HOME") orelse return ctx.fail("HOME is unset", .{}), name[2..] }) else try @import("../shim/gt_common.zig").inCwd(ctx, name);
        return try readFile(ctx, path);
    }
    const file = try std.fmt.allocPrint(ctx.alloc, ".gitlab/" ++ folder ++ "/{s}{s}", .{ name, if (std.mem.endsWith(u8, name, ".md")) "" else ".md" });
    if (inv.given("repo")) return try @import("../actions.zig").definition(&at.client, at.repo, file, null);
    const root = try @import("../git.zig").capture(ctx, &.{ "rev-parse", "--show-toplevel" }) orelse return ctx.fail("a named template needs a checkout or --repo", .{});
    return try readFile(ctx, try std.fs.path.join(ctx.alloc, &.{ root, file }));
}
