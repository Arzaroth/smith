//! gt's SSH and GPG keys. A key file is checked before it is sent: the
//! server's word for a bad one says little, and a private key must not leave.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const api = @import("../api.zig");
const accounts = @import("gt_accounts.zig");
const common = @import("gt_common.zig");
const shape = @import("shape.zig");
const shapes = @import("gt_shapes.zig");
const surface = @import("surface.zig");
const target = @import("gt_target.zig");
const Tool = @import("Tool.zig");
const Invocation = surface.Invocation;

pub const answers = [_]Tool.Answer{
    .{ .path = "ssh-key view", .takes = &accounts.item_flags, .run = sshView },
    .{ .path = "ssh-key create", .takes = &(accounts.item_flags ++ [_][]const u8{"title"}), .run = sshCreate },
    .{ .path = "ssh-key delete", .takes = &accounts.delete_flags, .run = sshDelete },
    .{ .path = "gpg-key view", .takes = &accounts.item_flags, .run = gpgView },
    .{ .path = "gpg-key create", .takes = &(accounts.item_flags ++ [_][]const u8{"signature-file"}), .run = gpgCreate },
    .{ .path = "gpg-key delete", .takes = &accounts.delete_flags, .run = gpgDelete },
    .{ .path = "gpg-key token", .takes = &accounts.item_flags, .run = gpgToken },
    .{ .path = "gpg-key verify", .takes = &accounts.item_flags, .run = gpgVerify },
};

