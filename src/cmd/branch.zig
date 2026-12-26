const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const repo = @import("../repo.zig");
const term = @import("../term.zig");

const push_flag: cli.Flag = .{ .long = "allow-push", .value = "name", .help = "User, or team as ORG/TEAM, that may push (repeatable)" };

const protection: cli.Command = .{
    .name = "protection",
    .summary = "Manage branch protection rules.",
    .subs = &.{
        .{ .name = "list", .summary = "List the protection rules.", .flags = &.{ cli.json_flag, cli.repo_flag }, .run = ruleList },
        .{ .name = "view", .summary = "View a protection rule.", .usage = "<rule>", .min_args = 1, .max_args = 1, .flags = &.{ cli.json_flag, cli.repo_flag }, .run = ruleView },
        .{
            .name = "set",
            .summary = "Protect the branches a name or glob matches, or change their rule.",
            .usage = "<rule>",
            .min_args = 1,
            .max_args = 1,
            .flags = &.{
                .{ .long = "required-approvals", .value = "int", .help = "Approving reviews a pull request needs" },
                push_flag,
                .{ .long = "no-push", .help = "Let nobody push" },
                .{ .long = "status-check", .value = "name", .help = "Status check that must pass (repeatable)" },
                .{ .long = "no-status-check", .help = "Require no status checks" },
                cli.json_flag,
                cli.repo_flag,
            },
            .run = ruleSet,
        },
        .{ .name = "delete", .summary = "Delete a protection rule.", .usage = "<rule>", .min_args = 1, .max_args = 1, .flags = &.{ cli.yes_flag, cli.repo_flag }, .run = ruleDelete },
    },
};

pub const command: cli.Command = .{
    .name = "branch",
    .summary = "Manage a repository's branches on the server.",
    .subs = &.{
        .{ .name = "list", .pages = true, .summary = "List branches.", .flags = &.{ cli.limit_flag, cli.json_flag, cli.repo_flag }, .run = list },
        .{ .name = "view", .summary = "View a branch.", .usage = "<branch>", .min_args = 1, .max_args = 1, .flags = &.{ cli.web_flag, cli.json_flag, cli.repo_flag }, .run = view },
        .{
            .name = "create",
            .summary = "Create a branch.",
            .usage = "<branch>",
            .min_args = 1,
            .max_args = 1,
            .flags = &.{ .{ .long = "source", .short = 's', .value = "ref", .help = "Branch, tag or commit to start from (default: the default branch)" }, cli.json_flag, cli.repo_flag },
            .run = create,
        },
        .{ .name = "rename", .summary = "Rename a branch.", .usage = "<branch> <new-name>", .min_args = 2, .max_args = 2, .flags = &.{cli.repo_flag}, .run = rename },
        .{ .name = "delete", .summary = "Delete a branch.", .usage = "<branch>", .min_args = 1, .max_args = 1, .flags = &.{ cli.yes_flag, cli.repo_flag }, .run = delete },
        protection,
    },
};

const Branch = struct {
    name: []const u8,
    protected: bool = false,
    required_approvals: i64 = 0,
    user_can_push: bool = false,
    commit: ?struct { id: []const u8 = "", message: []const u8 = "", timestamp: ?[]const u8 = null } = null,
};

const Rule = struct {
    rule_name: []const u8 = "",
    required_approvals: i64 = 0,
    enable_push: bool = false,
    enable_push_whitelist: bool = false,
    push_whitelist_usernames: ?[]const []const u8 = null,
    push_whitelist_teams: ?[]const []const u8 = null,
    enable_status_check: bool = false,
    status_check_contexts: ?[]const []const u8 = null,
};

fn branchPath(ctx: *Ctx, r: repo.Repo, name: []const u8) ![]const u8 {
    return r.path(ctx.alloc, "/branches/{s}", .{try api.escape(ctx.alloc, name)});
}

fn rulePath(ctx: *Ctx, r: repo.Repo, name: []const u8) ![]const u8 {
    return r.path(ctx.alloc, "/branch_protections/{s}", .{try api.escape(ctx.alloc, name)});
}

fn subject(message: []const u8) []const u8 {
    return message[0 .. std.mem.indexOfScalar(u8, message, '\n') orelse message.len];
}

