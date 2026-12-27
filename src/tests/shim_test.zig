const std = @import("std");
const Dir = std.Io.Dir;
const io = std.testing.io;
const platform = @import("../platform.zig");
const shim = @import("../cmd/shim.zig");
const launcher = @import("../shim/launcher.zig");
const Harness = @import("../testing/Harness.zig");

/// `bin` alone on PATH, holding smith: a link to the running binary.
fn setUp(h: *Harness) !void {
    if (platform.windows) return error.SkipZigTest;
    try h.init(&.{}, .{});
    errdefer h.deinit();
    const exe = try std.process.executablePathAlloc(io, h.arena.allocator());
    try h.tmp.dir.createDirPath(io, "bin");
    try h.tmp.dir.symLink(io, exe, "bin/smith", .{});
    try h.env.put("PATH", try h.path("bin"));
}

fn linkTarget(h: *Harness, sub: []const u8) ![]const u8 {
    var buf: [Dir.max_path_bytes]u8 = undefined;
    return h.arena.allocator().dupe(u8, buf[0..try h.tmp.dir.readLink(io, sub, &buf)]);
}

test "shim install links gt next to smith, by smith's PATH name, and again over itself" {
    var h: Harness = undefined;
    try setUp(&h);
    defer h.deinit();
    for (0..2) |_| {
        try h.expectRun(0, &.{ "shim", "install", "gt" });
        try std.testing.expectEqualStrings(try h.path("bin/smith"), try linkTarget(&h, "bin/gt"));
        try std.testing.expectEqualStrings("", h.stderr());
    }
    try h.expectRun(0, &.{ "shim", "uninstall", "gt" });
    try std.testing.expectError(error.FileNotFound, h.tmp.dir.access(io, "bin/gt", .{ .follow_symlinks = false }));
    try h.expectRun(1, &.{ "shim", "uninstall", "gt" });
    try h.expectErr("no gt shim at");
}

test "shim install --dir says when the directory is not on PATH, and replaces a dangling link" {
    var h: Harness = undefined;
    try setUp(&h);
    defer h.deinit();
    const dir = try h.path("new/bin");
    try h.expectRun(0, &.{ "shim", "install", "gt", "--dir", dir });
    try h.expectErr("is not on your PATH");
    try h.tmp.dir.deleteFile(io, "new/bin/gt");
    try h.tmp.dir.symLink(io, "/gone/smith", "new/bin/gt", .{});
    try h.expectRun(0, &.{ "shim", "install", "gt", "--dir", dir });
    try std.testing.expectEqualStrings(try h.path("bin/smith"), try linkTarget(&h, "new/bin/gt"));
    try h.expectRun(0, &.{ "shim", "uninstall", "gt", "--dir", dir });
}

test "shim never touches another gt" {
    var h: Harness = undefined;
    try setUp(&h);
    defer h.deinit();
    const other = try h.script("bin/gt", "#!/bin/sh\n");
    for ([_][]const []const u8{ &.{ "shim", "install", "gt", "--force" }, &.{ "shim", "uninstall", "gt", "--dir", try h.path("bin") } }) |argv| {
        try h.expectRun(1, argv);
        try h.expectErr("not smith's");
    }
    const dir = try h.path("mine");
    try h.expectRun(1, &.{ "shim", "install", "gt", "--dir", dir });
    try h.expectErr("another gt is installed");
    try h.expectRun(0, &.{ "shim", "install", "gt", "--dir", dir, "--force" });
    try h.env.put("PATH", try std.mem.concat(h.arena.allocator(), u8, &.{ try h.path("bin"), ":", dir }));
    try h.expectRun(0, &.{ "shim", "install", "gt", "--dir", dir, "--force" });
    try h.expectErr("comes first on your PATH");
    try h.tmp.dir.access(io, "bin/gt", .{});
    try std.testing.expectEqualStrings("#!/bin/sh\n", try Dir.cwd().readFileAlloc(io, other, h.arena.allocator(), .limited(64)));
}

test "shim install fj waits until fj's own logins are out of the way" {
    var h: Harness = undefined;
    try setUp(&h);
    defer h.deinit();
    try h.env.put("XDG_DATA_HOME", try h.path("data"));
    const macos = @import("builtin").os.tag == .macos;
    if (!macos) _ = h.env.swapRemove("HOME");
    const dir = if (macos) "Library/Application Support/forgejo-cli.forgejo-cli" else "data/forgejo-cli";
    try h.tmp.dir.createDirPath(io, dir);
    for ([_][]const u8{ "{\"hosts\":{\"x.test\":{\"type\":\"Application\"}}}", "not json" }) |keys| {
        try h.tmp.dir.writeFile(io, .{ .sub_path = dir ++ "/keys.json", .data = keys });
        try h.expectRun(1, &.{ "shim", "install", "fj", "--force" });
        try h.expectErr("still holds fj's own logins");
        try std.testing.expectError(error.FileNotFound, h.tmp.dir.access(io, "bin/fj", .{ .follow_symlinks = false }));
    }
    try h.tmp.dir.writeFile(io, .{ .sub_path = dir ++ "/keys.json", .data = "{\"hosts\":{}}" });
    try h.expectRun(0, &.{ "shim", "install", "fj" });
    try std.testing.expectEqualStrings(try h.path("bin/smith"), try linkTarget(&h, "bin/fj"));
    try h.expectRun(1, &.{ "shim", "uninstall", "gt" });
    try h.expectRun(0, &.{ "shim", "uninstall", "fj" });
}

