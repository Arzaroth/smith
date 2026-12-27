const std = @import("std");
const Io = std.Io;
const app = @import("app.zig");
const term = @import("term.zig");
const platform = @import("platform.zig");
const Ctx = @import("Ctx.zig");
const relro = @import("relro.zig");
const Tool = @import("shim/Tool.zig");
const launcher = @import("shim/launcher.zig");

pub fn main(init: std.process.Init) !u8 {
    relro.protect();
    const alloc = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(alloc);

    var stdout_buffer: [16 * 1024]u8 = undefined;
    var stdout_writer: Io.File.Writer = .initStreaming(.stdout(), io, &stdout_buffer);
    var stderr_buffer: [4096]u8 = undefined;
    var stderr_writer: Io.File.Writer = .initStreaming(.stderr(), io, &stderr_buffer);

    var http: std.http.Client = .{ .allocator = alloc, .io = io };
    http.initDefaultProxies(alloc, init.environ_map) catch {};

    platform.enableColor(Io.File.stdout());
    platform.enableColor(Io.File.stderr());
    const stdout_tty = Io.File.stdout().isTty(io) catch false;
    var scrub_buffer: [4096]u8 = undefined;
    var scrubber: term.Scrubber = .init(&stderr_writer.interface, &scrub_buffer);
    const stderr_tty = Io.File.stderr().isTty(io) catch false;
    var ctx: Ctx = .{
        .alloc = alloc,
        .io = io,
        .env = init.environ_map,
        .out = &stdout_writer.interface,
        .stdout_file = &stdout_writer,
        .err = if (stderr_tty) &scrubber.interface else &stderr_writer.interface,
        .stdout_tty = stdout_tty,
        .stdin_tty = Io.File.stdin().isTty(io) catch false,
        .color = term.useColor(init.environ_map, stdout_tty),
        .now = Io.Clock.real.now(io).toSeconds(),
        .http = &http,
    };
    if (standIn(&ctx, argv)) |code| return code;
    if (argv.len > 0) if (Tool.called(argv[0])) |tool| return tool.run(&ctx, argv[1..]);
    return app.run(&ctx, argv[1..]);
}

/// Hands over to the smith a copied stand-in names; null for anything else.
fn standIn(ctx: *Ctx, argv: []const []const u8) ?u8 {
    if (argv.len == 0 or Tool.called(argv[0]) == null) return null;
    const exe = std.process.executablePathAlloc(ctx.io, ctx.alloc) catch return null;
    return launcher.start(ctx, exe, argv[1..], .inherit) catch |e| app.finish(ctx, e, 1, 1);
}

fn refAll(comptime T: type) void {
    inline for (comptime std.meta.declarations(T)) |d| {
        const v = @field(T, d);
        if (@TypeOf(v) == type) {
            switch (@typeInfo(v)) {
                .@"struct", .@"enum", .@"union" => refAll(v),
                else => {},
            }
        } else {
            _ = &v;
        }
    }
}