fn list(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const values = try client.listValues(try r.path(ctx.alloc, "/branches", .{}), try args.int("limit", 30), null);
    if (args.has("json")) {
        try api.printJson(ctx, values);
        return 0;
    }
    if (values.len == 0) {
        try ctx.err.print("No branches in {s}\n", .{try r.fullName(ctx.alloc)});
        return 0;
    }
    var table: term.Table = .{};
    for (try api.decodeAll(Branch, ctx, values)) |b| {
        const sha, const message, const time = if (b.commit) |c| .{ c.id, c.message, c.timestamp } else .{ "", "", null };
        try table.add(ctx.alloc, &.{
            .{ .text = b.name, .color = .bold },
            .{ .text = sha[0..@min(sha.len, 10)], .color = .dim },
            .{ .text = if (b.protected) "protected" else "", .color = .yellow },
            .{ .text = try term.fit(ctx, subject(message), 60) },
            .{ .text = try term.when(ctx, time), .color = .dim },
        });
    }
    try table.write(ctx);
    return 0;
}

fn view(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const value = try client.getValue(try branchPath(ctx, r, args.arg(0).?));
    if (args.has("web")) {
        const path = try std.mem.replaceOwned(u8, ctx.alloc, try api.escape(ctx.alloc, args.arg(0).?), "%2F", "/");
        try ctx.openBrowser(try r.webUrl(ctx.alloc, "/src/branch/{s}", .{path}));
        return 0;
    }
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const b = try api.decode(Branch, ctx, value);
    try term.paint(ctx, ctx.out, .bold, b.name);
    try ctx.out.writeByte('\n');
    if (b.commit) |c| try ctx.out.print("commit:\t{s}\nmessage:\t{s}\nupdated:\t{s}\n", .{ c.id, try term.clean(ctx.alloc, subject(c.message), false), try term.when(ctx, c.timestamp) });
    try ctx.out.print("protected:\t{s}\nyou can push:\t{s}\n", .{ if (b.protected) "yes" else "no", if (b.user_can_push) "yes" else "no" });
    if (b.protected) try ctx.out.print("required approvals:\t{d}\n", .{b.required_approvals});
    return 0;
}

fn create(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const Body = struct { new_branch_name: []const u8, old_ref_name: ?[]const u8 };
    const value = try client.sendValue(.POST, try r.path(ctx.alloc, "/branches", .{}), Body{ .new_branch_name = args.arg(0).?, .old_ref_name = args.get("source") });
    if (args.has("json")) try api.printJson(ctx, value);
    try ctx.err.print("✓ Created branch {s} in {s}\n", .{ args.arg(0).?, try r.fullName(ctx.alloc) });
    return 0;
}

fn rename(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    try client.sendNoContent(.PATCH, try branchPath(ctx, r, args.arg(0).?), .{ .name = args.arg(1).? });
    try ctx.err.print("✓ Renamed branch {s} to {s} in {s}\n", .{ args.arg(0).?, args.arg(1).?, try r.fullName(ctx.alloc) });
    return 0;
}

fn delete(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const name = args.arg(0).?;
    _ = try client.getValue(try branchPath(ctx, r, name));
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete branch {s} from {s}?", .{ name, try r.fullName(ctx.alloc) }), args.has("yes"))) return 1;
    _ = try client.call(.DELETE, try branchPath(ctx, r, name), .{});
    try ctx.err.print("✓ Deleted branch {s} from {s}\n", .{ name, try r.fullName(ctx.alloc) });
    return 0;
}

fn pushers(ctx: *Ctx, rule: Rule) ![]const u8 {
    if (!rule.enable_push) return "nobody";
    if (!rule.enable_push_whitelist) return "everyone with write access";
    const all = try std.mem.concat(ctx.alloc, []const u8, &.{ rule.push_whitelist_usernames orelse &.{}, rule.push_whitelist_teams orelse &.{} });
    return if (all.len == 0) "nobody" else std.mem.join(ctx.alloc, ", ", all);
}

fn checks(ctx: *Ctx, rule: Rule) ![]const u8 {
    const names = if (rule.enable_status_check) rule.status_check_contexts orelse &.{} else return "none";
    return if (names.len == 0) "all reported" else std.mem.join(ctx.alloc, ", ", names);
}

fn ruleList(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const value = try client.getValue(try r.path(ctx.alloc, "/branch_protections", .{}));
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const rules = try api.decode([]const Rule, ctx, value);
    if (rules.len == 0) {
        try ctx.err.print("No branch protection rules in {s}\n", .{try r.fullName(ctx.alloc)});
        return 0;
    }
    var table: term.Table = .{};
    for (rules) |rule| try table.add(ctx.alloc, &.{
        .{ .text = rule.rule_name, .color = .bold },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "{d} approvals", .{rule.required_approvals}) },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "push: {s}", .{try pushers(ctx, rule)}) },
        .{ .text = try std.fmt.allocPrint(ctx.alloc, "checks: {s}", .{try checks(ctx, rule)}), .color = .dim },
    });
    try table.write(ctx);
    return 0;
}

