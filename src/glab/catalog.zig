const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("common.zig");
const shape = @import("../shim/shape.zig");
const shapes = @import("shapes.zig");
const surface = @import("../shim/surface.zig");
const Tool = @import("../shim/Tool.zig");
const Invocation = surface.Invocation;
const Place = common.Place;
const eql = common.eql;

const native = @import("../cmd/common.zig");
const term = @import("../term.zig");
const Argv = common.Argv;
const fmt = std.fmt.allocPrint;

pub const answers = [_]Tool.Answer{
    .{ .path = "label list", .takes = &(common.list_flags ++ [_][]const u8{"group"}), .run = list },
    .{ .path = "label get", .takes = &common.read_flags, .run = get },
    .{ .path = "label create", .takes = &.{ "repo", "name", "description", "color" }, .run = label },
    .{ .path = "label edit", .takes = &.{ "repo", "label-id", "new-name", "description", "color" }, .run = label },
    .{ .path = "label delete", .takes = &.{"repo"}, .run = label },
    .{ .path = "milestone list", .takes = &(common.list_flags ++ [_][]const u8{ "project", "search", "state", "title", "show-id" }), .run = list },
    .{ .path = "milestone get", .takes = &(common.read_flags ++ [_][]const u8{"project"}), .run = get },
    .{ .path = "milestone create", .takes = &.{ "repo", "project", "title", "description", "due-date" }, .run = milestone },
    .{ .path = "milestone edit", .takes = &.{ "repo", "project", "title", "description", "due-date", "state" }, .run = milestone },
    .{ .path = "milestone delete", .takes = &.{ "repo", "project" }, .run = milestone },
    .{ .path = "release list", .takes = &common.list_flags, .run = list },
    .{ .path = "release view", .takes = &(common.read_flags ++ [_][]const u8{"web"}), .run = get },
    .{ .path = "release create", .takes = &.{ "repo", "name", "notes", "notes-file", "no-update", "ref" }, .run = release },
    .{ .path = "release delete", .takes = &.{ "repo", "yes", "with-tag" }, .run = release },
    .{ .path = "release upload", .takes = &.{"repo"}, .run = release },
    .{ .path = "release download", .takes = &.{ "repo", "asset-name", "clobber", "dir", "skip-existing" }, .run = download },
};
pub const refusals = [_]Tool.Refusal{};

const Filter = struct {
    title: ?[]const u8,
    search: ?[]const u8,
    pub fn keep(f: Filter, v: json.Value) !bool {
        const name = shape.text(v, "title");
        if (f.title) |t| if (!eql(t, name)) return false;
        if (f.search) |s| if (std.ascii.findIgnoreCase(name, s) == null and std.ascii.findIgnoreCase(shape.text(v, "description"), s) == null) return false;
        return true;
    }
};

fn target(ctx: *Ctx, inv: *const Invocation) !Place {
    try common.exclusive(ctx, inv, &.{ "project", "repo" });
    if (inv.get("project")) |s| if (std.mem.indexOfScalar(u8, s, '/') == null) return common.usage(ctx, "--project takes OWNER/REPO here", .{});
    return common.place(ctx, inv, inv.get("project"));
}

