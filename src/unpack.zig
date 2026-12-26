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
    var seen: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (entries.items) |e| {
        if (e.mode & 0o170000 != 0 and e.mode & 0o170000 != 0o100000 and e.mode & 0o170000 != 0o040000) return ctx.fail("refusing to extract \"{s}\": not a regular file", .{e.name});
        if (e.directory()) continue;
        const slot = try seen.getOrPut(ctx.alloc, try std.ascii.allocLowerString(ctx.alloc, e.name));
        if (slot.found_existing) return ctx.fail("the archive's \"{s}\" and \"{s}\" would overwrite each other", .{ slot.value_ptr.*, e.name });
        slot.value_ptr.* = e.name;
        if (existing != .refuse) continue;
        const target = try std.fs.path.join(ctx.alloc, &.{ dir, e.name });
        _ = cwd.statFile(io, target, .{ .follow_symlinks = false }) catch continue;
        ctx.err.print("{s} already exists; pass --clobber to replace it or --skip-existing to keep it\n", .{target}) catch {};
        return error.Usage;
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
        const stat = dest.statFile(io, e.name[0..i], .{ .follow_symlinks = false }) catch break;
        if (stat.kind != .directory) return ctx.fail("refusing to extract \"{s}\" through {s}, which is not a directory", .{ e.name, e.name[0..i] });
    }
    if (e.directory()) return dest.createDirPath(io, e.name[0 .. e.name.len - 1]);
    if (std.fs.path.dirname(e.name)) |parent| try dest.createDirPath(io, parent);
    if (existing == .replace) dest.deleteFile(io, e.name) catch |why| switch (why) {
        error.FileNotFound => {},
        else => return why,
    };
    var out = dest.createFile(io, e.name, .{
        .exclusive = true,
        .permissions = if (@import("builtin").os.tag != .windows and e.mode & 0o777 != 0) .fromMode(@intCast(e.mode & 0o777)) else .default_file,
    }) catch |why| return if (why == error.PathAlreadyExists and existing == .keep) {} else why;
    defer out.close(io);
    var buf: [16 * 1024]u8 = undefined;
    var writer = out.writer(io, &buf);
    try e.entry.extractTo(reader, &writer.interface);
    try writer.end();
}
