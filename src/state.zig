const std = @import("std");
const Ctx = @import("Ctx.zig");
const platform = @import("platform.zig");
const cwd = std.Io.Dir.cwd;

pub const File = struct {
    ctx: *Ctx,
    path: []const u8,
    lock: std.Io.File,

    pub fn open(ctx: *Ctx, dir: []const u8, name: []const u8) !File {
        try cwd().createDirPath(ctx.io, dir);
        const path = try std.fs.path.join(ctx.alloc, &.{ dir, name });
        const lock = try cwd().createFile(ctx.io, try std.mem.concat(ctx.alloc, u8, &.{ path, ".lock" }), .{
            .truncate = false,
            .lock = .exclusive,
            .permissions = platform.private_file,
        });
        return .{ .ctx = ctx, .path = path, .lock = lock };
    }

    pub fn close(f: File) void {
        f.lock.close(f.ctx.io);
    }

    pub fn read(f: File, comptime T: type, default: T) !T {
        const ctx = f.ctx;
        const bytes = cwd().readFileAlloc(ctx.io, f.path, ctx.alloc, .limited(16 * 1024 * 1024)) catch |e| switch (e) {
            error.FileNotFound => return default,
            else => return ctx.fail("cannot read {s}: {t}", .{ f.path, e }),
        };
        return std.json.parseFromSliceLeaky(T, ctx.alloc, bytes, .{}) catch |e| ctx.fail("cannot parse {s}: {t}", .{ f.path, e });
    }

    pub fn write(f: File, value: anytype) !void {
        const ctx = f.ctx;
        const data = try std.json.Stringify.valueAlloc(ctx.alloc, value, .{ .whitespace = .indent_2 });
        if (data.len > 16 * 1024 * 1024) return ctx.fail("state too large for {s}", .{f.path});
        const temp = try std.fmt.allocPrint(ctx.alloc, "{s}.{s}.tmp", .{ f.path, try ctx.nonce() });
        try cwd().writeFile(ctx.io, .{ .sub_path = temp, .data = data, .flags = .{ .exclusive = true, .permissions = platform.private_file } });
        errdefer cwd().deleteFile(ctx.io, temp) catch {};
        try cwd().rename(temp, cwd(), f.path, ctx.io);
    }
};
