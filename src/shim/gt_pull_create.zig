//! `gt pr create`: which branch is meant, publishing it, and filling in the
//! pull request from its commits.
const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const Clone = @import("gt_pull_git.zig");
const common = @import("gt_common.zig");
const git = @import("../git.zig");
const metadata = @import("gt_pull_metadata.zig");
const pulls = @import("gt_pull_common.zig");
const shape = @import("shape.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Invocation = surface.Invocation;
const eql = std.mem.eql;
const eqlIgnoreCase = std.ascii.eqlIgnoreCase;

pub const flags = [_][]const u8{ "agit", "assignee", "attachment", "base", "body", "body-file", "deadline", "draft", "editor", "fill", "fill-first", "fill-verbose", "head", "label", "milestone", "no-maintainer-edit", "project", "reviewer", "title", "topic", "web", "yes" };

const author_reviews = "--reviewer cannot include @me; the author of a pull request does not review it";

fn only(ctx: *Ctx, inv: *const Invocation, comptime mode: []const u8, comptime why: []const u8, allowed: []const []const u8) !void {
    for (flags) |name| {
        if (inv.given(name) and !eql(u8, name, mode) and !eql(u8, name, "yes") and !surface.contains(allowed, name))
            return common.usage(ctx, "--{s} cannot be combined with --" ++ mode ++ "; " ++ why, .{name});
    }
}

/// Everything that can be told wrong without a request.
fn validate(ctx: *Ctx, inv: *const Invocation) !void {
    if (inv.on("editor") and (inv.given("body") or inv.given("body-file"))) return common.usage(ctx, "--editor cannot be combined with --body or --body-file", .{});
    if (inv.given("body") and inv.given("body-file")) return common.usage(ctx, "--body cannot be combined with --body-file", .{});
    const fills = [_][]const u8{ "fill", "fill-first", "fill-verbose" };
    for (fills, 0..) |a, i| for (fills[i + 1 ..]) |b| if (inv.on(a) and inv.on(b)) return common.usage(ctx, "--{s} cannot be combined with --{s}", .{ a, b });
    if (inv.get("title")) |t| if (std.mem.trim(u8, t, " \t\r\n").len == 0) return common.usage(ctx, "pull request title cannot be empty", .{});
    const topic = inv.get("topic") orelse "";
    if (inv.on("agit")) {
        if (inv.given("sudo")) return common.usage(ctx, "--agit cannot impersonate another user with --sudo", .{});
        if (std.mem.indexOfScalar(u8, inv.get("head") orelse "", ':') != null) return common.usage(ctx, "--agit requires a local branch without an owner", .{});
        for ([_][]const u8{ "json", "jq", "csv", "template" }) |name| if (inv.given(name)) return common.usage(ctx, "--{s} cannot be combined with --agit; AGit creates the pull request through git push", .{name});
        if (inv.on("web")) return common.usage(ctx, "--web cannot be combined with --agit; AGit creates the pull request through git push, without a branch to compare", .{});
        try only(ctx, inv, "agit", "AGit pushes carry only a title and body", &.{ "title", "body", "body-file", "editor", "head", "base", "draft", "fill", "fill-first", "fill-verbose", "topic" });
        if (topic.len > 0 and eql(u8, topic, inv.get("base") orelse "")) return topicIsBase(ctx, topic);
    } else if (topic.len > 0) return common.usage(ctx, "--topic requires --agit", .{});
    if (inv.on("web")) try only(ctx, inv, "web", "the browser only receives --head, --base, --title, --body, --body-file", &.{ "head", "base", "title", "body", "body-file" });
    try metadata.checkMilestone(ctx, inv);
}

fn topicIsBase(ctx: *Ctx, topic: []const u8) error{Usage} {
    return common.usage(ctx, "the AGit topic {s} must differ from the base branch; pass another --topic", .{topic});
}

fn sameBranch(ctx: *Ctx, head: []const u8, base: []const u8, explicit: bool) !void {
    if (head.len == 0 or !eql(u8, head, base)) return;
    if (explicit) return common.usage(ctx, "--head cannot be the base branch \"{s}\"", .{base});
    return common.usage(ctx, "must be on a branch named differently than \"{s}\"; create a branch or pass --head", .{base});
}

const Attachment = struct { name: []const u8, file: std.Io.File, size: u64 };

fn openAttachments(ctx: *Ctx, inv: *const Invocation) ![]const Attachment {
    var list: std.ArrayList(Attachment) = .empty;
    errdefer for (list.items) |a| a.file.close(ctx.io);
    for (inv.names, inv.values) |n, path| {
        if (!eql(u8, n, "attachment")) continue;
        const file = std.Io.Dir.cwd().openFile(ctx.io, try common.inCwd(ctx, path), .{}) catch |e| switch (e) {
            error.IsDir => return common.usage(ctx, "{s} is not a regular file", .{path}),
            else => return ctx.fail("cannot read {s}: {t}", .{ path, e }),
        };
        errdefer file.close(ctx.io);
        const stat = file.stat(ctx.io) catch |e| return ctx.fail("cannot read {s}: {t}", .{ path, e });
        if (stat.kind != .file) return common.usage(ctx, "{s} is not a regular file", .{path});
        try list.append(ctx.alloc, .{ .name = std.fs.path.basename(path), .file = file, .size = stat.size });
    }
    return list.items;
}

/// Where the pull request comes from.
const Head = struct {
    /// Set for a fork's branch.
    owner: []const u8 = "",
    branch: []const u8,
    local: []const u8,
    remote: []const u8 = "",
    repository: []const u8 = "",
    /// The remote branch's commit, when it is ahead of the local one.
    newer: []const u8 = "",
    push: bool = false,
    needs_fork: bool = false,
    keep_upstream: bool = false,

    fn name(h: Head, ctx: *Ctx) ![]const u8 {
        return if (h.owner.len > 0) std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ h.owner, h.branch }) else h.branch;
    }
};