fn list(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    const page = try common.Page.init(ctx, inv);
    if (inv.get("group")) |org| {
        try common.exclusive(ctx, inv, &.{ "repo", "group" });
        if (org.len == 0 or eql(org, ".") or eql(org, "..") or std.mem.indexOfAny(u8, org, "/\\") != null) return common.usage(ctx, "expected an organization name", .{});
        var client = try common.hostClient(ctx, null);
        const path = try std.fmt.allocPrint(ctx.alloc, "/orgs/{s}/labels", .{try api.escape(ctx.alloc, org)});
        const values = try page.all(&client, path, null);
        if (as_json) return common.printJson(ctx, try shapes.list(ctx, .{ .host = client.host, .owner = org, .name = "" }, values, shapes.label));
        for (values) |v| try ctx.out.print("{s}\t{s}\n", .{ try common.clean(ctx, shape.text(v, "name")), try common.clean(ctx, try shapes.color(ctx, v)) });
        return 0;
    }
    var at = try target(ctx, inv);
    const labels = eql(inv.path(), "label list");
    const releases = eql(inv.path(), "release list");
    const state = try common.choice(ctx, inv, "state", &.{ "all", "active", "closed" });
    const path = if (labels) try at.path("/labels", .{}) else if (releases) try at.path("/releases", .{}) else try at.path("/milestones?state={s}", .{if (eql(state, "active")) "open" else state});
    const values = try page.fetch(&at.client, path, null, Filter{ .title = inv.get("title"), .search = inv.get("search") });
    if (as_json) return common.printJson(ctx, try shapes.list(ctx, at.repo, values, if (labels) shapes.label else if (releases) shapes.release else shapes.milestone));
    for (values) |v| {
        if (inv.on("show-id")) try ctx.out.print("{d}\t", .{shape.int(v, "id")});
        const title = shape.text(v, if (labels or releases) "name" else "title");
        const detail = if (labels) try shapes.color(ctx, v) else if (releases) shape.text(v, "tag_name") else shapes.milestoneState(v);
        try ctx.out.print("{s}\t{s}\n", .{ try common.clean(ctx, title), try common.clean(ctx, detail) });
    }
    return 0;
}

fn releasePath(at: *Place, tag: ?[]const u8) ![]const u8 {
    if (tag) |t| return at.path("/releases/tags/{s}", .{try api.escape(at.ctx.alloc, t)});
    return at.path("/releases/latest", .{});
}

fn get(ctx: *Ctx, inv: *const Invocation) !u8 {
    const as_json = try common.wantsJson(ctx, inv);
    var at = try target(ctx, inv);
    const labels = eql(inv.path(), "label get");
    const releases = eql(inv.path(), "release view");
    const item = if (releases) try at.client.getValue(try releasePath(&at, inv.arg(0))) else try at.get("/{s}/{d}", .{ if (labels) "labels" else "milestones", try common.id(ctx, inv.arg(0) orelse return common.usage(ctx, "supply a milestone ID", .{}), "ID") });
    if (inv.on("web")) {
        try ctx.openBrowser(shape.text(item, "html_url"));
        return 0;
    }
    const value = if (labels) try shapes.label(ctx, at.repo, item) else if (releases) try shapes.release(ctx, at.repo, item) else try shapes.milestone(ctx, at.repo, item);
    if (as_json) return common.printJson(ctx, value);
    try common.line(ctx, "name", shape.text(value, if (labels or releases) "name" else "title"));
    if (labels) try common.line(ctx, "color", shape.text(value, "color")) else if (releases) try common.line(ctx, "tag", shape.text(value, "tag_name")) else try common.line(ctx, "state", shape.text(value, "state"));
    try common.prose(ctx, shape.text(value, "description"));
    return 0;
}

fn label(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try target(ctx, inv);
    if (eql(inv.path(), "label edit")) {
        const id = try common.id(ctx, try common.required(ctx, inv, "label-id"), "label ID");
        const color = if (inv.get("color")) |c| try @import("../cmd/label.zig").color(ctx, c) else null;
        if (color == null and !inv.given("new-name") and !inv.given("description")) return common.usage(ctx, "supply a label change", .{});
        _ = try at.send(.PATCH, "/labels/{d}", .{id}, .{ .name = inv.get("new-name"), .description = inv.get("description"), .color = color });
        return 0;
    }
    const deleting = eql(inv.path(), "label delete");
    var a = try Argv.init(ctx, &.{ "label", if (deleting) "delete" else "create", "-R", try at.spec() });
    try a.flag("color", inv.get("color"));
    try a.flag("description", inv.get("description"));
    try a.on("yes", deleting);
    try a.add("--");
    try a.add(inv.arg(0) orelse try common.required(ctx, inv, "name"));
    return a.run();
}

