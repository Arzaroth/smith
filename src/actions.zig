//! Forgejo Actions beyond what its API answers in one call: the workflows of
//! a repository, what a dispatch may set, and which jobs a rerun has to name.
const std = @import("std");
const json = std.json;
const Ctx = @import("Ctx.zig");
const api = @import("api.zig");
const repo = @import("repo.zig");
const yaml = @import("yaml.zig");

/// Where Forgejo looks for workflows: the first that exists.
pub const directories = [_][]const u8{ ".forgejo/workflows", ".gitea/workflows", ".github/workflows" };

pub fn isWorkflowFile(name: []const u8) bool {
    return std.mem.endsWith(u8, name, ".yml") or std.mem.endsWith(u8, name, ".yaml");
}

/// `ci` of `ci.yml`.
pub fn stem(file: []const u8) []const u8 {
    return file[0 .. file.len - std.fs.path.extension(file).len];
}

const Entry = struct { name: []const u8, path: []const u8, type: []const u8 = "file" };

/// The workflow files at `ref`, or on the default branch, as the contents API
/// describes them.
pub fn files(client: *api.Client, r: repo.Repo, ref: ?[]const u8) ![]const json.Value {
    const ctx = client.ctx;
    var all: std.ArrayList(json.Value) = .empty;
    for (directories) |dir| {
        const path = try at(ctx, try r.path(ctx.alloc, "/contents/{s}", .{dir}), ref);
        const answer = try client.raw(.GET, path, .{});
        if (answer.status == 404) {
            if (ref) |name| if (missesRef(ctx, answer.body, name)) return ctx.fail("ref \"{s}\" not found in {s}/{s}", .{ name, r.owner, r.name });
            continue;
        }
        if (!answer.ok()) return client.failStatus(.GET, path, answer);
        const v = try client.parseValue(answer.body);
        if (v != .array) continue;
        for (v.array.items) |item| {
            const e = try api.decode(Entry, ctx, item);
            if (std.mem.eql(u8, e.type, "file") and isWorkflowFile(e.name)) try all.append(ctx.alloc, item);
        }
        break;
    }
    return all.items;
}

fn at(ctx: *Ctx, path: []const u8, ref: ?[]const u8) ![]const u8 {
    return if (ref) |name| std.fmt.allocPrint(ctx.alloc, "{s}?ref={s}", .{ path, try api.escape(ctx.alloc, name) }) else path;
}

fn escapedPath(ctx: *Ctx, path: []const u8) ![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |part| try parts.append(ctx.alloc, try api.escape(ctx.alloc, part));
    return std.mem.join(ctx.alloc, "/", parts.items);
}

/// The API answers 404 alike for a missing file and a missing ref; only the
/// text says which.
fn missesRef(ctx: *Ctx, body: []const u8, ref: []const u8) bool {
    const mark = std.fmt.allocPrint(ctx.alloc, "[id: {s}, rel_path: ]", .{ref}) catch return false;
    return std.mem.indexOf(u8, body, mark) != null;
}

pub fn definition(client: *api.Client, r: repo.Repo, path: []const u8, ref: ?[]const u8) ![]const u8 {
    const ctx = client.ctx;
    const url = try at(ctx, try r.path(ctx.alloc, "/contents/{s}", .{try escapedPath(ctx, path)}), ref);
    const answer = try client.raw(.GET, url, .{});
    if (answer.status == 404) {
        if (ref) |name| if (missesRef(ctx, answer.body, name)) return ctx.fail("ref \"{s}\" not found in {s}/{s}", .{ name, r.owner, r.name });
        return ctx.fail("{s} not found in {s}/{s}{s}{s}", .{ path, r.owner, r.name, if (ref != null) " on " else "", ref orelse "" });
    }
    if (!answer.ok()) return client.failStatus(.GET, url, answer);
    const v = try client.parseValue(answer.body);
    const content = if (v == .object) v.object.get("content") orelse .null else .null;
    if (content != .string) return ctx.fail("{s} is not a file in {s}/{s}", .{ path, r.owner, r.name });
    const decoder = std.base64.standard.decoderWithIgnore("\r\n");
    const text = try ctx.alloc.alloc(u8, decoder.calcSizeUpperBound(content.string.len));
    const n = decoder.decode(text, content.string) catch return ctx.fail("cannot decode {s}", .{path});
    return text[0..n];
}