fn ownerOf(repository: []const u8) []const u8 {
    return repository[0 .. std.mem.indexOfScalar(u8, repository, '/') orelse repository.len];
}

const Creation = struct {
    ctx: *Ctx,
    inv: *const Invocation,
    t: *target.Place,
    clone: Clone,
    base: []const u8 = "",
    base_repo: ?json.Value = null,
    published: []const u8 = "",
    expected_tip: ?[]const u8 = null,

    fn baseRepository(c: *Creation) !json.Value {
        if (c.base_repo == null) c.base_repo = try c.t.client.getValue(try c.t.repo.path(c.ctx.alloc, "", .{}));
        return c.base_repo.?;
    }

    fn checkEnabled(c: *Creation) !void {
        const r = try c.baseRepository();
        if (shape.at(r, "has_pull_requests") == .bool and !shape.on(r, "has_pull_requests")) return c.ctx.fail("pull requests are disabled in {s}", .{try c.clone.baseName()});
    }

    /// Whether the account may push to a repository that is a fork of this one.
    fn pushableFork(c: *Creation, repository: []const u8) !bool {
        if (repository.len == 0 or eqlIgnoreCase(ownerOf(repository), c.t.repo.owner)) return false;
        const r = try c.t.client.raw(.GET, try std.fmt.allocPrint(c.ctx.alloc, "/repos/{s}", .{repository}), .{});
        if (!r.ok()) return false;
        const found = try c.t.client.parseValue(r.body);
        return eqlIgnoreCase(shape.text(found, "parent.full_name"), try c.clone.baseName()) and shape.on(found, "permissions.push");
    }

    fn head(c: *Creation, raw: []const u8) !Head {
        const ctx = c.ctx;
        const colon = std.mem.indexOfScalar(u8, raw, ':');
        const branch = if (raw.len == 0) try Clone.currentBranch(ctx) orelse "" else if (colon) |i| raw[i + 1 ..] else raw;
        const owner = if (colon) |i| raw[0..i] else "";
        var h: Head = .{ .owner = if (eqlIgnoreCase(owner, c.t.repo.owner)) "" else owner, .branch = branch, .local = branch };
        if (branch.len == 0 or (raw.len > 0 and eql(u8, try h.name(ctx), c.base)) or !try c.clone.inside()) return h;
        const tip = try c.clone.commitOf("refs/heads/{s}", .{branch}) orelse return h;
        const config = try c.clone.branchConfig(branch);
        const push = try c.clone.pushTarget(config);
        const push_repo = try c.clone.pushRepository(push.remote) orelse "";
        if (colon != null and (!eql(u8, push.branch, branch) or !eqlIgnoreCase(ownerOf(push_repo), owner))) {
            h.local = "";
            return h;
        }
        const configured = push_repo.len > 0 and eql(u8, push.branch, branch);
        if (configured) {
            if (!try c.clone.is(push_repo) and !try c.pushableFork(push_repo)) return ctx.fail("Git remote \"{s}\" must push to {s} or a fork you can push to", .{ push.remote, try c.clone.baseName() });
            h.remote = push.remote;
            h.repository = push_repo;
            h.keep_upstream = config.remote.len > 0 and !eql(u8, config.remote, push.remote);
            if (!try c.clone.is(push_repo)) h.owner = ownerOf(push_repo);
        }
        if (eql(u8, try h.name(ctx), c.base)) return h;
        if (h.remote.len == 0) {
            try c.findFork(&h);
            if (h.needs_fork) return h;
            h.owner = ownerOf(h.repository);
        }
        if (h.remote.len == 0) {
            h.remote = switch (try c.clone.findBaseRemote(c.inv)) {
                .one => |remote| remote,
                .none => if (c.inv.given("remote")) try c.clone.requireBaseRemote(c.inv) else return h,
                .several => try c.clone.requireBaseRemote(c.inv),
            };
            h.repository = try c.clone.baseName();
        }
        if (eqlIgnoreCase(try c.clone.remoteRepository(h.remote) orelse "", h.repository)) {
            if (try c.clone.commitOf("refs/remotes/{s}/{s}", .{ h.remote, branch })) |published| {
                if (eql(u8, published, tip)) return h;
                if (try c.clone.isAncestor(tip, published)) {
                    h.newer = published;
                    return h;
                }
            }
        }
        h.push = true;
        return h;
    }

    /// The fork to push a new branch to: `origin`, or the account's only one.
    fn findFork(c: *Creation, h: *Head) !void {
        const me = target.me(c.ctx, &c.t.client) catch "";
        var fork: struct { remote: []const u8 = "", repository: []const u8 = "" } = .{};
        var forks: usize = 0;
        var base_origin = false;
        var base_remote = false;
        for (try git.remotes(c.ctx)) |r| {
            const repository = try c.clone.pushRepository(r.name) orelse continue;
            const origin = eql(u8, r.name, "origin");
            if (try c.clone.is(repository)) {
                base_remote = true;
                base_origin = base_origin or origin;
                continue;
            }
            if (eqlIgnoreCase(ownerOf(repository), c.t.repo.owner)) continue;
            if (!origin and !(me.len > 0 and eqlIgnoreCase(ownerOf(repository), me))) continue;
            if (!eql(u8, fork.remote, "origin")) fork = .{ .remote = r.name, .repository = repository };
            forks += 1;
        }
        const repository = try c.baseRepository();
        const pushable = shape.on(repository, "permissions.push");
        if (base_origin and pushable) return;
        if (!eql(u8, fork.remote, "origin") and forks != 1) {
            h.needs_fork = forks == 0 and base_remote and (base_origin or !pushable);
            return;
        }
        if (!try c.pushableFork(fork.repository)) return;
        h.remote = fork.remote;
        h.repository = fork.repository;
    }

    /// Forks the repository, once agreed to on a terminal, and adds the fork
    /// as a remote.
    fn makeFork(c: *Creation, h: *Head) !void {
        const ctx = c.ctx;
        const base = try c.clone.baseName();
        if (!ctx.interactive()) return ctx.fail("you cannot push to {s}; fork it with gt repo fork --add-remote and retry", .{base});
        const me = try target.me(ctx, &c.t.client);
        const remotes = try git.remotes(ctx);
        for ([_][]const u8{ "fork", me }) |name| {
            const taken = for (remotes) |r| {
                if (eql(u8, r.name, name)) break true;
            } else false;
            if (!taken) {
                try pulls.agree(ctx, c.inv, "You cannot push to {s}. Fork it and push branch {s} to the fork?", .{ base, h.branch });
                const made = try c.t.client.sendValue(.POST, try c.t.repo.path(ctx.alloc, "/forks", .{}), .{});
                const ssh = for (remotes) |r| {
                    if (try c.clone.owns(r.name)) break if (r.parse()) |u| u.ssh else false;
                } else false;
                try c.clone.run(&.{ "remote", "add", "--", name, shape.text(made, if (ssh) "ssh_url" else "clone_url") });
                h.remote = name;
                h.repository = shape.text(made, "full_name");
                return;
            }
            const there = try c.clone.pushRepository(name) orelse continue;
            if (!try c.pushableFork(there)) continue;
            try pulls.agree(ctx, c.inv, "You cannot push to {s}. Push branch {s} to your fork {s}?", .{ base, h.branch, there });
            h.remote = name;
            h.repository = there;
            return;
        }
        return ctx.fail("you cannot push to {s}, and Git remotes fork and {s} point elsewhere; add a remote of your fork and retry", .{ base, me });
    }

    /// Pushes what the server lacks of the head branch, after checking that
    /// the pull request can be made. Returns the head as the API names it.
    fn publish(c: *Creation, given: Head) ![]const u8 {
        const ctx = c.ctx;
        var h = given;
        c.published = h.repository;
        if (h.newer.len > 0) try common.warn(ctx, "Branch {s} is behind {s}/{s}; the pull request uses the remote branch", .{ h.local, h.remote, h.branch });
        if (!h.push and !h.needs_fork) return h.name(ctx);
        try c.checkEnabled();
        _ = try c.t.client.getValue(try c.t.repo.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, c.base)}));
        if (h.needs_fork) {
            try c.makeFork(&h);
            c.published = h.repository;
            h.owner = ownerOf(h.repository);
        }
        const path = try c.t.repo.path(ctx.alloc, "/pulls/{s}/{s}", .{ try api.escape(ctx.alloc, c.base), try api.escape(ctx.alloc, try h.name(ctx)) });
        const r = try c.t.client.raw(.GET, path, .{});
        if (r.ok()) {
            const existing = try c.t.client.parseValue(r.body);
            if (pulls.isOpen(existing)) return ctx.fail("a pull request for {s} into {s} already exists in {s}; see {s}", .{ try h.name(ctx), c.base, try c.clone.baseName(), shape.text(existing, "html_url") });
            if (!eql(u8, shape.text(existing, "state"), "closed")) return ctx.fail("could not determine whether the pull request is open", .{});
        } else if (r.status != 404) return c.t.client.failStatus(.GET, path, r);
        if (!h.needs_fork) try pulls.agree(ctx, c.inv, "Push branch {s} to {s} first?", .{ h.local, h.remote });
        try c.clone.checkPush(h.remote, h.repository);
        const destination = try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{h.local});
        const ref = try std.fmt.allocPrint(ctx.alloc, "{s}:{s}", .{ c.expected_tip orelse destination, destination });
        try c.clone.reach(h.remote, if (h.keep_upstream or c.expected_tip != null) &.{ "push", "--quiet", "--", h.remote, ref } else &.{ "push", "--set-upstream", "--quiet", "--", h.remote, ref });
        if (c.expected_tip != null and !h.keep_upstream) {
            try c.clone.record(h.local, "remote", h.remote);
            try c.clone.record(h.local, "merge", destination);
        }
        try common.done(ctx, c.inv, "Pushed {s} to {s}", .{ h.local, h.remote });
        // The branch now follows the fork; this keeps finding its base.
        if (!h.keep_upstream and h.owner.len > 0) if (try c.clone.baseRemote(c.inv)) |remote| try c.clone.record(h.local, Clone.base_remote_key, remote);
        return h.name(ctx);
    }

    const Message = struct { subject: []const u8, body: []const u8 };

    /// The commits the base lacks. Null when there is none, which only the
    /// remote's own base branch can prove.
    fn commits(c: *Creation, h: Head, all: bool) !?[]const Message {
        const ctx = c.ctx;
        var list: std.ArrayList(Message) = .empty;
        if (c.base.len == 0 or h.local.len == 0 or c.base[0] == '-' or h.local[0] == '-' or !try c.clone.inside()) return list.items;
        if (!c.inv.on("agit") and h.remote.len == 0 and !h.needs_fork) return list.items;
        const to = if (h.newer.len > 0) h.newer else try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}", .{h.local});
        var out: []const u8 = "";
        if (try c.clone.baseRemote(c.inv)) |remote| {
            if (try c.log(try std.fmt.allocPrint(ctx.alloc, "refs/remotes/{s}/{s}..{s}", .{ remote, c.base, to }), all)) |ahead| {
                if (ahead.len == 0) return null;
                out = ahead;
            }
        }
        if (out.len == 0) out = try c.log(try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}..{s}", .{ c.base, to }), all) orelse "";
        var entries = std.mem.splitScalar(u8, out, 0x1e);
        while (entries.next()) |entry| {
            const text = std.mem.trim(u8, entry, " \t\r\n");
            const i = std.mem.indexOfScalar(u8, text, 0x1f) orelse text.len;
            if (i > 0) try list.append(ctx.alloc, .{ .subject = text[0..i], .body = std.mem.trim(u8, text[@min(i + 1, text.len)..], " \t\r\n") });
        }
        return list.items;
    }

    fn log(c: *Creation, range: []const u8, all: bool) !?[]const u8 {
        return c.clone.read(&.{ "log", if (all) "--reverse" else "-2", "--format=%s%x1f%b%x1e", range, "--" });
    }
};

