const std = @import("std");
const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const options = b.addOptions();
    const version = b.option([]const u8, "version", "Version to report (default: build.zig.zon's)") orelse zon.version;
    options.addOption([]const u8, "version", version);

    const exe = b.addExecutable(.{
        .name = "smith",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .debug) null else true,
            .imports = &.{
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
    });
    if (target.result.os.tag == .linux) exe.pie = true;
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run smith").dependOn(&run_cmd.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only the tests whose name contains this") orelse &.{};
    const unit_tests = b.addTest(.{ .root_module = exe.root_module, .filters = filters });
    unit_tests.pie = exe.pie;
    const tests = b.addRunArtifact(unit_tests);
    b.step("test", "Run unit tests").dependOn(&tests.step);
    b.step("test-exe", "Install the test binary to zig-out/bin, to run on another machine").dependOn(&b.addInstallArtifact(unit_tests, .{}).step);

    // kcov cannot map the self-hosted backend's debug info to the sources.
    const coverage_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = .debug,
            .imports = &.{
                .{ .name = "build_options", .module = options.createModule() },
            },
        }),
        .filters = filters,
        .use_llvm = true,
    });
    const kcov = b.addSystemCommand(&.{
        "sh",       "-ec",
        \\kcov --include-path="$PWD/src" --exclude-path="$PWD/src/tests,$PWD/src/testing" "$1" "$2"
        \\cp "$1/test/coverage.json" "$1/coverage.json"
        ,
        "coverage",
    });
    const report = kcov.addOutputDirectoryArg2("coverage", .{});
    kcov.addArtifactArg2(coverage_tests, .{});
    const install_report = b.addInstallDirectory(.{
        .source_dir = report,
        .install_dir = .prefix,
        .install_subdir = "coverage",
    });
    b.step("coverage", "Run the unit tests under kcov into zig-out/coverage").dependOn(&install_report.step);
}