test "shim run answers without installing, and rejects unknown tools" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "shim", "run", "fj", "--", "version" });
    try h.expectOut("fj v0.7.0\n");
    try h.expectRun(2, &.{ "shim", "run", "gt", "--", "pr", "merge", "--nonsense" });
    try h.expectRun(1, &.{ "shim", "run", "gh", "--", "version" });
    try h.expectErr("not gh");
}

/// `setUp`, installing in the form Windows gets.
fn setUpCopy(h: *Harness) !void {
    try setUp(h);
    shim.form = .copy;
}

fn tearDownCopy(h: *Harness) void {
    shim.form = if (platform.windows) .copy else .link;
    h.deinit();
}

test "shim install by copy writes the copy and its sidecar, and removes both" {
    var h: Harness = undefined;
    try setUpCopy(&h);
    defer tearDownCopy(&h);
    for (0..2) |_| {
        try h.expectRun(0, &.{ "shim", "install", "gt" });
        try std.testing.expectEqualStrings("", h.stderr());
        const sidecar = launcher.Sidecar.parse(try h.tmp.dir.readFileAlloc(io, "bin/gt.shim", h.arena.allocator(), .limited(4096))).?;
        try std.testing.expectEqualStrings(try h.path("bin/smith"), sidecar.smith);
        try h.tmp.dir.access(io, "bin/gt.exe", .{});
    }
    try h.tmp.dir.deleteFile(io, "bin/gt.exe");
    try h.expectRun(0, &.{ "shim", "install", "gt" });
    try h.expectRun(0, &.{ "shim", "uninstall", "gt" });
    for ([_][]const u8{ "bin/gt.exe", "bin/gt.shim" }) |sub|
        try std.testing.expectError(error.FileNotFound, h.tmp.dir.access(io, sub, .{}));
    try h.expectRun(1, &.{ "shim", "uninstall", "gt" });
    try h.expectErr("no gt shim at");
}

test "shim by copy leaves alone what it did not write" {
    var h: Harness = undefined;
    try setUpCopy(&h);
    defer tearDownCopy(&h);
    const scoop = "path = \"C:\\gt\\gt.exe\"\n";
    try h.tmp.dir.writeFile(io, .{ .sub_path = "bin/gt.shim", .data = scoop });
    for ([_][]const u8{ "install", "uninstall" }) |sub| {
        try h.expectRun(1, &.{ "shim", sub, "gt", "--dir", try h.path("bin") });
        try h.expectErr("not smith's");
    }
    try std.testing.expectEqualStrings(scoop, try h.tmp.dir.readFileAlloc(io, "bin/gt.shim", h.arena.allocator(), .limited(64)));
    try h.tmp.dir.deleteFile(io, "bin/gt.shim");

    try h.expectRun(0, &.{ "shim", "install", "gt" });
    try h.tmp.dir.writeFile(io, .{ .sub_path = "bin/gt.exe", .data = "the real one, put over smith's" });
    for ([_][]const u8{ "install", "uninstall" }) |sub| {
        try h.expectRun(1, &.{ "shim", sub, "gt", "--dir", try h.path("bin") });
        try h.expectErr("not smith's");
    }
    try h.tmp.dir.access(io, "bin/gt.exe", .{});

    try h.tmp.dir.writeFile(io, .{ .sub_path = "bin/fj.cmd", .data = "" });
    try h.expectRun(1, &.{ "shim", "install", "fj", "--dir", try h.path("mine") });
    try h.expectErr("another fj is installed");
}

test "a copied stand-in starts smith with its arguments and passes the exit code on" {
    var h: Harness = undefined;
    try setUpCopy(&h);
    defer tearDownCopy(&h);
    const got = try h.path("got");
    const smith = try h.script("real", try std.fmt.allocPrint(h.arena.allocator(), "#!/bin/sh\nprintf '%s\\n' \"$@\" > '{s}'\nexit 7\n", .{got}));
    const exe = try h.path("bin/GT.exe");
    try h.tmp.dir.writeFile(io, .{ .sub_path = "bin/GT.shim", .data = try (launcher.Sidecar{ .smith = smith, .copy = &@as([64]u8, @splat('0')) }).text(h.arena.allocator()) });
    try std.testing.expectEqual(7, try launcher.start(&h.ctx, exe, &.{ "issue", "a b", "", "--", "-x" }, .ignore));
    try std.testing.expectEqualStrings("shim\nrun\ngt\n--\nissue\na b\n\n--\n-x\n", try Dir.cwd().readFileAlloc(io, got, h.arena.allocator(), .limited(256)));

    try std.testing.expectEqual(null, try launcher.start(&h.ctx, try h.path("bin/smith"), &.{}, .ignore));
    try std.testing.expectEqual(null, try launcher.start(&h.ctx, try h.path("bin/fj.exe"), &.{}, .ignore));
    for ([_][]const u8{ exe, "/gone/smith" }) |target| {
        try h.tmp.dir.writeFile(io, .{ .sub_path = "bin/GT.shim", .data = try (launcher.Sidecar{ .smith = target, .copy = &@as([64]u8, @splat('0')) }).text(h.arena.allocator()) });
        try std.testing.expectError(error.Reported, launcher.start(&h.ctx, exe, &.{}, .ignore));
    }
}

test "shim leaves a live link to a different smith executable alone" {
    var h: Harness = undefined;
    try setUp(&h);
    defer h.deinit();
    try h.tmp.dir.createDirPath(io, "other");
    const path = try h.script("other/smith", "#!/bin/sh\n");
    try h.tmp.dir.symLink(io, path, "bin/gt", .{});
    try h.expectRun(1, &.{ "shim", "install", "gt", "--force" });
    try h.expectRun(1, &.{ "shim", "uninstall", "gt", "--dir", try h.path("bin") });
    try std.testing.expectEqualStrings(path, try linkTarget(&h, "bin/gt"));
}
