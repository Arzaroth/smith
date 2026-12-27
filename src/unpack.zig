//! Unpacks an archive someone else made: nothing outside the directory, not
//! through links already in it either, and nothing at all when an entry is in
//! the way.
const std = @import("std");
const zip = std.zip;
const Ctx = @import("Ctx.zig");

pub const Existing = enum { refuse, replace, keep };

pub fn unpack(ctx: *Ctx, archive: []const u8, dir: []const u8, existing: Existing) !void {
    return unpackListing(ctx, archive, dir, existing, null);
}

pub fn unpackListing(ctx: *Ctx, archive: []const u8, dir: []const u8, existing: Existing, paths: ?*std.ArrayList([]const u8)) !void {
    const io = ctx.io;
    const cwd = std.Io.Dir.cwd();
    var file = cwd.openFile(io, archive, .{}) catch |e| return ctx.fail("cannot read {s}: {t}", .{ archive, e });
    defer file.close(io);
    var buf: [16 * 1024]u8 = undefined;
    var reader = file.reader(io, &buf);

    var entries: std.ArrayList(Entry) = .empty;
    collect(ctx, &reader, &entries) catch |e| switch (e) {
        error.OutOfMemory, error.Reported => |x| return x,
        else => return ctx.fail("invalid ZIP archive: {t}", .{e}),
    };
    var seen: std.StringHashMapUnmanaged(bool) = .empty;
    for (entries.items) |e| {
        if (e.mode & 0o170000 != 0 and e.mode & 0o170000 != 0o100000 and e.mode & 0o170000 != 0o040000) return ctx.fail("refusing to extract \"{s}\": not a regular file", .{e.name});
        const key = try std.ascii.allocLowerString(ctx.alloc, e.name);
        const target = try std.fs.path.join(ctx.alloc, &.{ dir, e.name });
        const prefix = target.len - e.name.len;
        for (e.name, 0..) |c, i| {
            if (c == '/') try checkPath(ctx, &seen, key[0..i], target[0 .. prefix + i], true, existing);
        }
        if (!e.directory()) try checkPath(ctx, &seen, key, target, false, existing);
    }

    cwd.createDirPath(io, dir) catch |e| return ctx.fail("cannot create {s}: {t}", .{ dir, e });
    var dest = cwd.openDir(io, dir, .{}) catch |e| return ctx.fail("cannot open {s}: {t}", .{ dir, e });
    defer dest.close(io);
    for (entries.items) |e| write(ctx, &reader, dest, e, existing) catch |why| switch (why) {
        error.OutOfMemory, error.Reported => |x| return x,
        else => return ctx.fail("cannot unpack {s}: {t}", .{ e.name, why }),
    };
    if (paths) |out| {
        for (entries.items) |e| if (!e.directory()) try out.append(ctx.alloc, e.name);
    }
}

fn checkPath(ctx: *Ctx, seen: *std.StringHashMapUnmanaged(bool), key: []const u8, target: []const u8, directory: bool, existing: Existing) !void {
    const slot = try seen.getOrPut(ctx.alloc, key);
    if (slot.found_existing and (!directory or !slot.value_ptr.*)) return ctx.fail("conflicting archive entries for \"{s}\"", .{target});
    slot.value_ptr.* = directory;
    const stat = std.Io.Dir.cwd().statFile(ctx.io, target, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return ctx.fail("cannot inspect {s}: {t}", .{ target, err }),
    };
    if (directory) {
        if (stat.kind != .directory) return ctx.fail("{s} is not a directory", .{target});
        return;
    }
    if (stat.kind == .directory) return ctx.fail("{s} is a directory", .{target});
    if (existing == .refuse) {
        try ctx.err.print("{s} already exists; pass --clobber to replace it or --skip-existing to keep it\n", .{target});
        return error.Usage;
    }
}

const Entry = struct {
    entry: zip.Iterator.Entry,
    name: []const u8,
    mode: u32,

    fn directory(e: Entry) bool {
        return e.name[e.name.len - 1] == '/';
    }
};

const made_by_unix = 3;

fn collect(ctx: *Ctx, reader: *std.Io.File.Reader, entries: *std.ArrayList(Entry)) !void {
    var it = try zip.Iterator.init(reader);
    while (try it.next()) |entry| {
        const name = entry.getFilename(reader, try ctx.alloc.alloc(u8, entry.filename_len), .{}) catch |e| switch (e) {
            error.ZipBadFilename, error.ZipFilenameHasBackslash => return ctx.fail("refusing to extract an entry whose name leads outside the directory", .{}),
            else => return e,
        };
        if (std.mem.indexOfScalar(u8, name, ':') != null) return ctx.fail("refusing to extract a drive path or alternate data stream", .{});
        try reader.seekTo(entry.header_zip_offset);
        const header = try reader.interface.takeStruct(zip.CentralDirectoryFileHeader, .little);
        try entries.append(ctx.alloc, .{
            .entry = entry,
            .name = name,
            .mode = if (header.version_made_by >> 8 == made_by_unix) header.external_file_attributes >> 16 else 0,
        });
    }
}

fn write(ctx: *Ctx, reader: *std.Io.File.Reader, dest: std.Io.Dir, e: Entry, existing: Existing) anyerror!void {
    const io = ctx.io;
    for (e.name, 0..) |c, i| {
        if (c != '/') continue;
        const stat = dest.statFile(io, e.name[0..i], .{ .follow_symlinks = false }) catch |err| switch (err) {
            error.FileNotFound => break,
            else => return err,
        };
        if (stat.kind != .directory) return ctx.fail("refusing to extract \"{s}\" through {s}, which is not a directory", .{ e.name, e.name[0..i] });
    }
    if (e.directory()) return dest.createDirPath(io, e.name[0 .. e.name.len - 1]);
    if (std.fs.path.dirname(e.name)) |parent| try dest.createDirPath(io, parent);
    if (existing == .keep) {
        if (dest.statFile(io, e.name, .{ .follow_symlinks = false })) |_| return else |err| if (err != error.FileNotFound) return err;
    }
    var out = try dest.createFileAtomic(io, e.name, .{
        .replace = existing == .replace,
        .permissions = if (@import("builtin").os.tag != .windows and e.mode & 0o777 != 0) .fromMode(@intCast(e.mode & 0o777)) else .default_file,
    });
    defer out.deinit(io);
    var buf: [16 * 1024]u8 = undefined;
    var writer = out.file.writer(io, &buf);
    try e.entry.extractTo(reader, &writer.interface);
    try writer.end();
    if (existing == .replace) return out.replace(io);
    out.link(io) catch |err| if (err != error.PathAlreadyExists or existing != .keep) return err;
}