/// Every commit's message, oldest first; the only one's body, since its
/// subject is the title.
fn verboseBody(ctx: *Ctx, messages: []const Creation.Message) ![]const u8 {
    var body: std.ArrayList(u8) = .empty;
    if (messages.len == 1) {
        try body.appendSlice(ctx.alloc, messages[0].body);
    } else for (messages, 0..) |m, i| {
        if (i > 0) try body.appendSlice(ctx.alloc, "\n\n---\n\n");
        try body.appendSlice(ctx.alloc, m.subject);
        if (m.body.len > 0) try body.print(ctx.alloc, "\n\n{s}", .{m.body});
    }
    const most = 60000;
    if (body.items.len <= most) return body.items;
    var end: usize = most;
    while (end > 0 and body.items[end] & 0xc0 == 0x80) end -= 1;
    return std.mem.concat(ctx.alloc, u8, &.{ body.items[0..end], "\n\n…" });
}

/// `fix-the_login` as `Fix The Login`.
fn titleFrom(ctx: *Ctx, head: []const u8) ![]const u8 {
    const branch = head[if (std.mem.lastIndexOfScalar(u8, head, ':')) |i| i + 1 else 0..];
    const lower = try std.ascii.allocLowerString(ctx.alloc, branch);
    var title: std.ArrayList(u8) = .empty;
    var it = std.mem.tokenizeAny(u8, lower, "_- \t");
    while (it.next()) |word| {
        if (title.items.len > 0) try title.append(ctx.alloc, ' ');
        try title.append(ctx.alloc, std.ascii.toUpper(word[0]));
        try title.appendSlice(ctx.alloc, word[1..]);
    }
    return title.items;
}

