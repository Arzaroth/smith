const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const surface = @import("../shim/surface.zig");
const tool = &@import("../shim/gt.zig").tool;
const has = surface.contains;
const eql = std.mem.eql;

pub fn group(name: []const u8, summary: []const u8, subs: []const cli.Command) cli.Command {
    return .{ .name = name, .summary = summary, .subs = subs };
}

pub fn command(comptime path: []const u8, comptime usage: []const u8, comptime summary: []const u8) cli.Command {
    @setEvalBranchQuota(2_000_000);
    const spec = tool.grammar.surface.find(path).?;
    const answer = for (tool.answers) |a| {
        if (eql(u8, a.path, path)) break a;
    } else @compileError("missing handler for " ++ path);
    const name = if (std.mem.lastIndexOfScalar(u8, path, ' ')) |i| path[i + 1 ..] else path;
    var flags: []const cli.Flag = &.{};
    for (spec.flags) |f| {
        if (!has(answer.takes, f.long) or has(&.{ "password", "auth-password", "auth-token" }, f.long)) continue;
        flags = flags ++ &[_]cli.Flag{flag(f)};
    }
    if (has(spec.inherits, "repo") and has(answer.takes, "repo")) flags = flags ++ &[_]cli.Flag{cli.repo_flag};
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
        .min_args = spec.min,
        .max_args = spec.max orelse std.math.maxInt(usize),
        .pages = eql(u8, name, "list"),
        .run = struct {
            fn run(ctx: *Ctx, args: *const cli.Args) !u8 {
                for (spec.required) |key| if (!args.has(key)) {
                    try ctx.err.print("missing --{s}\n", .{key});
                    return error.Usage;
                };
                return answer.run(ctx, &.{
                    .native = args,
                    .command = spec,
                    .names = args.names,
                    .values = args.values,
                    .positionals = args.positionals,
                    .leads = &.{},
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
    .{ "title", "Public key title" },
    .{ "only-performed-by", "Only actions performed by this user" },
    .{ "date", "Filter activity by day (YYYY-MM-DD)" },
};
