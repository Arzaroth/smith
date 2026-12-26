const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const surface = @import("../shim/surface.zig");
const has = surface.contains;
const eql = std.mem.eql;

pub fn group(name: []const u8, summary: []const u8, subs: []const cli.Command) cli.Command {
    return .{ .name = name, .summary = summary, .subs = subs };
}

pub fn command(comptime path: []const u8, comptime usage: []const u8, comptime summary: []const u8) cli.Command {
    return bind(.gt, path, usage, summary);
}

pub fn forgejo(comptime path: []const u8, comptime usage: []const u8, comptime summary: []const u8) cli.Command {
    return bind(.fj, path, usage, summary);
}

pub fn orgLabel(comptime path: []const u8, comptime usage: []const u8, comptime summary: []const u8) cli.Command {
    return bind(.org_label, path, usage, summary);
}

fn bind(comptime source: enum { gt, fj, org_label }, comptime path: []const u8, comptime usage: []const u8, comptime summary: []const u8) cli.Command {
    const tool = if (source == .fj) &@import("../shim/fj.zig").tool else &@import("../shim/gt.zig").tool;
    const label = source == .org_label;
    const commits = eql(u8, path, "pr view commits");
    @setEvalBranchQuota(2_000_000);
    const spec = tool.grammar.surface.find(path).?;
    const answer = for (tool.answers) |a| {
        if (eql(u8, a.path, path)) break a;
    } else @compileError("missing handler for " ++ path);
    const name = if (std.mem.lastIndexOfScalar(u8, path, ' ')) |i| path[i + 1 ..] else path;
    var flags: []const cli.Flag = &.{};
    for (spec.flags) |f| {
        if (source == .fj and has(&.{ "remote", "repo" }, f.long)) continue;
        if (label and eql(u8, f.long, "org")) continue;
        if (!has(answer.takes, f.long) or has(&.{ "password", "auth-password", "auth-token" }, f.long)) continue;
        const native_flag: cli.Flag = if (eql(u8, path, "project create") and eql(u8, f.long, "template"))
            .{ .long = "board-template", .value = "value", .help = "Initial columns: none, basic_kanban or bug_triage" }
        else if (eql(u8, path, "project create") and eql(u8, f.long, "force"))
            .{ .long = "force", .explicit_false = true, .help = "Update an existing project of the same name" }
        else
            flag(f);
        flags = flags ++ &[_]cli.Flag{native_flag};
    }
    const repo_arg = source == .fj and !std.mem.startsWith(u8, path, "org ");
    if (repo_arg or (!label and has(spec.inherits, "repo") and has(answer.takes, "repo"))) flags = flags ++ &[_]cli.Flag{cli.repo_flag};
    if (has(spec.inherits, "yes") and has(answer.takes, "yes")) {
        var yes = cli.yes_flag;
        yes.explicit_false = true;
        flags = flags ++ &[_]cli.Flag{yes};
    }
    if (spec.json.len > 0 and has(answer.takes, "json")) flags = flags ++ &[_]cli.Flag{.{ .long = "json", .help = "Print all result fields as JSON" }};
    return .{
        .name = name,
        .usage = usage,
        .summary = summary,
        .flags = flags,
        .min_args = @as(usize, spec.min) + @intFromBool(label),
        .max_args = if (commits) 1 else if (spec.max) |max| @as(usize, max) + @intFromBool(label) else std.math.maxInt(usize),
        .pages = eql(u8, name, "list"),
        .run = struct {
            fn run(ctx: *Ctx, args: *const cli.Args) !u8 {
                for (spec.required) |key| if (!args.has(key)) {
                    try ctx.err.print("missing --{s}\n", .{key});
                    return error.Usage;
                };
                if (repo_arg and eql(u8, args.get("list") orelse "", "true") and args.has("repo")) return ctx.fail("--list conflicts with --repo", .{});
                const bound = if (label) try args.with(ctx.alloc, "org", args.positionals[0]) else args.*;
                return answer.run(ctx, &.{
                    .native = args,
                    .command = spec,
                    .names = bound.names,
                    .values = bound.values,
                    .positionals = if (label) args.positionals[1..] else args.positionals,
                    .leads = if (commits) args.positionals else &.{},
                    .gitflags = &.{},
                    .help = false,
                });
            }
        }.run,
    };
}

pub fn renamed(comptime name: []const u8, comptime c: cli.Command) cli.Command {
    var copy = c;
    copy.name = name;
    return copy;
}

fn flag(comptime f: surface.Flag) cli.Flag {
    if (eql(u8, f.long, "limit")) return cli.limit_flag;
    if (eql(u8, f.long, "ssh")) return .{ .long = "ssh", .explicit_false = true, .help = "Clone over SSH (--ssh=false for HTTPS)" };
    if (f.kind == .optional) @compileError("optional argument on " ++ f.long);
    return .{
        .long = f.long,
        .value = if (f.kind == .none) null else "value",
        .explicit_false = f.kind == .none,
        .help = for (help) |h| {
            if (eql(u8, h[0], f.long)) break h[1];
        } else @compileError("missing help for " ++ f.long),
    };
}