pub const Workflow = struct {
    file: []const u8,
    path: []const u8,
    url: []const u8,
    /// Its `name`, or the file's.
    name: []const u8,
    text: []const u8,

    /// `CI (ci.yml)`.
    pub fn label(w: Workflow, ctx: *Ctx) ![]const u8 {
        return if (std.mem.eql(u8, w.name, w.file)) w.file else std.fmt.allocPrint(ctx.alloc, "{s} ({s})", .{ w.name, w.file });
    }

    fn matches(w: Workflow, raw: []const u8, fold: bool) bool {
        for ([_][]const u8{ w.file, w.path, stem(w.file), w.name }) |key| {
            if (if (fold) std.ascii.eqlIgnoreCase(key, raw) else std.mem.eql(u8, key, raw)) return true;
        }
        return false;
    }
};

pub fn read(client: *api.Client, r: repo.Repo, item: json.Value, ref: ?[]const u8) !Workflow {
    const ctx = client.ctx;
    const e = try api.decode(struct { name: []const u8, path: []const u8, html_url: ?[]const u8 = null }, ctx, item);
    const text = try definition(client, r, e.path, ref);
    return .{ .file = e.name, .path = e.path, .url = e.html_url orelse "", .name = nameOf(ctx, text) orelse e.name, .text = text };
}

fn nameOf(ctx: *Ctx, text: []const u8) ?[]const u8 {
    const v = yaml.parse(ctx.alloc, text) catch return null;
    if (v != .object) return null;
    const name = v.object.get("name") orelse return null;
    return if (name == .string and name.string.len > 0) name.string else null;
}

pub fn workflows(client: *api.Client, r: repo.Repo, ref: ?[]const u8) ![]const Workflow {
    const items = try files(client, r, ref);
    const all = try client.ctx.alloc.alloc(Workflow, items.len);
    for (items, all) |item, *w| w.* = try read(client, r, item, ref);
    return all;
}

/// The workflow with this file name, path, file name without extension or
/// name, exactly or else whatever its case; null when there is none.
pub fn find(ctx: *Ctx, all: []const Workflow, raw_in: []const u8) !?Workflow {
    const raw = std.mem.trim(u8, raw_in, " \t\r\n");
    for ([_]bool{ false, true }) |fold| {
        var found: ?Workflow = null;
        for (all) |w| {
            if (!w.matches(raw, fold)) continue;
            if (found) |f| return ctx.fail("workflow \"{s}\" is ambiguous ({s}, {s}); pass the file name", .{ raw, f.file, w.file });
            found = w;
        }
        if (found) |f| return f;
    }
    return null;
}

pub fn require(client: *api.Client, r: repo.Repo, raw: []const u8, ref: ?[]const u8) !Workflow {
    const ctx = client.ctx;
    const items = try files(client, r, ref);
    for (items) |item| {
        const e = try api.decode(Entry, ctx, item);
        if (std.mem.eql(u8, e.name, raw) or std.mem.eql(u8, e.path, raw)) return read(client, r, item, ref);
    }
    const all = try ctx.alloc.alloc(Workflow, items.len);
    for (items, all) |item, *w| w.* = try read(client, r, item, ref);
    return try find(ctx, all, raw) orelse
        ctx.fail("workflow \"{s}\" not found in {s}/{s}{s}{s}", .{ raw, r.owner, r.name, if (ref != null) " on " else "", ref orelse "" });
}

pub const Input = struct {
    name: []const u8,
    description: []const u8 = "",
    type: []const u8 = "string",
    default: []const u8 = "",
    required: bool = false,
    options: []const []const u8 = &.{},
};