test {
    refAll(@import("cli.zig"));
    refAll(@import("relro.zig"));
    refAll(@import("config.zig"));
    refAll(@import("api.zig"));
    refAll(@import("Ctx.zig"));
    refAll(@import("term.zig"));
    refAll(@import("git.zig"));
    refAll(@import("repo.zig"));
    refAll(@import("state.zig"));
    refAll(@import("cmd/stack.zig"));
    refAll(@import("types.zig"));
    refAll(@import("caps.zig"));
    refAll(@import("oauth.zig"));
    refAll(@import("dotenv.zig"));
    refAll(@import("webhook.zig"));
    refAll(@import("wiki.zig"));
    refAll(@import("yaml.zig"));
    refAll(@import("unpack.zig"));
    refAll(@import("actions.zig"));
    refAll(@import("tracking.zig"));
    refAll(@import("packages.zig"));
    refAll(@import("template.zig"));
    refAll(@import("settings.zig"));
    refAll(@import("keyring.zig"));
    refAll(@import("localtime.zig"));
    refAll(@import("platform.zig"));
    refAll(app);
    refAll(Tool);
    refAll(@import("shim/surface.zig"));
    refAll(@import("shim/output.zig"));
    refAll(@import("shim/shape.zig"));
    refAll(@import("shim/gt.zig"));
    refAll(@import("shim/gt_target.zig"));
    refAll(@import("shim/gt_shapes.zig"));
    refAll(@import("shim/gt_common.zig"));
    refAll(@import("shim/gt_api.zig"));
    refAll(@import("shim/gt_read.zig"));
    refAll(@import("shim/gt_select.zig"));
    refAll(@import("shim/fj_common.zig"));
    refAll(@import("shim/gt_issue.zig"));
    refAll(@import("shim/gt_discussion.zig"));
    refAll(@import("shim/gt_label.zig"));
    refAll(@import("shim/gt_metadata.zig"));
    refAll(@import("shim/gt_milestone.zig"));
    refAll(@import("shim/gt_pull.zig"));
    refAll(@import("capabilities.zig"));
    refAll(@import("shim/gt_project.zig"));
    refAll(@import("shim/gt_review.zig"));
    refAll(@import("shim/gt_search.zig"));
    refAll(@import("shim/gt_checkout.zig"));
    refAll(@import("shim/gt_backport.zig"));
    refAll(@import("shim/gt_repo.zig"));
    refAll(@import("shim/gt_repo_git.zig"));
    refAll(@import("shim/gt_repo_create.zig"));
    refAll(@import("shim/gt_branch.zig"));
    refAll(@import("shim/gt_commit.zig"));
    refAll(@import("shim/gt_tag.zig"));
    refAll(@import("shim/gt_release.zig"));
    refAll(@import("shim/gt_accounts.zig"));
    refAll(@import("shim/gt_org.zig"));
    refAll(@import("shim/gt_admin.zig"));
    refAll(@import("shim/gt_user.zig"));
    refAll(@import("shim/gt_keys.zig"));
    refAll(@import("shim/gt_notification.zig"));
    refAll(@import("shim/gt_time.zig"));
    refAll(@import("shim/gt_package.zig"));
    refAll(@import("shim/gt_run.zig"));
    refAll(@import("shim/gt_actions.zig"));
    refAll(@import("shim/gt_artifact.zig"));
    refAll(@import("shim/gt_workflow.zig"));
    refAll(@import("shim/gt_runner.zig"));
    refAll(@import("shim/gt_scope.zig"));
    refAll(@import("shim/gt_secret.zig"));
    refAll(@import("shim/gt_webhook.zig"));
    refAll(@import("shim/gt_wiki.zig"));
    refAll(@import("shim/gt_local.zig"));
    refAll(@import("shim/fj_issue.zig"));
    refAll(@import("shim/fj_form.zig"));
    refAll(@import("shim/regex.zig"));
    refAll(@import("shim/yaml.zig"));
    refAll(@import("shim/fj_pull.zig"));
    refAll(@import("shim/fj_repo.zig"));
    refAll(@import("shim/fj_release.zig"));
    refAll(@import("shim/fj_wiki.zig"));
    refAll(@import("shim/fj_actions.zig"));
    refAll(@import("shim/fj_local.zig"));
    refAll(@import("shim/fj_org.zig"));
    refAll(@import("shim/fj_parts.zig"));
    refAll(@import("shim/launcher.zig"));
    refAll(@import("shim/fj_user.zig"));
    refAll(@import("shim/fj.zig"));
    refAll(@import("glab/shapes.zig"));
    refAll(@import("glab/note.zig"));
    refAll(@import("glab/mr.zig"));
    refAll(@import("glab/issue.zig"));
    refAll(@import("glab/common.zig"));
    refAll(@import("glab/glab.zig"));
    refAll(@import("glab/registry.zig"));
    refAll(@import("glab/local.zig"));
    refAll(@import("glab/keys.zig"));
    refAll(@import("glab/variables.zig"));
    refAll(@import("glab/catalog.zig"));
    refAll(@import("glab/project.zig"));
    refAll(@import("glab/ci.zig"));
    refAll(@import("glab/reports.zig"));
}