const template_paths = [_][]const u8{
    "PULL_REQUEST_TEMPLATE.md",          "pull_request_template.md",
    ".forgejo/PULL_REQUEST_TEMPLATE.md", ".forgejo/pull_request_template.md",
    ".gitea/PULL_REQUEST_TEMPLATE.md",   ".gitea/pull_request_template.md",
    ".github/PULL_REQUEST_TEMPLATE.md",  ".github/pull_request_template.md",
};

fn template(ctx: *Ctx, t: *target.Place, ref: []const u8) ![]const u8 {
    for (template_paths) |path| {
        const r = try t.client.raw(.GET, try t.repo.path(ctx.alloc, "/raw/{s}?ref={s}", .{ path, try api.escape(ctx.alloc, ref) }), .{ .accept = "*/*" });
        if (!r.ok()) continue;
        if (!std.mem.startsWith(u8, r.body, "---\n")) return r.body;
        const end = std.mem.indexOfPos(u8, r.body, 3, "\n---\n") orelse return r.body;
        return std.mem.trimStart(u8, r.body[end + 5 ..], "\r\n");
    }
    return "";
}

pub fn run(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try validate(ctx, inv);
    const wanted_labels = try metadata.names(ctx, inv, "label", "label");
    var assignees = try metadata.names(ctx, inv, "assignee", "assignee");
    var reviewers = try metadata.Reviewers.read(ctx, inv, "reviewer");
    if (metadata.hasName(reviewers.people(), "@me")) return common.usage(ctx, author_reviews, .{});
    const attachments = try openAttachments(ctx, inv);
    defer for (attachments) |a| a.file.close(ctx.io);
    const due = try common.deadline(ctx, inv);
    if (due) |d| if (d.len == 0) return common.usage(ctx, "invalid --deadline; use YYYY-MM-DD, RFC3339 or a Unix timestamp", .{});
    const given_body = try common.written(ctx, inv, "body", "body-file");
    const asks = ctx.interactive() and for (flags) |name| {
        if (inv.given(name) and !eql(u8, name, "yes")) break false;
    } else true;

    const agit = inv.on("agit");
    var raw_head = inv.get("head") orelse "";
    const given_base = inv.get("base") orelse "";
    if (raw_head.len == 0) {
        const branch = try Clone.currentBranch(ctx) orelse return common.usage(ctx, "pr create requires --head outside a branch checkout", .{});
        if (agit) raw_head = branch;
    } else if (!agit) try sameBranch(ctx, raw_head, given_base, true);
    var place = try target.repository(ctx, inv, null);
    const t = &place;
    if (std.mem.indexOfScalar(u8, raw_head, ':')) |i| if (eqlIgnoreCase(raw_head[0..i], t.repo.owner) and !agit) try sameBranch(ctx, raw_head[i + 1 ..], given_base, true);
    try reviewers.localTeams(ctx, t, "reviewer");
    if (reviewers.reviewers != null and metadata.hasName(reviewers.people(), try target.me(ctx, &t.client))) return common.usage(ctx, author_reviews, .{});
    try metadata.refuseProjects(ctx, inv, &.{"project"});
    const labels = try metadata.labels(ctx, t, wanted_labels);
    const milestone: ?i64 = if (inv.get("milestone")) |m| (if (m.len == 0 or eql(u8, m, "0")) null else try metadata.milestone(ctx, t, m)) else null;
    assignees = try metadata.expandMe(ctx, &t.client, assignees);
    try metadata.checkUsers(ctx, &t.client, try std.mem.concat(ctx.alloc, []const u8, &.{ assignees, reviewers.people() }));
    try reviewers.checkTeams(ctx, t);

    var c: Creation = .{ .ctx = ctx, .inv = inv, .t = t, .clone = .{ .ctx = ctx, .place = t }, .base = given_base };
    if (c.base.len == 0) {
        const r = try c.baseRepository();
        try c.checkEnabled();
        c.base = shape.text(r, "default_branch");
        if (c.base.len == 0) return common.usage(ctx, "pr create requires --base: the repository has no default branch", .{});
    }
    var head: Head = .{ .branch = raw_head, .local = raw_head };
    if (!agit) {
        head = try c.head(raw_head);
        try sameBranch(ctx, try head.name(ctx), c.base, inv.given("head"));
    }
    const from_first = inv.on("fill-first");
    const verbose = inv.on("fill-verbose");
    const found = try c.commits(head, from_first or verbose);
    if (found == null and !agit) return ctx.fail("no commits between {s} and {s}; commit your changes to {s} first", .{ c.base, head.local, head.local });
    const messages = found orelse &.{};
    if (inv.on("web")) {
        const name = try c.publish(head);
        var q = try common.Query.init(ctx, "{s}/compare/{s}...{s}", .{ try t.repo.webUrl(ctx.alloc, "", .{}), try escapeRef(ctx, c.base), try escapeRef(ctx, name) });
        if (given_body) |b| try q.add("body", b);
        try q.add("expand", "1");
        try q.add("title", inv.get("title"));
        try ctx.openBrowser(q.path.items);
        return 0;
    }
    if ((from_first or verbose) and messages.len == 0) return ctx.fail("--{s} needs the commits of {s} that {s} lacks in the local clone", .{ if (from_first) "fill-first" else "fill-verbose", try head.name(ctx), c.base });
    var defaults: Creation.Message = if (messages.len == 1 or from_first) messages[0] else .{ .subject = "", .body = "" };
    if (verbose) defaults.body = try verboseBody(ctx, messages);
    var title = inv.get("title") orelse if (defaults.subject.len > 0) defaults.subject else try titleFrom(ctx, try head.name(ctx));
    if (asks) {
        const answer = try ctx.prompt(try std.fmt.allocPrint(ctx.alloc, "Title ({s}):", .{title}));
        if (answer.len > 0) title = answer;
    }
    if (title.len == 0) return common.usage(ctx, "pr create requires --title", .{});
    const seeds = inv.on("editor") or (asks and try ctx.confirm("Write a body in your editor?", false));
    var body = given_body orelse if (inv.on("fill") or from_first or verbose or !inv.given("title")) defaults.body else "";
    if (seeds) {
        const seed = try template(ctx, t, c.base);
        body = std.mem.trimEnd(u8, try ctx.editText("PULL_REQUEST.md", if (seed.len > 0) seed else defaults.body), " \t\r\n");
    }
    if (inv.on("draft")) title = try pulls.draftTitle(ctx.alloc, title, true);
    if (agit) return pushAgit(&c, raw_head, title, body);
    const name = try c.publish(head);
    const item = try t.client.sendValue(.POST, try t.repo.path(ctx.alloc, "/pulls", .{}), .{
        .assignees = assignees,
        .base = c.base,
        .body = body,
        .due_date = due,
        .head = name,
        .labels = labels,
        .milestone = milestone,
        .title = title,
    });
    return finish(&c, &p, item, reviewers, attachments);
}