/// The inputs a workflow declares for a dispatch, in order; null when it
/// cannot be dispatched.
pub fn dispatchInputs(ctx: *Ctx, w: Workflow) !?[]const Input {
    const v = yaml.parse(ctx.alloc, w.text) catch |e| switch (e) {
        error.InvalidYaml => return ctx.fail("cannot read {s}: invalid YAML", .{w.path}),
        else => |x| return x,
    };
    switch (if (v == .object) v.object.get("on") orelse .null else .null) {
        .string => |event| return if (std.mem.eql(u8, event, "workflow_dispatch")) &.{} else null,
        .array => |list| {
            for (list.items) |event| if (event == .string and std.mem.eql(u8, event.string, "workflow_dispatch")) return &.{};
            return null;
        },
        .object => |events| {
            const trigger = events.get("workflow_dispatch") orelse return null;
            const declared = if (trigger == .object) trigger.object.get("inputs") orelse return &.{} else return &.{};
            if (declared != .object) return &.{};
            var all: std.ArrayList(Input) = .empty;
            for (declared.object.keys(), declared.object.values()) |name, spec| {
                if (std.mem.eql(u8, name, "<<")) return ctx.fail("cannot read the inputs of {s}: they use a YAML merge", .{w.path});
                var input: Input = .{ .name = name };
                if (spec == .object) {
                    input.description = scalar(spec, "description") orelse "";
                    input.type = scalar(spec, "type") orelse "string";
                    input.default = scalar(spec, "default") orelse "";
                    input.required = std.ascii.eqlIgnoreCase(scalar(spec, "required") orelse "", "true");
                    if (spec.object.get("options")) |options| if (options == .array) {
                        var texts: std.ArrayList([]const u8) = .empty;
                        for (options.array.items) |o| if (o == .string) try texts.append(ctx.alloc, o.string);
                        input.options = texts.items;
                    };
                }
                try all.append(ctx.alloc, input);
            }
            return all.items;
        },
        else => return null,
    }
}

fn scalar(v: json.Value, key: []const u8) ?[]const u8 {
    const found = v.object.get(key) orelse return null;
    return if (found == .string) found.string else null;
}

const Job = struct { id: i64, name: []const u8, status: []const u8, needs: ?[]const []const u8 = null };

pub fn failed(status: []const u8) bool {
    return std.mem.eql(u8, status, "failure") or std.mem.eql(u8, status, "cancelled");
}

/// Reruns the jobs that failed or were cancelled; false when there are none.
/// Forgejo only reruns a whole run or one job with those that need it, so
/// this asks for each, but not for one that another's rerun takes along.
pub fn rerunFailed(client: *api.Client, r: repo.Repo, run: i64) !bool {
    const ctx = client.ctx;
    const jobs_path = try r.path(ctx.alloc, "/actions/runs/{d}/jobs", .{run});
    const jobs = try api.decodeAll(Job, ctx, try array(client, jobs_path));
    const included = try takenAlong(ctx, jobs);
    var any = false;
    for (jobs, 0..) |job, i| {
        if (!failed(job.status) or included[i]) continue;
        if (any) {
            const now = try api.decodeAll(Job, ctx, try array(client, jobs_path));
            const still = for (now) |j| {
                if (j.id == job.id) break failed(j.status);
            } else false;
            if (!still) continue;
        }
        any = true;
        _ = try client.call(.POST, try r.path(ctx.alloc, "/actions/jobs/{d}/rerun", .{job.id}), .{});
    }
    return any;
}

fn takenAlong(ctx: *Ctx, jobs: []const Job) ![]const bool {
    const included = try ctx.alloc.alloc(bool, jobs.len);
    @memset(included, false);
    var queue: std.ArrayList(usize) = .empty;
    for (jobs, 0..) |job, i| {
        if (failed(job.status)) try queue.append(ctx.alloc, i);
    }
    var cursor: usize = 0;
    while (cursor < queue.items.len) : (cursor += 1) {
        const parent = jobs[queue.items[cursor]].name;
        for (jobs, 0..) |job, i| {
            if (included[i]) continue;
            for (job.needs orelse &.{}) |name| {
                if (!std.mem.eql(u8, parent, name)) continue;
                included[i] = true;
                if (!failed(job.status)) try queue.append(ctx.alloc, i);
                break;
            }
        }
    }
    return included;
}

fn array(client: *api.Client, path: []const u8) ![]const json.Value {
    const v = try client.getValue(path);
    return if (v == .array) v.array.items else &.{};
}