pub const PublicKey = struct {
    kind: []const u8,
    blob: []const u8,
    comment: []const u8,
    /// As it is sent, when not on one line.
    text: ?[]const u8 = null,

    /// The numbers and strings of each kind of key.
    const kinds = [_]struct { []const u8, usize }{
        .{ "ssh-ed25519", 1 },
        .{ "ssh-rsa", 2 },
        .{ "ssh-dss", 4 },
        .{ "ecdsa-sha2-nistp256", 2 },
        .{ "ecdsa-sha2-nistp384", 2 },
        .{ "ecdsa-sha2-nistp521", 2 },
        .{ "sk-ssh-ed25519@openssh.com", 2 },
        .{ "sk-ecdsa-sha2-nistp256@openssh.com", 3 },
    };

    /// The one key in `text`: as in `.pub` and `authorized_keys` files, or in
    /// the format of RFC 4716.
    fn parse(alloc: Allocator, text: []const u8) !?PublicKey {
        const trimmed = std.mem.trim(u8, text, " \t\r\n");
        if (std.mem.startsWith(u8, trimmed, "---- BEGIN SSH2 PUBLIC KEY ----")) return parseSsh2(alloc, trimmed);
        var found: ?PublicKey = null;
        var lines = std.mem.splitScalar(u8, trimmed, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (line.len == 0) continue;
            if (line[0] == '#') continue;
            if (found != null) return null;
            found = try parseLine(alloc, line) orelse try parseLine(alloc, afterOptions(line)) orelse return null;
        }
        return found;
    }

    /// What follows the options an `authorized_keys` line may start with.
    fn afterOptions(line: []const u8) []const u8 {
        var quoted = false;
        for (line, 0..) |ch, i| {
            if (ch == '"' and (i == 0 or line[i - 1] != '\\')) quoted = !quoted;
            if (!quoted and (ch == ' ' or ch == '\t')) return std.mem.trimStart(u8, line[i..], " \t");
        }
        return "";
    }

    fn parseLine(alloc: Allocator, line: []const u8) !?PublicKey {
        var words = std.mem.tokenizeAny(u8, line, " \t");
        _ = words.next();
        const encoded = words.next() orelse return null;
        return decode(alloc, encoded, std.mem.trim(u8, words.rest(), " \t"));
    }

    fn parseSsh2(alloc: Allocator, text: []const u8) !?PublicKey {
        const footer = "---- END SSH2 PUBLIC KEY ----";
        const start = std.mem.indexOfScalar(u8, text, '\n') orelse return null;
        if (!std.mem.endsWith(u8, text, "\n" ++ footer) or start + footer.len >= text.len) return null;
        var encoded: std.ArrayList(u8) = .empty;
        var comment: []const u8 = "";
        var continued = false;
        var lines = std.mem.splitScalar(u8, text[start + 1 .. text.len - footer.len], '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            const header = continued or std.mem.indexOfScalar(u8, line, ':') != null;
            continued = header and std.mem.endsWith(u8, line, "\\");
            if (!header) try encoded.appendSlice(alloc, line);
            const prefix = "Comment:";
            if (std.mem.startsWith(u8, line, prefix)) comment = std.mem.trim(u8, std.mem.trim(u8, line[prefix.len..], " "), "\"");
        }
        var key = try decode(alloc, encoded.items, comment) orelse return null;
        key.text = text;
        return key;
    }

    fn decode(alloc: Allocator, encoded: []const u8, comment: []const u8) !?PublicKey {
        const decoder = std.base64.standard.Decoder;
        const blob = try alloc.alloc(u8, decoder.calcSizeForSlice(encoded) catch return null);
        decoder.decode(blob, encoded) catch return null;
        var rest: []const u8 = blob;
        const kind = part(&rest) orelse return null;
        const parts = for (kinds) |k| {
            if (std.mem.eql(u8, k[0], kind)) break k[1];
        } else return null;
        for (0..parts) |_| _ = part(&rest) orelse return null;
        return if (rest.len == 0) .{ .kind = kind, .blob = encoded, .comment = comment } else null;
    }

    fn part(rest: *[]const u8) ?[]const u8 {
        if (rest.len < 4) return null;
        const len = std.mem.readInt(u32, rest.*[0..4], .big);
        if (rest.len - 4 < len) return null;
        defer rest.* = rest.*[4 + len ..];
        return rest.*[4..][0..len];
    }

    /// The key and its title from the argument at `at`, else standard input.
    pub fn read(ctx: *Ctx, inv: *const Invocation, at: usize, fallback: []const u8) !struct { key: []const u8, title: []const u8 } {
        const source = try sourceOf(ctx, inv, at, "a public key file");
        const text = try common.readInput(ctx, source);
        if (std.mem.indexOf(u8, text, "PRIVATE KEY-----") != null) return common.usage(ctx, "{s} holds a private key; add its public key (.pub) instead", .{shown(source)});
        const key = try parse(ctx.alloc, text) orelse return common.usage(ctx, "{s} must hold exactly one valid SSH public key", .{shown(source)});
        const title = inv.get("title") orelse if (key.comment.len > 0) key.comment else fallback;
        if (accounts.blank(title)) return common.usage(ctx, "the key has no comment to use as its title; pass --title", .{});
        const words = [_][]const u8{ key.kind, key.blob, key.comment };
        return .{ .key = key.text orelse try std.mem.join(ctx.alloc, " ", words[0..if (key.comment.len > 0) 3 else 2]), .title = title };
    }
};

fn sourceOf(ctx: *Ctx, inv: *const Invocation, at: usize, comptime what: []const u8) ![]const u8 {
    if (inv.arg(at)) |path| return path;
    return if (ctx.stdin_tty) common.usage(ctx, "name " ++ what ++ ", or pipe it to standard input", .{}) else "-";
}

fn shown(source: []const u8) []const u8 {
    return if (std.mem.eql(u8, source, "-")) "standard input" else source;
}

fn hostname(ctx: *Ctx) ![]const u8 {
    if (builtin.os.tag == .windows) return ctx.getenv("COMPUTERNAME") orelse "";
    var buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
    return ctx.alloc.dupe(u8, std.posix.gethostname(&buf) catch "");
}

/// A key's own page in the API, by the ID in the first argument.
fn keyPath(ctx: *Ctx, inv: *const Invocation, comptime base: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ctx.alloc, base ++ "/{d}", .{try accounts.number(ctx, inv.arg(0).?)});
}

fn ownKey(ctx: *Ctx, client: *api.Client, path: []const u8) !json.Value {
    const key = try client.getValue(path);
    const owner = shape.text(key, "user.login");
    const me = try target.me(ctx, client);
    if (!std.ascii.eqlIgnoreCase(owner, me)) return ctx.fail("SSH key {d} belongs to {s}, not to {s}", .{ shape.int(key, "id"), if (owner.len > 0) owner else "another account", me });
    return key;
}