const help = [_][2][]const u8{
    .{ "page", "Page to fetch, starting at 1" },
    .{ "query", "Search for matching names or addresses" },
    .{ "name", "New name" },
    .{ "description", "Description to display" },
    .{ "full-name", "Display name" },
    .{ "location", "Location on the profile" },
    .{ "website", "Website on the profile" },
    .{ "visibility", "Visibility of the account" },
    .{ "repo-admins-can-change-team-access", "Let repository administrators manage team access" },
    .{ "public", "Show only public memberships" },
    .{ "all-repositories", "Give the team access to every repository" },
    .{ "can-create-repo", "Allow the team to create repositories" },
    .{ "permission", "Team access level" },
    .{ "unit", "Permission for one unit, such as repo.code=read (repeatable)" },
    .{ "unit-replace", "Replace the existing unit permissions" },
    .{ "force", "Allow an operation on a protected resource" },
    .{ "owner", "Owner of the new resource" },
    .{ "admin", "Grant site administrator rights" },
    .{ "email", "Account email address" },
    .{ "username", "Login name" },
    .{ "password-file", "Read the password from a file or - for stdin" },
    .{ "must-change-password", "Require a password change at next login" },
    .{ "prohibit-login", "Block login to the account" },
    .{ "restricted", "Restrict access to explicitly granted repositories" },
    .{ "active", "Activate the account" },
    .{ "allow-create-organization", "Let this account create organizations" },
    .{ "allow-git-hook", "Let this account manage Git hooks" },
    .{ "allow-import-local", "Let this account import local repositories" },
    .{ "max-repo-creation", "Maximum repositories the account can create" },
    .{ "purge", "Remove the account's data as well" },
    .{ "title", "Title to use" },
    .{ "account", "Use personal project boards" },
    .{ "card-type", "Card display: text_only or images_and_text" },
    .{ "only-performed-by", "Only actions performed by this user" },
    .{ "date", "Filter activity by day (YYYY-MM-DD)" },
    .{ "allow-write", "Grant write access" },
    .{ "team", "Team to receive access (repeatable)" },
    .{ "auth-user", "Source login" },
    .{ "auth-password-file", "Read the source password from a file or - for stdin" },
    .{ "auth-token-file", "Read the source access token from a file or - for stdin" },
    .{ "issues", "Import issues" },
    .{ "labels", "Import labels" },
    .{ "lfs", "Import Git LFS objects" },
    .{ "lfs-endpoint", "URL of the source LFS endpoint" },
    .{ "milestones", "Import milestones" },
    .{ "mirror", "Keep the repository synchronized with its source" },
    .{ "mirror-interval", "Interval between updates" },
    .{ "private", "Create a private repository" },
    .{ "pull-requests", "Import pull requests" },
    .{ "releases", "Import releases" },
    .{ "server-path", "Absolute repository path on the server" },
    .{ "service", "Source forge type" },
    .{ "timeout", "Stop waiting after this duration" },
    .{ "wiki", "Import the wiki" },
    .{ "org", "Organization to work with" },
    .{ "output", "File to write" },
    .{ "by-name", "Select by title even when it is a number" },
    .{ "kind", "Kind of item to list" },
    .{ "state", "State to include" },
    .{ "ref", "Git reference to read" },
    .{ "web", "Open the page in a browser" },
    .{ "yaml", "Print the workflow definition" },
    .{ "this-repo", "Restrict to the current repository" },
    .{ "all", "Apply to every matching notification" },
    .{ "status", "Status to include" },
    .{ "since", "Only changes since this time" },
    .{ "until", "Only changes before this time" },
    .{ "type", "Type of notification" },
    .{ "interval", "Delay between checks" },
    .{ "ignore-sha", "Allow a changed branch tip" },
    .{ "branch", "Local branch for the backport" },
    .{ "continue", "Continue a backport after resolving conflicts" },
    .{ "keep", "Keep the temporary branch" },
    .{ "milestone", "Milestone for the new pull request" },
    .{ "to", "Target branch" },
    .{ "reviewer", "User or team to review (repeatable)" },
    .{ "review", "Review ID to inspect" },
    .{ "approve", "Approve the changes" },
    .{ "body", "Message text" },
    .{ "body-file", "Read the message from a file or - for stdin" },
    .{ "comment", "Submit a comment without a verdict" },
    .{ "comments-file", "Read inline comments from a JSON file" },
    .{ "commit", "Commit to review" },
    .{ "editor", "Open the configured editor" },
    .{ "pending", "Save the review for later submission" },
    .{ "request-changes", "Ask for changes" },
    .{ "color", "Color selection" },
    .{ "exclude", "Exclude matching paths" },
    .{ "path", "File or directory path" },
    .{ "name-only", "Only show filenames" },
    .{ "name-status", "Include the change type for each file" },
    .{ "patch", "Show the mail patch" },
    .{ "stat", "Show a summary of changed lines" },
    .{ "allow-team", "Team allowed to create matching tags" },
    .{ "allow-user", "User allowed to create matching tags" },
    .{ "set", "Set membership visibility to public or private" },
    .{ "list", "List all matching repositories" },
    .{ "oneline", "Show one line per commit" },
    .{ "identity-file", "Private key file for SSH" },
    .{ "archived", "Archive the label" },
    .{ "exclusive", "Limit issues to one label from this scope" },
    .{ "by-name", "Treat the argument as a label name" },
    .{ "order", "Sort direction (asc or desc)" },
    .{ "search", "Filter by label name" },
    .{ "sort", "Sort by name or creation date" },
};