fn milestone(ctx: *Ctx, inv: *const Invocation) !u8 {
    var at = try target(ctx, inv);
    if (eql(inv.path(), "milestone create")) {
        var a = try Argv.init(ctx, &.{ "milestone", "create", "-R", try at.spec() });
        try a.flag("description", inv.get("description"));
        try a.flag("due", inv.get("due-date"));
        try a.add("--");
        try a.add(try common.required(ctx, inv, "title"));
        return a.run();
    }
    const id = try common.id(ctx, inv.arg(0).?, "milestone ID");
    if (eql(inv.path(), "milestone delete")) {
        try at.delete("/milestones/{d}", .{id});
        return 0;
    }
    const state = try common.choice(ctx, inv, "state", &.{ "activate", "close" });
    var patch: json.Value = .{ .object = .empty };
    for ([_][]const u8{ "title", "description" }) |key| if (inv.get(key)) |v| try shapes.put(ctx, &patch, key, v);
    if (inv.given("state")) try shapes.put(ctx, &patch, "state", if (eql(state, "close")) "closed" else "open");
    if (inv.get("due-date")) |d| {
        const args: @import("../cli.zig").Args = .{ .names = &.{"due"}, .values = &.{d}, .positionals = &.{} };
        try shapes.put(ctx, &patch, "due_on", (try @import("../cmd/milestone.zig").due(ctx, &args)).?);
    }
    if (patch.object.count() == 0) return common.usage(ctx, "supply a milestone change", .{});
    _ = try at.send(.PATCH, "/milestones/{d}", .{id}, patch);
    return 0;
}

fn release(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "notes", "notes-file" });
    var at = try target(ctx, inv);
    var verb = inv.path()["release ".len..];
    const tag = inv.arg(0).?;
    const files = inv.positionals[1..];
    if (eql(verb, "upload") and files.len == 0) return common.usage(ctx, "name at least one asset", .{});
    for (files) |file| {
        if (std.mem.indexOfScalar(u8, file, '#') != null) return common.usage(ctx, "Forgejo uses the file name as the asset name", .{});
        std.Io.Dir.cwd().access(ctx.io, file, .{}) catch return ctx.fail("cannot read {s}", .{file});
    }
    if (eql(verb, "create") and !inv.on("no-update")) {
        const path = try releasePath(&at, tag);
        const resp = try at.client.raw(.GET, path, .{});
        if (resp.ok()) {
            if (inv.given("ref")) return common.usage(ctx, "cannot move an existing tag with --ref", .{});
            verb = "edit";
        } else if (resp.status != 404) return at.client.failStatus(.GET, path, resp);
    }
    var a = try Argv.init(ctx, &.{ "release", verb, "-R", try at.spec() });
    try a.flag("title", inv.get("name"));
    try a.flag("notes", inv.get("notes"));
    try a.flag("notes-file", inv.get("notes-file"));
    try a.flag("target", inv.get("ref"));
    try a.on("yes", inv.on("yes"));
    try a.on("cleanup-tag", inv.on("with-tag"));
    try a.add("--");
    try a.add(tag);
    if (eql(verb, "edit")) {
        if (inv.given("notes") or inv.given("notes-file") or inv.given("name")) {
            const code = try a.run();
            if (code != 0) return code;
        }
        if (files.len == 0) return 0;
        a = try Argv.init(ctx, &.{ "release", "upload", "-R", try at.spec(), "--", tag });
    }
    for (files) |f| try a.add(f);
    return a.run();
}

fn download(ctx: *Ctx, inv: *const Invocation) !u8 {
    try common.exclusive(ctx, inv, &.{ "clobber", "skip-existing" });
    var at = try target(ctx, inv);
    const rel = try at.client.getValue(try releasePath(&at, inv.arg(0)));
    const dir = inv.get("dir") orelse ".";
    const patterns = try common.listed(ctx, inv, "asset-name");
    try std.Io.Dir.cwd().createDirPath(ctx.io, dir);
    var matched = false;
    for (shape.elements(rel, "assets")) |asset| {
        const name = try native.fileName(ctx, shape.text(asset, "name"));
        if (patterns.len > 0) {
            for (patterns) |p| {
                if (term.glob(p, name)) break;
            } else continue;
        }
        matched = true;
        const path = try std.fs.path.join(ctx.alloc, &.{ dir, name });
        if (inv.on("skip-existing")) {
            if (std.Io.Dir.cwd().access(ctx.io, path, .{})) |_| continue else |_| {}
        }
        _ = try at.client.download(shape.text(asset, "browser_download_url"), path, inv.on("clobber"));
        try ctx.out.print("{s}\n", .{path});
    }
    if (!matched) return ctx.fail("no matching assets", .{});
    return 0;
}