fn sshView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const path = try keyPath(ctx, inv, "/user/keys");
    var client = try target.server(ctx, inv);
    return p.one(try ownKey(ctx, &client, path), shapes.ssh_key_fields);
}

fn sshCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"file"});
    const key = try PublicKey.read(ctx, inv, 0, try hostname(ctx));
    var client = try target.server(ctx, inv);
    return addKey(&p, inv, &client, "/user/keys", key.title, key.key);
}

pub fn addKey(p: *const common.Printer, inv: *const Invocation, client: *api.Client, path: []const u8, title: []const u8, key: []const u8) !u8 {
    const added = try client.sendValue(.POST, path, .{ .title = title, .key = key, .read_only = false });
    try common.done(p.ctx, inv, "Added SSH key \"{s}\" ({s})", .{ shape.text(added, "title"), shape.text(added, "fingerprint") });
    return accounts.changed(p, added, shapes.ssh_key_fields);
}

/// Without a way to confirm, no request is made.
fn confirmable(ctx: *Ctx, inv: *const Invocation, comptime kind: []const u8) !void {
    if (!inv.on("yes") and ctx.dry_run == null and !ctx.interactive()) return common.confirm(ctx, inv, "Delete " ++ kind ++ " key {s}?", .{inv.arg(0).?});
}

fn sshDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const path = try keyPath(ctx, inv, "/user/keys");
    try confirmable(ctx, inv, "SSH");
    var client = try target.server(ctx, inv);
    const key = try ownKey(ctx, &client, path);
    try common.confirm(ctx, inv, "Delete SSH key \"{s}\" ({s})?", .{ shape.text(key, "title"), shape.text(key, "fingerprint") });
    _ = try client.call(.DELETE, path, .{});
    try common.done(ctx, inv, "Deleted SSH key \"{s}\"", .{shape.text(key, "title")});
    return 0;
}

const Block = struct {
    begin: []const u8,
    end: []const u8,
    what: []const u8,
    make: []const u8,

    const key: Block = .{ .begin = "-----BEGIN PGP PUBLIC KEY BLOCK-----", .end = "-----END PGP PUBLIC KEY BLOCK-----", .what = "GPG public key", .make = "gpg --armor --export KEYID" };
    const signature: Block = .{ .begin = "-----BEGIN PGP SIGNATURE-----", .end = "-----END PGP SIGNATURE-----", .what = "signature", .make = "gpg --armor --detach-sign" };

    fn read(b: Block, ctx: *Ctx, source: []const u8) ![]const u8 {
        const given = try common.readInput(ctx, source);
        if (std.mem.indexOf(u8, given, "PGP PRIVATE KEY BLOCK-----") != null) return common.usage(ctx, "{s} holds a private key; export the public one with: {s}", .{ shown(source), key.make });
        const text = std.mem.trim(u8, try std.mem.replaceOwned(u8, ctx.alloc, given, "\r\n", "\n"), " \t\r\n");
        if (!std.mem.startsWith(u8, text, b.begin) or !std.mem.endsWith(u8, text, b.end) or std.mem.count(u8, text, b.begin) != 1 or std.mem.indexOfScalar(u8, text, 0) != null) {
            return common.usage(ctx, "{s} must hold exactly one ASCII-armored {s}; make it with: {s}", .{ shown(source), b.what, b.make });
        }
        return std.fmt.allocPrint(ctx.alloc, "{s}\n", .{text});
    }
};

fn gpgView(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    const path = try keyPath(ctx, inv, "/user/gpg_keys");
    var client = try target.server(ctx, inv);
    return p.one(try client.getValue(path), shapes.gpg_key_fields);
}

