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
    .{ .path = "browse", .takes = &(common.repo_flags ++ accounts.login_flags ++ [_][]const u8{ "actions", "blame", "branch", "commit", "no-browser", "projects", "releases", "settings", "wiki" }), .run = browse },
    .{ .path = "doctor", .takes = &common.write_flags, .run = doctor },
    .{ .path = "completion bash", .takes = &.{"no-descriptions"}, .run = complete },
    .{ .path = "completion zsh", .takes = &.{"no-descriptions"}, .run = complete },
    .{ .path = "completion powershell", .takes = &.{"no-descriptions"}, .run = complete },
    .{ .path = "completion fish", .takes = &.{"no-descriptions"}, .run = complete },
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
    const user = inv.arg(0) orelse inv.get("user") orelse if (inv.native == null) ctx.getenv("GITEA_CLI_USER") else null;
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
        try common.confirm(ctx, inv, "Log out {s} from {s}?", .{ h.user orelse "the unnamed account", h.name });
        return auth.logoutConfirmed(ctx, h);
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
    var loaded = try settings.loadWithSource(ctx);
    const prefs = &loaded.prefs;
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
    try settings.save(ctx, loaded);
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
    fn pref(source: []const u8, v: ?[]const u8, default: []const u8) Value {
        return if (v) |s| str(s, source) else str(default, "default");
    }
    fn env(ctx: *Ctx, key: []const u8, fallback: Value) Value {
        return if (ctx.getenv(key)) |v| str(v, key) else fallback;
    }
};
const Key = enum { browser, client_cert, client_key, color, default_host, editor, extension_hosts, extension_owners, extensions, git_protocol, headers, http_timeout, hyperlinks, insecure, markdown, oauth_client_id, pager, prompt, remote, ssh_agent, ssh_certificate_principal, ssh_host, ssh_key, ssh_key_fingerprint, update_notifier, user, version };