fn escapeRef(ctx: *Ctx, ref: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, ctx.alloc, try api.escape(ctx.alloc, ref), "%2F", "/");
}

/// What the request to create a pull request cannot carry. One that fails
/// leaves the pull request, which is still printed.
fn finish(c: *Creation, p: *const common.Printer, created: json.Value, reviewers: metadata.Reviewers, attachments: []const Attachment) !u8 {
    const ctx = c.ctx;
    const t = c.t;
    const n = pulls.numberOf(created);
    if (ctx.dry_run == null and n == 0) return ctx.fail("the server did not return a valid pull request number", .{});
    var item = created;
    var failed = false;
    if (!reviewers.none()) {
        if (reviewers.send(ctx, t, .POST, n)) {
            item = try pulls.view(ctx, t, n);
        } else |e| try followUp(e, &failed);
    }
    for (attachments) |a| {
        _ = t.client.uploadFile(try t.repo.path(ctx.alloc, "/issues/{d}/assets?name={s}", .{ n, try api.escape(ctx.alloc, a.name) }), a.name, a.file, a.size) catch |e| try followUp(e, &failed);
    }
    // Forgejo ignores this when creating a pull request.
    if (c.inv.on("no-maintainer-edit")) _ = pulls.edit(ctx, t, n, .{ .allow_maintainer_edit = false }) catch |e| try followUp(e, &failed);
    if (failed) try ctx.err.print("pull request #{d} was created, but the changes above failed\n", .{n});
    try common.done(ctx, c.inv, "Created pull request {s}", .{try common.titled(ctx, t.repo, n, item)});
    if (p.out == null) try ctx.out.print("{s}\n", .{shape.text(item, "html_url")}) else _ = try pulls.result(p, t, item);
    return @intFromBool(failed);
}

