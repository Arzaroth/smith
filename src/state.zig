const std = @import("std");
const Ctx = @import("Ctx.zig");
const platform = @import("platform.zig");
const cwd = std.Io.Dir.cwd;

pub const File = struct {
    ctx: *Ctx,
    path: []const u8,
    lock: std.Io.File,
    protect: bool = false,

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
        const stored = cwd().readFileAlloc(ctx.io, f.path, ctx.alloc, .limited(17 * 1024 * 1024)) catch |e| switch (e) {
            error.FileNotFound => return default,
            else => return ctx.fail("cannot read {s}: {t}", .{ f.path, e }),
        };
        const bytes = if (platform.windows and f.protect) try Windows.transform(ctx, stored, false) else stored;
        return std.json.parseFromSliceLeaky(T, ctx.alloc, bytes, .{}) catch |e| ctx.fail("cannot parse {s}: {t}", .{ f.path, e });
    }

    pub fn write(f: File, value: anytype) !void {
        const ctx = f.ctx;
        const data = try std.json.Stringify.valueAlloc(ctx.alloc, value, .{ .whitespace = .indent_2 });
        if (data.len > 16 * 1024 * 1024) return ctx.fail("state too large for {s}", .{f.path});
        const stored = if (platform.windows and f.protect) try Windows.transform(ctx, data, true) else data;
        const temp = try std.fmt.allocPrint(ctx.alloc, "{s}.{s}.tmp", .{ f.path, try ctx.nonce() });
        try cwd().writeFile(ctx.io, .{ .sub_path = temp, .data = stored, .flags = .{ .exclusive = true, .permissions = platform.private_file } });
        errdefer cwd().deleteFile(ctx.io, temp) catch {};
        try cwd().rename(temp, cwd(), f.path, ctx.io);
    }
};

const Windows = struct {
    const Blob = extern struct { len: u32, data: [*]u8 };
    extern "crypt32" fn CryptProtectData(*const Blob, ?[*:0]const u16, ?*const Blob, ?*anyopaque, ?*anyopaque, u32, *Blob) callconv(.winapi) i32;
    extern "crypt32" fn CryptUnprotectData(*const Blob, ?*?[*:0]u16, ?*const Blob, ?*anyopaque, ?*anyopaque, u32, *Blob) callconv(.winapi) i32;
    extern "kernel32" fn LocalFree(*anyopaque) callconv(.winapi) ?*anyopaque;

    fn transform(ctx: *Ctx, data: []const u8, encrypt: bool) ![]const u8 {
        const input = Blob{ .len = @intCast(data.len), .data = @constCast(data.ptr) };
        var output: Blob = undefined;
        const no_ui = 1;
        const ok = if (encrypt) CryptProtectData(&input, null, null, null, null, no_ui, &output) else CryptUnprotectData(&input, null, null, null, null, no_ui, &output);
        if (ok == 0) return ctx.fail("cannot {s} drafts with Windows Data Protection", .{if (encrypt) @as([]const u8, "encrypt") else "decrypt"});
        defer _ = LocalFree(output.data);
        return ctx.alloc.dupe(u8, output.data[0..output.len]);
    }
};