test {
    _ = @import("tests/smoke_test.zig");
    _ = @import("tests/auth_test.zig");
    _ = @import("tests/issue_test.zig");
    _ = @import("tests/discussion_test.zig");
    _ = @import("tests/branch_test.zig");
    _ = @import("tests/time_test.zig");
    _ = @import("tests/tag_test.zig");
    _ = @import("tests/commit_test.zig");
    _ = @import("tests/repo_test.zig");
    _ = @import("tests/pr_test.zig");
    _ = @import("tests/run_test.zig");
    _ = @import("tests/tools_test.zig");
    _ = @import("tests/login_test.zig");
    _ = @import("tests/gitauth_test.zig");
    _ = @import("tests/hosts_test.zig");
    _ = @import("tests/release_test.zig");
    _ = @import("tests/planning_test.zig");
    _ = @import("tests/actions_test.zig");
    _ = @import("tests/account_test.zig");
    _ = @import("tests/runner_test.zig");
    _ = @import("tests/webhook_test.zig");
    _ = @import("tests/wiki_test.zig");
    _ = @import("tests/user_test.zig");
    _ = @import("tests/settings_test.zig");
    _ = @import("tests/keyring_test.zig");
    _ = @import("tests/core_test.zig");
    _ = @import("tests/shim_gt_test.zig");
    _ = @import("tests/shim_gt_api_test.zig");
    _ = @import("tests/glab_test.zig");
    _ = @import("tests/stack_test.zig");
    _ = @import("tests/shim_gt_read_test.zig");
    _ = @import("tests/shim_gt_select_test.zig");
    _ = @import("tests/shim_fj_test.zig");
    _ = @import("tests/shim_gt_issue_test.zig");
    _ = @import("tests/shim_gt_discussion_test.zig");
    _ = @import("tests/shim_gt_label_test.zig");
    _ = @import("tests/shim_gt_milestone_test.zig");
    _ = @import("tests/shim_gt_pull_test.zig");
    _ = @import("tests/shim_gt_project_test.zig");
    _ = @import("tests/shim_gt_review_test.zig");
    _ = @import("tests/shim_gt_search_test.zig");
    _ = @import("tests/shim_gt_checkout_test.zig");
    _ = @import("tests/shim_gt_repo_test.zig");
    _ = @import("tests/shim_gt_branch_test.zig");
    _ = @import("tests/shim_gt_commit_test.zig");
    _ = @import("tests/shim_gt_tag_test.zig");
    _ = @import("tests/shim_gt_release_test.zig");
    _ = @import("tests/shim_gt_org_test.zig");
    _ = @import("tests/shim_gt_admin_test.zig");
    _ = @import("tests/shim_gt_user_test.zig");
    _ = @import("tests/shim_gt_notification_test.zig");
    _ = @import("tests/shim_gt_time_test.zig");
    _ = @import("tests/shim_gt_package_test.zig");
    _ = @import("tests/shim_gt_run_test.zig");
    _ = @import("tests/shim_gt_runner_test.zig");
    _ = @import("tests/shim_gt_secret_test.zig");
    _ = @import("tests/shim_gt_webhook_test.zig");
    _ = @import("tests/shim_gt_wiki_test.zig");
    _ = @import("tests/shim_gt_local_test.zig");
    _ = @import("tests/shim_fj_issue_test.zig");
    _ = @import("tests/shim_fj_pull_test.zig");
    _ = @import("tests/shim_fj_repo_test.zig");
    _ = @import("tests/shim_fj_release_test.zig");
    _ = @import("tests/shim_fj_wiki_test.zig");
    _ = @import("tests/shim_fj_actions_test.zig");
    _ = @import("tests/shim_fj_local_test.zig");
    _ = @import("tests/shim_fj_org_test.zig");
    _ = @import("tests/shim_fj_user_test.zig");
    _ = @import("tests/shim_test.zig");
    _ = @import("tests/shared_test.zig");
}