fn gpgCreate(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{"file"});
    const source = try sourceOf(ctx, inv, 0, "a public key file");
    const signature = accounts.filled(inv, "signature-file");
    if (signature != null and std.mem.eql(u8, source, "-") and std.mem.eql(u8, signature.?, "-")) return common.usage(ctx, "--signature-file - needs the public key in a file", .{});
    const key = try Block.key.read(ctx, source);
    const signed = if (signature) |s| try Block.signature.read(ctx, s) else null;
    var client = try target.server(ctx, inv);
    const added = try client.sendValue(.POST, "/user/gpg_keys", .{ .armored_public_key = key, .armored_signature = signed });
    try common.done(ctx, inv, "Added GPG key {s} (ID {d})", .{ shape.text(added, "key_id"), shape.int(added, "id") });
    return accounts.changed(&p, added, shapes.gpg_key_fields);
}

fn gpgDelete(ctx: *Ctx, inv: *const Invocation) !u8 {
    const path = try keyPath(ctx, inv, "/user/gpg_keys");
    try confirmable(ctx, inv, "GPG");
    var client = try target.server(ctx, inv);
    const key = try client.getValue(path);
    try common.confirm(ctx, inv, "Delete GPG key {s} (ID {d})?", .{ shape.text(key, "key_id"), shape.int(key, "id") });
    _ = try client.call(.DELETE, path, .{});
    try common.done(ctx, inv, "Deleted GPG key {s} (ID {d})", .{ shape.text(key, "key_id"), shape.int(key, "id") });
    return 0;
}

fn gpgToken(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    var client = try target.server(ctx, inv);
    const r = try client.call(.GET, "/user/gpg_key_token", .{ .accept = "text/plain" });
    const token = std.mem.trim(u8, r.body, " \r\n");
    var item: json.ObjectMap = .empty;
    try item.put(ctx.alloc, "token", shapes.string(token));
    return accounts.created(&p, .{ .object = item }, &.{.{ .name = "token" }}, token);
}

fn gpgVerify(ctx: *Ctx, inv: *const Invocation) !u8 {
    const p = try common.Printer.init(ctx, inv);
    try accounts.named(ctx, inv, &.{ "key ID", "file" });
    const wanted = inv.arg(0).?;
    const signature = try Block.signature.read(ctx, try sourceOf(ctx, inv, 1, "the signature's file"));
    var client = try target.server(ctx, inv);
    const id = std.fmt.parseInt(i64, wanted, 10) catch null;
    for (try client.listValues("/user/gpg_keys", std.math.maxInt(u32), null)) |key| {
        const key_id = shape.text(key, "key_id");
        if (shape.int(key, "id") != id and !std.ascii.eqlIgnoreCase(key_id, wanted)) continue;
        const verified = try client.sendValue(.POST, "/user/gpg_key_verify", .{ .key_id = key_id, .armored_signature = signature });
        try common.done(ctx, inv, "Verified GPG key {s} (ID {d})", .{ key_id, shape.int(key, "id") });
        return accounts.changed(&p, verified, shapes.gpg_key_fields);
    }
    return ctx.fail("GPG key {s} was not found", .{wanted});
}

test "PublicKey.parse" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blob = "AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f";
    for ([_][]const u8{
        "ssh-ed25519 " ++ blob ++ " me@box\n",
        "# mine\n\nno-pty,command=\"echo \\\"hi there\\\"\" ssh-ed25519 " ++ blob ++ "  me@box",
        "---- BEGIN SSH2 PUBLIC KEY ----\nComment: \"me@box\"\nX-Long: a\\\nb\n" ++ blob[0..40] ++ "\n" ++ blob[40..] ++ "\n---- END SSH2 PUBLIC KEY ----\n",
    }) |text| {
        const key = (try PublicKey.parse(a, text)).?;
        try std.testing.expectEqualStrings("ssh-ed25519", key.kind);
        try std.testing.expectEqualStrings(blob, key.blob);
        try std.testing.expectEqualStrings("me@box", key.comment);
    }
    const line = "ssh-ed25519 " ++ blob;
    for ([_][]const u8{ "", "ssh-ed25519", "ssh-ed25519 AAAA", "ssh-ed25519 " ++ blob[0..48], line ++ "\n" ++ line, line ++ "\ngarbage" }) |text| {
        try std.testing.expectEqual(null, try PublicKey.parse(a, text));
    }
}