fn followUp(e: anyerror, failed: *bool) !void {
    if (e != error.Reported) return e;
    failed.* = true;
}

/// Creates the pull request by pushing to `refs/for/BASE/TOPIC`.
fn pushAgit(c: *Creation, head: []const u8, title: []const u8, body: []const u8) !u8 {
    const ctx = c.ctx;
    const given_topic = c.inv.get("topic") orelse "";
    const topic = if (given_topic.len > 0) given_topic else head;
    if (eql(u8, topic, c.base)) return topicIsBase(ctx, topic);
    if (!try c.clone.validBranch(head) or !try c.clone.validBranch(topic)) return common.usage(ctx, "invalid branch or topic name", .{});
    const remote = try c.clone.requireBaseRemote(c.inv);
    try c.clone.checkPush(remote, try c.clone.baseName());
    try c.checkEnabled();
    const me = try target.me(ctx, &c.t.client);
    if (given_topic.len == 0) if ((try c.clone.branchConfig(head)).number) |n| {
        const r = try c.t.client.raw(.GET, try c.t.repo.path(ctx.alloc, "/pulls/{d}", .{n}), .{});
        if (r.ok()) {
            const owner = try c.t.client.parseValue(r.body);
            const by = shape.text(owner, "user.login");
            if (pulls.isOpen(owner) and shape.text(owner, "head.label").len == 0 and !eqlIgnoreCase(by, me))
                return ctx.fail("branch {s} belongs to AGit pull request {s} by {s}, which only its author can push to; pass --topic to open your own pull request", .{ head, try common.titled(ctx, c.t.repo, n, owner), by });
        }
    };
    var args: std.ArrayList([]const u8) = .empty;
    try args.appendSlice(ctx.alloc, &.{ "push", "--quiet", "-o", try option(ctx, "title", title) });
    if (body.len > 0) try args.appendSlice(ctx.alloc, &.{ "-o", try option(ctx, "description", body) });
    try args.appendSlice(ctx.alloc, &.{ "--", remote, try std.fmt.allocPrint(ctx.alloc, "refs/heads/{s}:refs/for/{s}/{s}", .{ head, c.base, topic }) });
    const pushed = try c.clone.tryReach(remote, args.items);
    if (pushed.err.len > 0) try ctx.err.print("{s}\n", .{pushed.err});
    if (pushed.code != 0) return ctx.fail("Git did not push {s} to refs/for/{s}/{s}; see its output above", .{ head, c.base, topic });
    const sha = try c.clone.commitOf("refs/heads/{s}", .{head}) orelse "";
    var mine: ?json.Value = null;
    var count: usize = 0;
    for (try c.t.client.listValues(try c.t.repo.path(ctx.alloc, "/pulls?state=open", .{}), 50, null)) |item| {
        if (shape.text(item, "head.label").len > 0 or !eql(u8, pulls.headSha(item), sha) or !eql(u8, shape.text(item, "base.ref"), c.base) or !eqlIgnoreCase(shape.text(item, "user.login"), me)) continue;
        mine = item;
        count += 1;
    }
    if (count != 1) {
        try common.warn(ctx, "Pushed {s}, but could not find its pull request among your open AGit pull requests into {s}", .{ head, c.base });
        return 0;
    }
    const n = pulls.numberOf(mine.?);
    try c.clone.record(head, Clone.number_key, try std.fmt.allocPrint(ctx.alloc, "{d}", .{n}));
    try c.clone.record(head, Clone.base_remote_key, remote);
    try common.done(ctx, c.inv, "Created pull request {s}", .{try common.titled(ctx, c.t.repo, n, mine.?)});
    try ctx.out.print("{s}\n", .{shape.text(mine.?, "html_url")});
    return 0;
}

