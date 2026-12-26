const std = @import("std");
const json = std.json;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const common = @import("gt_common.zig");
const code = @import("gt_code.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = @import("surface.zig").Invocation;
const eql = std.mem.eql;
pub const refusals = [_]Tool.Refusal{};
const config = @import("../config.zig");
const settings = @import("../settings.zig");
const auth = @import("../cmd/auth.zig");
const cli = @import("../cli.zig");
const git = @import("../git.zig");
const accounts = @import("gt_accounts.zig");
const surface = @import("surface.zig");
const same = std.ascii.eqlIgnoreCase;

pub const answers = [_]Tool.Answer{
    .{ .path = "config get", .takes = &(accounts.item_flags ++ [_][]const u8{"show-source"}), .run = readConfig },
    .{ .path = "config list", .takes = &accounts.item_flags, .run = readConfig },
    .{ .path = "config path", .run = configPath },
    .{ .path = "config set", .takes = &.{"host"}, .run = setConfig },
    .{ .path = "alias set", .takes = &.{"clobber"}, .run = alias },
    .{ .path = "alias delete", .takes = &.{ "all", "yes" }, .run = alias },
    .{ .path = "alias list", .takes = &@import("output.zig").flags, .run = alias },
    .{ .path = "auth login", .takes = &.{ "host", "user", "with-token", "oauth", "client-id", "credential-store", "scopes", "yes" }, .run = login },
    .{ .path = "auth logout", .takes = &accounts.delete_flags, .run = change },
    .{ .path = "auth refresh", .takes = &accounts.login_flags, .run = change },
    .{ .path = "auth switch", .takes = &accounts.login_flags, .run = change },
    .{ .path = "auth setup-git", .takes = &.{ "host", "user", "all", "local", "keep-helpers" }, .run = setup },
};

fn chosen(ctx: *Ctx, inv: *const Invocation, cfg: config.Config) ![]const u8 {
    if (target.instance(ctx, inv)) |url| return url;
    if (cfg.defaultHost(ctx)) |h| return h.webBase(ctx.alloc);
    try ctx.err.writeAll("select an instance with --host\n");
    return error.AuthRequired;
}

fn login(ctx: *Ctx, inv: *const Invocation) !u8 {
    const token = inv.on("with-token");
    const web = inv.on("oauth") or inv.given("scopes") or inv.given("client-id");
    if ((web and token) or (!web and !token and !ctx.interactive())) return common.usage(ctx, "choose --with-token or --oauth", .{});
    const backend = try common.choice(ctx, inv, "credential-store", &.{ "keyring", "file" });
    const strict = eql(u8, backend, "keyring");
    const cfg = try config.load(ctx);
    const raw = try accounts.required(ctx, target.instance(ctx, inv) orelse cfg.defaultName(ctx), "--host", "Host");
    const h = try target.account(ctx, cfg, raw, null) orelse try target.parseInstance(ctx, raw);
    if (!target.segment(h.name) or std.mem.indexOfScalar(u8, h.name, '@') != null) return common.usage(ctx, "invalid instance", .{});
    if (strict and @import("../keyring.zig").backend(ctx) == .none) return ctx.fail("no keyring available, choose --credential-store file to use smith's protected login file", .{});
    var args = cli.Args{ .positionals = &.{}, .names = &.{ "hostname", "scheme", "skip-ssh-key", "git-protocol" }, .values = &.{ h.name, h.scheme, "true", if (cfg.find(h.name) != null) @tagName(h.git_protocol) else @tagName((try settings.load(ctx)).git_protocol orelse .https) }, .err = ctx.err };
    if (web or token) args = try args.with(ctx.alloc, if (web) "web" else "with-token", "true");
    if (!strict) args = try args.with(ctx.alloc, "insecure-storage", "true");
    if (try code.notBlank(ctx, inv, "client-id")) |v| args = try args.with(ctx.alloc, "client-id", v);
    const scopes = try code.separated(ctx, inv, "scopes");
    if (inv.given("scopes") and scopes.len == 0) return common.usage(ctx, "expected OAuth scopes", .{});
    return auth.signIn(ctx, &args, .{ .user = inv.get("user") orelse ctx.getenv("GITEA_CLI_USER"), .confirm_replace = !inv.on("yes"), .require_keyring = strict, .scopes = if (scopes.len > 0) try std.mem.join(ctx.alloc, " ", scopes) else null });
}

fn change(ctx: *Ctx, inv: *const Invocation) !u8 {
    if (inv.arg(0)) |a| if (inv.get("user")) |b| if (!same(a, b)) return common.usage(ctx, "conflicting account names", .{});
    const user = inv.arg(0) orelse inv.get("user") orelse ctx.getenv("GITEA_CLI_USER");
    const cfg = try config.load(ctx);
    const raw = try chosen(ctx, inv, cfg);
    const h = try target.account(ctx, cfg, raw, user) orelse return common.usage(ctx, "no matching account on {s}", .{raw});
    if (eql(u8, inv.path(), "auth refresh")) {
        const ready = try config.withSecrets(ctx, h);
        if (ready.oauth_client_id == null or ready.refresh_token == null) return common.usage(ctx, "only OAuth accounts with a refresh token can be renewed", .{});
        _ = try @import("../oauth.zig").renew(ctx, ready, true);
        return 0;
    }
    if (eql(u8, inv.path(), "auth logout")) {
        const login_name = h.user orelse return common.usage(ctx, "the account has no user name", .{});
        try common.confirm(ctx, inv, "Log out {s} from {s}?", .{ login_name, h.name });
        return auth.logout(ctx, &.{ .positionals = &.{}, .names = &.{ "hostname", "user" }, .values = &.{ h.name, login_name }, .err = ctx.err });
    }
    var selected = user;
    if (selected == null) {
        var other: ?[]const u8 = null;
        for (cfg.hosts) |a| {
            if (!same(h.name, a.name) or a.active) continue;
            if (other != null) return common.usage(ctx, "select an account with --user", .{});
            other = a.user;
        }
        selected = other orelse return common.usage(ctx, "no other account on {s}", .{h.name});
    }
    const lock = try config.lockHosts(ctx);
    defer lock.close(ctx.io);
    var latest = try config.load(ctx);
    if (!try latest.activate(ctx.alloc, h.name, selected.?)) return common.usage(ctx, "account no longer exists", .{});
    try config.save(ctx, latest);
    return 0;
}

fn setup(ctx: *Ctx, inv: *const Invocation) !u8 {
    const all = inv.on("all");
    if (all and (inv.given("host") or inv.given("user"))) return common.usage(ctx, "--all conflicts with --host and --user", .{});
    if (inv.on("local") and try git.capture(ctx, &.{ "rev-parse", "--git-dir" }) == null) return common.usage(ctx, "--local requires a clone", .{});
    const cfg = try config.load(ctx);
    const user = inv.get("user");
    const only = if (all) null else try target.account(ctx, cfg, try chosen(ctx, inv, cfg), user) orelse return common.usage(ctx, "no matching stored account", .{});
    if (cfg.hosts.len == 0) return error.AuthRequired;
    const helper = try auth.helperCommand(ctx);
    const scope: []const u8 = if (inv.on("local")) "--local" else "--global";
    for (cfg.hosts) |h| {
        if (only) |one| {
            if (!same(h.name, one.name) or !same(h.user orelse "", one.user orelse "")) continue;
        } else if (!h.active) continue;
        const key = try auth.helperKey(ctx, h);
        if (!inv.on("keep-helpers")) try git.run(ctx, &.{ "config", scope, "--replace-all", key, "" });
        const existing = try git.capture(ctx, &.{ "config", scope, "--get-all", key }) orelse "";
        var lines = std.mem.splitScalar(u8, existing, '\n');
        while (lines.next()) |line| {
            if (eql(u8, line, helper)) break;
        } else try git.run(ctx, &.{ "config", scope, "--add", key, helper });
        if (user) |u| try git.run(ctx, &.{ "config", scope, "--replace-all", try std.fmt.allocPrint(ctx.alloc, "credential.{s}.username", .{try h.webBase(ctx.alloc)}), u });
    }
    return 0;
}

fn lookup(list: []const settings.Alias, name: []const u8) ?usize {
    for (list, 0..) |a, i| if (eql(u8, a.name, name)) return i;
    return null;
}

fn known(name: []const u8) bool {
    return @import("gt.zig").tool.grammar.surface.child("", name) != null;
}

fn validate(ctx: *Ctx, list: []const settings.Alias, name: []const u8) !void {
    var current = name;
    for (0..16) |_| {
        if (known(current)) return;
        const i = lookup(list, current) orelse return common.usage(ctx, "unknown alias target {s}", .{current});
        const words = settings.split(ctx.alloc, list[i].expansion) catch return common.usage(ctx, "invalid quoting in alias {s}", .{current});
        if (words.len == 0 or std.mem.startsWith(u8, words[0], "!")) return common.usage(ctx, "expected a gt command", .{});
        for (words) |word| if (surface.contains(&.{ "|", "||", "&", "&&", ";", "<", ">", ">>", "2>" }, word)) return common.usage(ctx, "shell operators are unavailable in gt aliases", .{});
        current = words[0];
    }
    if (!known(current)) return common.usage(ctx, "alias cycle or excessive nesting", .{});
}

pub fn expand(ctx: *Ctx, argv: []const []const u8) ![]const []const u8 {
    const s = try settings.loadLenient(ctx);
    if (ctx.getenv("GITEA_CLI_EDITOR") orelse s.editor) |editor| ctx.editor = editor;
    if (s.browser) |browser| ctx.browser = browser;
    if (ctx.getenv("GITEA_CLI_PAGER") orelse s.pager) |pager| ctx.pager = pager;
    if (s.prompt == .disabled) ctx.prompts = false;
    if (ctx.getenv("GITEA_CLI_COLOR") orelse s.gt_color) |color| {
        if (eql(u8, color, "always")) ctx.color = true else if (eql(u8, color, "never")) ctx.color = false;
    }
    if (argv.len == 0 or known(argv[0]) or lookup(s.gt_aliases, argv[0]) == null) return argv;
    try validate(ctx, s.gt_aliases, argv[0]);
    var args = argv;
    for (0..16) |_| {
        if (known(args[0])) return args;
        const i = lookup(s.gt_aliases, args[0]) orelse return common.usage(ctx, "unknown alias", .{});
        args = settings.expand(ctx.alloc, s.gt_aliases[i].expansion, args[1..]) catch return common.usage(ctx, "missing argument for alias {s}", .{args[0]});
    }
    return args;
}

fn earlier(_: void, a: settings.Alias, b: settings.Alias) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn alias(ctx: *Ctx, inv: *const Invocation) !u8 {
    var prefs = try settings.load(ctx);
    var list: std.ArrayList(settings.Alias) = .empty;
    try list.appendSlice(ctx.alloc, prefs.gt_aliases);
    if (eql(u8, inv.path(), "alias list")) {
        std.mem.sort(settings.Alias, list.items, {}, earlier);
        var obj: json.ObjectMap = .empty;
        for (list.items) |a| try obj.put(ctx.alloc, a.name, shapes.string(a.expansion));
        var c = inv.command.?.*;
        c.json = obj.keys();
        var copy = inv.*;
        copy.command = &c;
        if (try @import("output.zig").wanted(ctx, &copy)) |o| try o.write(ctx, &.{obj}, true) else for (list.items) |a| try ctx.out.print("{s}\t{s}\n", .{ a.name, a.expansion });
        return 0;
    }
    if (eql(u8, inv.path(), "alias set")) {
        const name = inv.arg(0).?;
        if (name.len == 0 or !std.ascii.isAlphabetic(name[0]) or known(name)) return common.usage(ctx, "invalid or reserved alias name", .{});
        for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return common.usage(ctx, "invalid alias name", .{});
        const raw = inv.arg(1).?;
        const value = if (eql(u8, raw, "-")) std.mem.trim(u8, try ctx.readStdin(), " \r\n\t") else raw;
        if (lookup(list.items, name)) |i| {
            if (!inv.on("clobber")) return common.usage(ctx, "alias already exists, pass --clobber", .{});
            list.items[i].expansion = value;
        } else try list.append(ctx.alloc, .{ .name = name, .expansion = value });
        try validate(ctx, list.items, name);
    } else {
        if (inv.on("all") == (inv.positionals.len != 0)) return common.usage(ctx, "specify names or --all", .{});
        if (inv.on("all")) {
            if (list.items.len != 0) try common.confirm(ctx, inv, "Delete all gt aliases?", .{});
            list.clearRetainingCapacity();
        } else for (inv.positionals) |name| {
            const i = lookup(list.items, name) orelse return common.usage(ctx, "unknown alias {s}", .{name});
            _ = list.orderedRemove(i);
        }
    }
    prefs.gt_aliases = list.items;
    try settings.save(ctx, prefs);
    return 0;
}

fn configPath(ctx: *Ctx, _: *const Invocation) !u8 {
    try ctx.out.print("{s}\n{s}\n", .{ try settings.path(ctx), try std.fs.path.join(ctx.alloc, &.{ try config.dir(ctx), "hosts.zon" }) });
    return 0;
}

const Value = struct {
    value: json.Value,
    source: []const u8,
    fn str(s: []const u8, from: []const u8) Value {
        return .{ .value = shapes.string(s), .source = from };
    }
    fn pref(v: ?[]const u8, default: []const u8) Value {
        return if (v) |s| str(s, "config.zon") else str(default, "default");
    }
    fn env(ctx: *Ctx, key: []const u8, fallback: Value) Value {
        return if (ctx.getenv(key)) |v| str(v, key) else fallback;
    }
};
const Key = enum { browser, client_cert, client_key, color, default_host, editor, extension_hosts, extension_owners, extensions, git_protocol, headers, http_timeout, hyperlinks, insecure, markdown, oauth_client_id, pager, prompt, remote, ssh_agent, ssh_certificate_principal, ssh_host, ssh_key, ssh_key_fingerprint, update_notifier, user, version };

fn settingValue(ctx: *Ctx, inv: *const Invocation, s: settings.Settings, host: ?config.Host, base: ?[]const u8, key: Key) !?Value {
    const source = "hosts.zon";
    const v: Value = switch (key) {
        .browser => if (s.browser != null) Value.pref(s.browser, "") else Value.env(ctx, "BROWSER", Value.str("", "default")),
        .editor => Value.env(ctx, "GITEA_CLI_EDITOR", if (s.editor != null) Value.pref(s.editor, "") else Value.env(ctx, "VISUAL", Value.env(ctx, "EDITOR", Value.str("", "default")))),
        .pager => Value.env(ctx, "GITEA_CLI_PAGER", if (s.pager != null) Value.pref(s.pager, "") else Value.env(ctx, "PAGER", Value.str("", "default"))),
        .prompt => Value.pref(if (s.prompt) |p| @tagName(p) else null, "enabled"),
        .color => Value.env(ctx, "GITEA_CLI_COLOR", Value.pref(s.gt_color, "auto")),
        .remote => Value.pref(s.gt_remote, ""),
        .version => Value.str("1", "default"),
        .default_host => Value.str(base orelse return null, if (inv.given("host")) "--host" else if (ctx.getenv("GITEA_CLI_HOST") != null) "GITEA_CLI_HOST" else if (ctx.getenv("GITEA_INSTANCE_URL") != null) "GITEA_INSTANCE_URL" else source),
        .git_protocol => if (host) |h| Value.str(@tagName(h.git_protocol), source) else Value.pref(if (s.git_protocol) |p| @tagName(p) else null, "https"),
        .user => Value.str((host orelse return null).user orelse return null, source),
        .ssh_host => Value.str((host orelse return null).ssh_host orelse return null, source),
        .oauth_client_id => Value.str((host orelse return null).oauth_client_id orelse "", source),
        .extensions, .update_notifier => Value.str("disabled", "smith"),
        .extension_hosts, .extension_owners => .{ .value = .{ .array = .init(ctx.alloc) }, .source = "smith" },
        .markdown => Value.str("raw", "smith"),
        .hyperlinks => Value.str("never", "smith"),
        .insecure => if (host != null) .{ .value = .{ .bool = false }, .source = "smith" } else return null,
        .headers => if (host != null) .{ .value = .{ .object = .empty }, .source = "smith" } else return null,
        else => return null,
    };
    return v;
}

fn readConfig(ctx: *Ctx, inv: *const Invocation) !u8 {
    const s = try settings.load(ctx);
    const cfg = try config.load(ctx);
    const requested = target.instance(ctx, inv);
    const active = if (requested) |url| try target.account(ctx, cfg, url, inv.get("user")) else cfg.defaultHost(ctx);
    if (inv.given("user") and (!inv.given("host") or active == null)) return common.usage(ctx, "select an account with --host and --user", .{});
    const base = if (active) |h| try h.webBase(ctx.alloc) else if (requested) |url| try (try target.parseInstance(ctx, url)).webBase(ctx.alloc) else null;
    const one = if (inv.arg(0)) |raw| std.meta.stringToEnum(Key, raw) orelse return common.usage(ctx, "unknown setting {s}", .{raw}) else null;
    const out = try @import("output.zig").wanted(ctx, inv);
    if (one) |key| if (out) |o| if (inv.given("json") or inv.given("csv")) for (o.fields) |f| if (!eql(u8, @tagName(key), f)) return common.usage(ctx, "output field differs from requested setting", .{});
    var obj: json.ObjectMap = .empty;
    for (inv.command.?.json) |name| {
        const key = std.meta.stringToEnum(Key, name) orelse continue;
        if (one != null and key != one.?) continue;
        const got = try settingValue(ctx, inv, s, active, base, key) orelse {
            if (one != null) return 1;
            continue;
        };
        if (out == null) {
            if (one == null) try ctx.out.print("{s}\t", .{name});
            try ctx.out.writeAll(try common.plain(ctx.alloc, got.value));
            if (inv.on("show-source")) try ctx.out.print("\t{s}", .{got.source});
            try ctx.out.writeByte('\n');
        } else if (inv.on("show-source")) {
            var pair: json.ObjectMap = .empty;
            try pair.put(ctx.alloc, "source", shapes.string(got.source));
            try pair.put(ctx.alloc, "value", got.value);
            try obj.put(ctx.alloc, name, .{ .object = pair });
        } else try obj.put(ctx.alloc, name, got.value);
    }
    if (out) |o| {
        var selected = o;
        if (!inv.given("json") and !inv.given("csv")) selected.fields = obj.keys();
        try selected.write(ctx, &.{obj}, true);
    }
    return 0;
}

fn setConfig(ctx: *Ctx, inv: *const Invocation) !u8 {
    const key = std.meta.stringToEnum(Key, inv.arg(0).?) orelse return common.usage(ctx, "unknown setting", .{});
    const v = inv.arg(1).?;
    const per = inv.get("host");
    if (per != null and key != .git_protocol and key != .ssh_host) return common.usage(ctx, "this preference is global", .{});
    const lock = try config.lockHosts(ctx);
    defer lock.close(ctx.io);
    if (key == .default_host or per != null) {
        var cfg = try config.load(ctx);
        const which = per orelse v;
        if (key == .default_host and v.len == 0) cfg.default_host = null else {
            const h = try target.account(ctx, cfg, which, null) orelse return common.usage(ctx, "select a configured instance", .{});
            if (key == .default_host) cfg.default_host = h.name else {
                const hosts = try ctx.alloc.dupe(config.Host, cfg.hosts);
                for (hosts) |*account| {
                    if (!same(account.name, h.name)) continue;
                    switch (key) {
                        .git_protocol => account.git_protocol = std.meta.stringToEnum(config.Protocol, v) orelse return common.usage(ctx, "expected ssh or https", .{}),
                        .ssh_host => {
                            if (v.len > 0 and (!target.segment(v) or std.mem.indexOfScalar(u8, v, '@') != null)) return common.usage(ctx, "invalid SSH host", .{});
                            account.ssh_host = if (v.len > 0) v else null;
                        },
                        else => unreachable,
                    }
                }
                cfg.hosts = hosts;
            }
        }
        try config.save(ctx, cfg);
        return 0;
    }
    var s = try settings.load(ctx);
    const optional = if (v.len > 0) v else null;
    switch (key) {
        .editor => s.editor = optional,
        .browser => s.browser = optional,
        .pager => s.pager = optional,
        .prompt => s.prompt = std.meta.stringToEnum(settings.Prompt, v) orelse return common.usage(ctx, "expected enabled or disabled", .{}),
        .git_protocol => s.git_protocol = std.meta.stringToEnum(config.Protocol, v) orelse return common.usage(ctx, "expected ssh or https", .{}),
        .color => s.gt_color = if (surface.contains(&.{ "auto", "always", "never" }, v)) v else return common.usage(ctx, "invalid color setting", .{}),
        .remote => s.gt_remote = if (optional) |r| try @import("gt_repo_git.zig").remoteName(ctx, r) else null,
        else => return common.usage(ctx, "smith cannot set {s}", .{@tagName(key)}),
    }
    try settings.save(ctx, s);
    return 0;
}
