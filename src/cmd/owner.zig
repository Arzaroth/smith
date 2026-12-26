//! Whose Actions settings, webhooks and runners a command manages: a
//! repository's, an organization's, the user's or the whole server's.
const std = @import("std");
const cli = @import("../cli.zig");
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const config = @import("../config.zig");
const repo = @import("../repo.zig");

pub const flags = [_]cli.Flag{
    .{ .long = "org", .short = 'o', .value = "name", .help = "An organization's instead of the repository's" },
    .{ .long = "user", .short = 'u', .help = "Your own instead of the repository's" },
    cli.repo_flag,
};
pub const server_flags = flags ++ [_]cli.Flag{.{ .long = "global", .help = "The whole server's, for its administrators" }};

pub const Scope = struct {
    client: api.Client,
    kind: Kind,
    /// `/repos/o/r`, `/orgs/o`, `/user` or `/admin`.
    base: []const u8,
    label: []const u8,
    /// Its settings pages.
    web: []const u8,

    pub const Kind = enum { repository, organization, account, server };

    pub fn ofRepository(ctx: *Ctx, client: api.Client, r: repo.Repo) !Scope {
        return .{
            .client = client,
            .kind = .repository,
            .base = try r.path(ctx.alloc, "", .{}),
            .label = try r.fullName(ctx.alloc),
            .web = try r.webUrl(ctx.alloc, "/settings", .{}),
        };
    }

    /// Any kind but a repository; `org` names the organization.
    pub fn of(ctx: *Ctx, client: api.Client, kind: Kind, org: []const u8) !Scope {
        const site = try client.host.webBase(ctx.alloc);
        const alloc = ctx.alloc;
        return .{
            .client = client,
            .kind = kind,
            .base = switch (kind) {
                .repository => unreachable,
                .organization => try std.fmt.allocPrint(alloc, "/orgs/{s}", .{try api.escape(alloc, org)}),
                .account => "/user",
                .server => "/admin",
            },
            .label = switch (kind) {
                .repository => unreachable,
                .organization => try std.fmt.allocPrint(alloc, "organization {s}", .{org}),
                .account => "your account",
                .server => "the instance",
            },
            .web = switch (kind) {
                .repository => unreachable,
                .organization => try std.fmt.allocPrint(alloc, "{s}/org/{s}/settings", .{ site, org }),
                .account => try std.fmt.allocPrint(alloc, "{s}/user/settings", .{site}),
                .server => try std.fmt.allocPrint(alloc, "{s}/admin", .{site}),
            },
        };
    }

    pub fn path(s: Scope, alloc: std.mem.Allocator, comptime suffix: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(alloc, "{s}" ++ suffix, .{s.base} ++ args);
    }

    pub fn page(s: Scope, alloc: std.mem.Allocator, comptime suffix: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(alloc, "{s}" ++ suffix, .{s.web} ++ args);
    }
};

pub fn resolve(ctx: *Ctx, args: *const cli.Args) !Scope {
    const org = args.get("org");
    const chosen = @as(u2, @intFromBool(org != null)) + @intFromBool(args.has("user")) + @intFromBool(args.has("global"));
    if (chosen > 1) return ctx.fail("choose one of --org and --user{s}", .{if (args.has("global")) " and --global" else ""});
    if (chosen == 0) {
        const r = try repo.resolve(ctx, args);
        return .ofRepository(ctx, try r.client(ctx), r);
    }
    const cfg = try config.load(ctx);
    const host = if (args.get("repo")) |r| try repo.hostFor(ctx, cfg, (repo.parseSpec(r) orelse return ctx.fail("expected [HOST/]OWNER/REPO, got \"{s}\"", .{r})).host) else try repo.hostFor(ctx, cfg, null);
    return .of(ctx, try api.Client.init(ctx, host), if (org != null) .organization else if (args.has("user")) .account else .server, org orelse "");
}
