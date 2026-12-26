//! A stand-in that is a copy of smith instead of a link, for Windows, where
//! creating a link takes a privilege. Beside `gt.exe`, `gt.shim` names the
//! smith to start, so upgrading smith upgrades the stand-in.
const std = @import("std");
const Dir = std.Io.Dir;
const Allocator = std.mem.Allocator;
const Ctx = @import("../Ctx.zig");
const Tool = @import("Tool.zig");

/// Told apart from the `.shim` files of other programs, Scoop's above all.
const heading = "smith stand-in 1";

pub const Sidecar = struct {
    smith: []const u8,
    /// SHA-256 of the copy it was written with, in hex.
    copy: []const u8,

    pub fn text(s: Sidecar, alloc: Allocator) ![]const u8 {
        return std.fmt.allocPrint(alloc, heading ++ "\nsmith = {s}\nsha256 = {s}\n", .{ s.smith, s.copy });
    }

    pub fn parse(source: []const u8) ?Sidecar {
        var lines = std.mem.splitScalar(u8, source, '\n');
        if (!std.mem.eql(u8, lines.first(), heading)) return null;
        const smith = std.mem.cutPrefix(u8, lines.next() orelse return null, "smith = ") orelse return null;
        const copy = std.mem.cutPrefix(u8, lines.next() orelse return null, "sha256 = ") orelse return null;
        if (smith.len == 0 or copy.len != 64) return null;
        return .{ .smith = smith, .copy = copy };
    }
};

/// `gt.shim` for `gt.exe`.
pub fn sidecarPath(alloc: Allocator, exe: []const u8) ![]const u8 {
    const extension = std.fs.path.extension(exe);
    return std.mem.concat(alloc, u8, &.{ exe[0 .. exe.len - extension.len], ".shim" });
}

/// The sidecar of `exe`; null when it has none, or another program's.
pub fn read(ctx: *Ctx, exe: []const u8) !?Sidecar {
    const source = Dir.cwd().readFileAlloc(ctx.io, try sidecarPath(ctx.alloc, exe), ctx.alloc, .limited(64 << 10)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    return Sidecar.parse(source);
}

pub fn digest(ctx: *Ctx, path: []const u8) ![]const u8 {
    const file = try Dir.cwd().openFile(ctx.io, path, .{});
    defer file.close(ctx.io);
    const buffer = try ctx.alloc.alloc(u8, 64 << 10);
    defer ctx.alloc.free(buffer);
    var reader = file.reader(ctx.io, &.{});
    var sha: std.crypto.hash.sha2.Sha256 = .init(.{});
    while (true) {
        const n = try reader.interface.readSliceShort(buffer);
        sha.update(buffer[0..n]);
        if (n < buffer.len) break;
    }
    const hash = sha.finalResult();
    return ctx.alloc.dupe(u8, &std.fmt.bytesToHex(hash, .lower));
}

/// Runs smith for the copy at `exe`, on this process's standard streams, and
/// returns its exit code; null when `exe` is not such a copy.
pub fn start(ctx: *Ctx, exe: []const u8, args: []const []const u8, stdout: std.process.SpawnOptions.StdIo) !?u8 {
    const tool = Tool.called(exe) orelse return null;
    const sidecar = try read(ctx, exe) orelse return null;
    // A stand-in started in smith's place would start itself again, forever.
    if (Tool.called(sidecar.smith) != null) return ctx.fail("{s} names {s}, which is not smith", .{ try sidecarPath(ctx.alloc, exe), sidecar.smith });

    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(ctx.alloc, &.{ sidecar.smith, "shim", "run", tool.name, "--" });
    try argv.appendSlice(ctx.alloc, args);
    var child = std.process.spawn(ctx.io, .{ .argv = argv.items, .stdout = stdout }) catch |e|
        return ctx.fail("cannot start {s}: {t}; if smith has moved, run `smith shim install {s}` again", .{ sidecar.smith, e, tool.name });
    return switch (try child.wait(ctx.io)) {
        .exited => |code| code,
        else => 1,
    };
}

test "a sidecar reads back, and another program's does not" {
    const alloc = std.testing.allocator;
    const written: Sidecar = .{ .smith = "C:\\Program Files\\smith\\smith.exe", .copy = &@as([64]u8, @splat('0')) };
    const source = try written.text(alloc);
    defer alloc.free(source);
    const back = Sidecar.parse(source).?;
    try std.testing.expectEqualStrings(written.smith, back.smith);
    try std.testing.expectEqualStrings(written.copy, back.copy);
    for ([_][]const u8{ "", "path = \"C:\\gt\\gt.exe\"\n", heading, heading ++ "\nsmith = \nsha256 = \n", heading ++ "\nsmith = x\nsha256 = 12\n" }) |other|
        try std.testing.expectEqual(null, Sidecar.parse(other));
}

test "the sidecar sits beside the copy" {
    const path = try sidecarPath(std.testing.allocator, "a.b/gt.exe");
    defer std.testing.allocator.free(path);
    try std.testing.expectEqualStrings("a.b/gt.shim", path);
}