fn settingValue(ctx: *Ctx, inv: *const Invocation, loaded: settings.Loaded, host: ?config.Host, base: ?[]const u8, key: Key) !?Value {
    const s = loaded.prefs;
    const source = "hosts.zon";
    const v: Value = switch (key) {
        .browser => if (s.browser != null) Value.pref(loaded.source, s.browser, "") else Value.env(ctx, "BROWSER", Value.str("", "default")),
        .editor => Value.env(ctx, "GITEA_CLI_EDITOR", if (s.editor != null) Value.pref(loaded.source, s.editor, "") else Value.env(ctx, "VISUAL", Value.env(ctx, "EDITOR", Value.str("", "default")))),
        .pager => Value.env(ctx, "GITEA_CLI_PAGER", if (s.pager != null) Value.pref(loaded.source, s.pager, "") else Value.env(ctx, "PAGER", Value.str("", "default"))),
        .prompt => Value.pref(loaded.source, if (s.prompt) |p| @tagName(p) else null, "enabled"),
        .color => Value.env(ctx, "GITEA_CLI_COLOR", Value.pref(loaded.source, s.gt_color, "auto")),
        .remote => Value.pref(loaded.source, s.gt_remote, ""),
        .version => Value.str("1", "default"),
        .default_host => Value.str(base orelse return null, if (inv.given("host")) "--host" else if (ctx.getenv("GITEA_CLI_HOST") != null) "GITEA_CLI_HOST" else if (ctx.getenv("GITEA_INSTANCE_URL") != null) "GITEA_INSTANCE_URL" else source),
        .git_protocol => if (ctx.getenv("GITEA_TOKEN") != null and target.environmentInstance(ctx) != null) Value.pref(loaded.source, if (s.git_protocol) |p| @tagName(p) else null, "https") else if (host) |h| Value.str(@tagName(h.git_protocol), source) else Value.pref(loaded.source, if (s.git_protocol) |p| @tagName(p) else null, "https"),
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
    const loaded = try settings.loadWithSource(ctx);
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
        const got = try settingValue(ctx, inv, loaded, active, base, key) orelse {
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
    if (key == .default_host or per != null) {
        const lock = try config.lockHosts(ctx);
        defer lock.close(ctx.io);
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
    var loaded = try settings.loadWithSource(ctx);
    const s = &loaded.prefs;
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
    try settings.save(ctx, loaded);
    return 0;
}

fn complete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const completion = @import("completion.zig");
    const shell = std.meta.stringToEnum(completion.Shell, inv.path()["completion ".len..]).?;
    const grammar = @import("gt.zig").tool.grammar;
    var full = grammar.surface.*;
    const commands = try ctx.alloc.dupe(surface.Command, full.commands);
    for (commands) |*c| {
        var flags: std.ArrayList(surface.Flag) = .empty;
        try flags.appendSlice(ctx.alloc, c.flags);
        for (grammar.globals) |f| if (surface.contains(c.inherits, f.long) or surface.contains(grammar.everywhere, f.long)) try flags.append(ctx.alloc, f);
        c.flags = flags.items;
    }
    full.commands = commands;
    try completion.write(ctx.out, "gt", &full, shell);
    return 0;
}

fn digits(s: []const u8) bool {
    return s.len > 0 and std.mem.indexOfNone(u8, s, "0123456789") == null;
}
fn sha(s: []const u8) bool {
    return s.len >= 7 and s.len <= 64 and std.mem.indexOfNone(u8, s, "0123456789abcdef") == null;
}

fn browse(ctx: *Ctx, inv: *const Invocation) !u8 {
    const a = ctx.alloc;
    var page: ?[]const u8 = null;
    for ([_][]const u8{ "actions", "projects", "releases", "settings", "wiki" }) |name| if (inv.on(name)) {
        if (page != null) return common.usage(ctx, "select one repository page", .{});
        page = name;
    };
    var path = inv.arg(0) orelse "";
    const branch = try code.notBlank(ctx, inv, "branch");
    if (branch) |b| try code.requireRefs(ctx, "branch", &.{b});
    var commit = if (inv.bare("commit")) @as(?[]const u8, "HEAD") else try code.notBlank(ctx, inv, "commit");
    if (inv.bare("commit") and sha(path)) {
        commit = path;
        path = "";
    }
    const blame = inv.on("blame");
    const number = digits(if (std.mem.startsWith(u8, path, "#")) path[1..] else path);
    if ((page != null and (path.len > 0 or branch != null or commit != null or blame)) or (branch != null and commit != null) or ((branch != null or commit != null or blame) and (number or sha(path)))) return common.usage(ctx, "conflicting browse destinations", .{});
    var t = try target.repository(ctx, inv, null);
    const c = @import("gt_pull_git.zig"){ .ctx = ctx, .place = &t };
    var link: std.ArrayList(u8) = .empty;
    try link.appendSlice(a, try t.repo.webUrl(a, "", .{}));
    if (page) |s| try link.print(a, "/{s}", .{s}) else if (number) {
        const n = try accounts.number(ctx, path);
        const item = try t.client.getValue(try t.repo.path(a, "/issues/{d}", .{n}));
        try link.print(a, "/{s}/{d}", .{ if (shape.at(item, "pull_request") == .object) "pulls" else "issues", n });
    } else if (sha(path)) try link.print(a, "/commit/{s}", .{path}) else {
        var anchor: []const u8 = "";
        if (std.mem.lastIndexOfScalar(u8, path, ':')) |i| {
            const lines = path[i + 1 ..];
            const dash = std.mem.indexOfScalar(u8, lines, '-');
            if (i > 0 and digits(lines[0 .. dash orelse lines.len]) and (dash == null or digits(lines[dash.? + 1 ..]))) {
                anchor = try std.mem.concat(a, u8, &.{ if (blame) "#L" else "?display=source#L", try std.mem.replaceOwned(u8, a, lines, "-", "-L") });
                path = path[0..i];
            }
        }
        var segments: std.ArrayList([]const u8) = .empty;
        if (path.len > 0 and path[0] != '/' and try c.baseRemote(inv) != null) {
            const prefix = try git.capture(ctx, &.{ "rev-parse", "--show-prefix" }) orelse "";
            path = try std.mem.concat(a, u8, &.{ prefix, path });
        }
        var parts = std.mem.tokenizeScalar(u8, path, '/');
        while (parts.next()) |s| {
            if (eql(u8, s, ".")) continue;
            if (eql(u8, s, "..")) {
                _ = segments.pop();
                continue;
            }
            try segments.append(a, s);
        }
        if (blame and segments.items.len == 0) return common.usage(ctx, "blame requires a file", .{});
        const route: []const u8 = if (blame) "blame" else "src";
        if (commit) |ref| {
            const id = if (sha(ref)) ref else blk: {
                if (try c.baseRemote(inv) == null) return common.usage(ctx, "resolving a commit requires the matching clone", .{});
                break :blk try code.localCommit(ctx, ref) orelse return common.usage(ctx, "unknown commit", .{});
            };
            try link.print(a, "/{s}/commit/{s}", .{ route, id });
        } else if (branch != null or segments.items.len > 0) {
            const name = branch orelse shape.text(try t.client.getValue(try t.repo.path(a, "", .{})), "default_branch");
            if (!code.validRef(name)) return ctx.fail("no default branch", .{});
            try link.print(a, "/{s}/branch/{s}", .{ route, try code.escapePath(a, name) });
        }
        for (segments.items) |s| try link.print(a, "/{s}", .{try api.escape(a, s)});
        if (segments.items.len > 0) try link.appendSlice(a, anchor);
    }
    if (inv.on("no-browser")) try ctx.out.print("{s}\n", .{link.items}) else try ctx.openBrowser(link.items);
    return 0;
}

const check_fields = shape.sorted(&.{ .{ .name = "detail" }, .{ .name = "fix", .as = .text_or_null }, .{ .name = "name" }, .{ .name = "status" } });
const doctor_fields = shape.sorted(&.{ .{ .name = "checks", .as = .{ .many = check_fields } }, .{ .name = "host" }, .{ .name = "host_source" }, .{ .name = "repo" }, .{ .name = "repo_source" }, .{ .name = "user" }, .{ .name = "user_source" } });
const Report = struct {
    checks: json.Array,
    failed: bool = false,

    fn add(r: *Report, ctx: *Ctx, name: []const u8, detail: []const u8, ok: ?bool, fix: ?[]const u8) !void {
        const state: []const u8 = if (ok) |passed| if (passed) "ok" else "failed" else "skipped";
        if (ok == false) r.failed = true;
        var check: json.ObjectMap = .empty;
        try check.put(ctx.alloc, "name", shapes.string(name));
        try check.put(ctx.alloc, "detail", shapes.string(detail));
        try check.put(ctx.alloc, "status", shapes.string(state));
        try check.put(ctx.alloc, "fix", if (ok == false and fix != null) shapes.string(fix.?) else .null);
        try r.checks.append(.{ .object = check });
    }
};

fn doctor(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const a = ctx.alloc;
    var report = Report{ .checks = .init(a) };
    var item: json.ObjectMap = .empty;
    const cfg = config.load(ctx) catch null;
    const prefs = settings.load(ctx) catch null;
    try report.add(ctx, "Config", try config.dir(ctx), cfg != null and prefs != null, "check smith's configuration");
    const named = inv.given("repo") or inv.given("remote") or try target.current(ctx, inv) != null;
    const place = if (named) target.repository(ctx, inv, null) catch null else null;
    var client = if (place) |t| t.client else target.server(ctx, inv) catch null;
    if (client) |*cl| {
        const url = try cl.host.webBase(a);
        try item.put(a, "host", shapes.string(url));
        try item.put(a, "host_source", shapes.string(if (inv.given("host")) "--host" else if (inv.native == null and ctx.getenv("GITEA_CLI_HOST") != null) "GITEA_CLI_HOST" else if (inv.native == null and ctx.getenv("GITEA_INSTANCE_URL") != null) "GITEA_INSTANCE_URL" else "default_host"));
        const version = cl.getValue("/version") catch json.Value.null;
        const reachable = version == .object;
        try report.add(ctx, "Instance", url, reachable, "check the instance URL and network");
        const user = if (reachable) cl.getValue("/user") catch json.Value.null else json.Value.null;
        const name = shape.text(user, "login");
        try item.put(a, "user", shapes.string(name));
        try item.put(a, "user_source", shapes.string(if (inv.native == null and ctx.getenv("GITEA_TOKEN") != null) "GITEA_TOKEN" else if (inv.given("user")) "--user" else "active account"));
        try report.add(ctx, "Account", name, if (reachable) name.len > 0 else null, "run smith auth login");
        if (place) |t| {
            const repo = try t.repo.fullName(a);
            try item.put(a, "repo", shapes.string(repo));
            try item.put(a, "repo_source", shapes.string(if (inv.given("repo")) "--repo" else if (inv.given("remote")) "--remote" else if (inv.native == null and ctx.getenv("GITEA_CLI_REPO") != null) "GITEA_CLI_REPO" else "git"));
            const exists = if (name.len > 0) accounts.exists(cl, try t.repo.path(a, "", .{})) catch false else null;
            try report.add(ctx, "Repository", repo, exists, "check repository permissions");
        } else try report.add(ctx, "Repository", "no repository selected", if (named) false else null, "pass --repo");
    } else try report.add(ctx, "Instance", "no usable login", false, "run smith auth login");
    const version = try git.capture(ctx, &.{"version"});
    try report.add(ctx, "Git", version orelse "git unavailable", version != null, "install Git");
    try item.put(a, "checks", .{ .array = report.checks });
    if (p.out != null) _ = try p.one(.{ .object = item }, doctor_fields) else for (report.checks.items) |check| try ctx.out.print("{s}\t{s}\t{s}\n", .{ shape.text(check, "name"), shape.text(check, "status"), shape.text(check, "detail") });
    return @intFromBool(report.failed);
}