fn ruleView(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const value = try client.getValue(try rulePath(ctx, r, args.arg(0).?));
    if (args.has("json")) {
        try api.printJson(ctx, value);
        return 0;
    }
    const rule = try api.decode(Rule, ctx, value);
    try term.paint(ctx, ctx.out, .bold, rule.rule_name);
    try ctx.out.print("\nrequired approvals:\t{d}\nmay push:\t{s}\nstatus checks:\t{s}\n", .{ rule.required_approvals, try pushers(ctx, rule), try checks(ctx, rule) });
    return 0;
}

fn ruleSet(ctx: *Ctx, args: *const cli.Args) !u8 {
    if (args.has("allow-push") and args.has("no-push")) return ctx.fail("--allow-push cannot be combined with --no-push", .{});
    if (args.has("status-check") and args.has("no-status-check")) return ctx.fail("--status-check cannot be combined with --no-status-check", .{});
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const name = args.arg(0).?;
    var users: std.ArrayList([]const u8) = .empty;
    var teams: std.ArrayList([]const u8) = .empty;
    for (try args.all(ctx.alloc, "allow-push")) |who| {
        const slash = std.mem.indexOfScalar(u8, who, '/') orelse {
            try users.append(ctx.alloc, who);
            continue;
        };
        if (!std.ascii.eqlIgnoreCase(who[0..slash], r.owner)) return ctx.fail("team {s} is not in {s}, the repository's owner", .{ who, r.owner });
        try teams.append(ctx.alloc, who[slash + 1 ..]);
    }
    const push = args.has("allow-push") or args.has("no-push");
    const status = args.has("status-check") or args.has("no-status-check");
    const Body = struct {
        rule_name: ?[]const u8 = null,
        required_approvals: ?u32,
        enable_push: ?bool,
        enable_push_whitelist: ?bool,
        push_whitelist_usernames: ?[]const []const u8,
        push_whitelist_teams: ?[]const []const u8,
        enable_status_check: ?bool,
        status_check_contexts: ?[]const []const u8,
    };
    var body: Body = .{
        .required_approvals = if (args.has("required-approvals")) try args.int("required-approvals", 1) else null,
        .enable_push = if (push) args.has("allow-push") else null,
        .enable_push_whitelist = if (push) args.has("allow-push") else null,
        .push_whitelist_usernames = if (push) users.items else null,
        .push_whitelist_teams = if (push) teams.items else null,
        .enable_status_check = if (status) args.has("status-check") else null,
        .status_check_contexts = if (status) try args.all(ctx.alloc, "status-check") else null,
    };
    const path = try rulePath(ctx, r, name);
    const known = try client.raw(.GET, path, .{});
    if (!known.ok() and known.status != 404) return client.failStatus(.GET, path, known);
    if (!known.ok()) {
        body.rule_name = name;
        if (body.required_approvals == null) body.required_approvals = 1;
    }
    const saved = if (known.ok()) try client.sendValue(.PATCH, path, body) else try client.sendValue(.POST, try r.path(ctx.alloc, "/branch_protections", .{}), body);
    const rule = try api.decode(Rule, ctx, saved);
    const kept_users: usize = if (rule.push_whitelist_usernames) |u| u.len else 0;
    const kept_teams: usize = if (rule.push_whitelist_teams) |t| t.len else 0;
    if (args.has("json")) try api.printJson(ctx, saved);
    try ctx.err.print("✓ {s} the protection of {s} in {s}\n", .{ if (known.ok()) "Updated" else "Created", name, try r.fullName(ctx.alloc) });
    if (args.has("allow-push") and kept_users + kept_teams < users.items.len + teams.items.len) {
        return ctx.fail("only users and teams with write access can push: the rule allows {s}", .{try pushers(ctx, rule)});
    }
    return 0;
}

fn ruleDelete(ctx: *Ctx, args: *const cli.Args) !u8 {
    const r = try repo.resolve(ctx, args);
    var client = try r.client(ctx);
    const path = try rulePath(ctx, r, args.arg(0).?);
    _ = try client.getValue(path);
    if (!try ctx.confirm(try std.fmt.allocPrint(ctx.alloc, "Delete protection rule {s} from {s}?", .{ args.arg(0).?, try r.fullName(ctx.alloc) }), args.has("yes"))) return 1;
    _ = try client.call(.DELETE, path, .{});
    try ctx.err.print("✓ Deleted protection rule {s}\n", .{args.arg(0).?});
    return 0;
}