/// A push option holds one line; Forgejo takes others in base64.
fn option(ctx: *Ctx, comptime name: []const u8, value: []const u8) ![]const u8 {
    for (value) |ch| {
        if (ch < 0x20 or ch > 0x7e) break;
    } else return std.mem.concat(ctx.alloc, u8, &.{ name ++ "=", value });
    const encoded = try ctx.alloc.alloc(u8, std.base64.standard.Encoder.calcSize(value.len));
    return std.mem.concat(ctx.alloc, u8, &.{ name ++ "={base64}", std.base64.standard.Encoder.encode(encoded, value) });
}

pub fn publishBranch(ctx: *Ctx, inv: *const Invocation, t: *target.Place, base: []const u8, branch: []const u8, tip: []const u8) ![]const u8 {
    var c: Creation = .{ .ctx = ctx, .inv = inv, .t = t, .clone = .{ .ctx = ctx, .place = t }, .base = base };
    c.expected_tip = tip;
    const h = try c.head(branch);
    if (h.newer.len > 0) return ctx.fail("the remote backport branch has other commits", .{});
    const name = try c.publish(h);
    const full = c.published;
    if (full.len == 0) return ctx.fail("cannot verify the backport destination", .{});
    const remote = try t.client.getValue(try std.fmt.allocPrint(ctx.alloc, "/repos/{s}/branches/{s}", .{ full, try api.escape(ctx.alloc, branch) }));
    if (!eql(u8, shape.text(remote, "commit.id"), tip)) return ctx.fail("the remote backport branch changed", .{});
    return name;
}
