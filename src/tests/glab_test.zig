const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const Tool = @import("../shim/Tool.zig");
const expect = std.testing.expect;
const equal = std.testing.expectEqual;
const root = "/api/v1/repos/o/r";
const pr = root ++ "/pulls/7";
const pull =
    \\{"id":91,"number":7,"title":"Fix","state":"open","html_url":"url","head":{"ref":"fix","sha":"abcdef1234"},"base":{"ref":"main","sha":"1234567890"},"user":{"login":"dev"}}
;
const issue = root ++ "/issues/4";
const ticket =
    \\{"id":44,"number":4,"title":"Bug","state":"open","html_url":"link","user":{"login":"me"}}
;

fn body(h: *Harness, method: std.http.Method, path: []const u8, needle: []const u8) !void {
    const data = h.mock.lastBody(method, path) orelse return error.MissingRequest;
    if (std.mem.indexOf(u8, data, needle) == null) {
        std.debug.print("expected {s} in {s}\n", .{ needle, data });
        return error.WrongPayload;
    }
}

test "glab is an opt-in mode and cannot be installed as a shim" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try expect(Tool.byName("glab") == null);
    try expect(Tool.called("/bin/glab.exe") == null);
    try h.expectRun(1, &.{ "shim", "run", "glab", "--", "mr", "list" });
    try h.expectRun(1, &.{ "shim", "install", "glab" });
    try h.expectRun(1, &.{ "glab", "mr", "list" });
    try h.expectRun(0, &.{ "--mode", "glab", "version" });
    try h.expectOut("glab 1.141.0");
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "new", "--help" });
    try h.expectOut("-d, --description");
    try h.expectOut("-b, --target-branch");
    try h.expectRun(0, &.{ "pr", "create", "--help" });
    try h.expectOut("--draft");
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "create", "--create-source-branch", "-R", "o/r" });
    try h.expectErr("--create-source-branch");
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "note", "create", "--internal" });
    try h.expectErr("--internal");
    try equal(0, h.mock.requests.items.len);
}

test "glab mr create interprets -b and -d before creating a pull and requesting reviewers" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = root ++ "/pulls", .status = 201, .body = pull },
        .{ .method = .POST, .path = pr ++ "/requested_reviewers", .status = 201, .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "-R", "o/r", "new", "-sfix", "-b", "main", "-t", "Fix", "-d", "details", "--reviewer", "dev", "--yes" });
    try h.expectOut("url\n");
    try body(&h, .POST, root ++ "/pulls", "\"base\":\"main\"");
    try body(&h, .POST, root ++ "/pulls", "\"body\":\"details\"");
    try body(&h, .POST, root ++ "/pulls", "\"title\":\"Fix\"");
    try body(&h, .POST, pr ++ "/requested_reviewers", "[\"dev\"]");
}

test "glab mr list filters before paging and keeps glab field names" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/pulls", .query = "state=all", .body = "[{\"state\":\"closed\",\"number\":1}," ++ pull ++ "]" },
        .{ .path = pr, .body = pull },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "ls", "-R", "o/r", "-A", "-P1", "--author", "dev", "-Fjson" });
    try h.expectOut("\"iid\":7");
    try h.expectOut("\"source_branch\":\"fix\"");
    try h.expectOut("\"username\":\"dev\"");
    try h.expectOut("\"state\":\"opened\"");
    try expect(std.mem.indexOf(u8, h.stdout(), "\"iid\":1") == null);
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "show", "!7", "-R", "o/r", "-F", "json" });
    try h.expectOut("\"web_url\":\"url\"");
}

test "glab mr merge guards the head and uses -m for the commit message" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/commits/abcdef1234/status", .body = "{\"total_count\":1,\"state\":\"pending\"}" },
        .{ .path = pr ++ "/merge", .method = .POST, .status = 201 },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "merge", "7", "-R", "o/r", "--sha", "badbeef", "-y" });
    try equal(0, h.mock.count(.POST, pr ++ "/merge"));
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "merge", "7", "-R", "o/r", "--sha", "abcdef1", "-m", "Fix\nDetails", "-sdy" });
    try body(&h, .POST, pr ++ "/merge", "\"Do\":\"squash\"");
    try body(&h, .POST, pr ++ "/merge", "\"MergeTitleField\":\"Fix\"");
    try body(&h, .POST, pr ++ "/merge", "\"MergeMessageField\":\"Details\"");
    try body(&h, .POST, pr ++ "/merge", "\"head_commit_id\":\"abcdef1234\"");
    try body(&h, .POST, pr ++ "/merge", "\"merge_when_checks_succeed\":true");
    try body(&h, .POST, pr ++ "/merge", "\"delete_branch_after_merge\":true");
}

test "glab mr note keeps unique notes and posts inline comments at the selected head" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/issues/7/comments", .body = "[{\"body\":\"already\",\"html_url\":\"here\"}]" },
        .{ .method = .POST, .path = pr ++ "/reviews", .body = "{\"id\":12}" },
        .{ .path = pr ++ "/reviews/12/comments", .body = "[{\"html_url\":\"there\"}]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "note", "7", "-R", "o/r", "-m", "already", "--unique" });
    try h.expectOut("here");
    try equal(0, h.mock.count(.POST, root ++ "/issues/7/comments"));
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "note", "create", "7", "-R", "o/r", "--file", "a", "--line", "8", "-m", "change" });
    try body(&h, .POST, pr ++ "/reviews", "\"new_position\":8");
    try body(&h, .POST, pr ++ "/reviews", "\"commit_id\":\"abcdef1234\"");
    try h.expectOut("there");
}

test "glab issue view and update distinguish issues from pulls" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = issue, .body = ticket },
        .{ .path = issue, .method = .PATCH, .body = ticket },
        .{ .path = root ++ "/issues/7", .body = "{\"pull_request\":{}}" },
        .{ .path = issue ++ "/comments", .method = .POST, .body = "{\"html_url\":\"note\"}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "view", "#4", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"iid\":4");
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "update", "4", "-R", "o/r", "-d", "new", "--due-date", "2026-12-31" });
    try body(&h, .PATCH, issue, "\"body\":\"new\"");
    try body(&h, .PATCH, issue, "2026-12-31");
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "note", "4", "-R", "o/r", "-m", "hello" });
    try body(&h, .POST, issue ++ "/comments", "\"body\":\"hello\"");
    try h.expectRun(1, &.{ "--mode", "glab", "issue", "delete", "7", "-R", "o/r" });
    try equal(0, h.mock.count(.DELETE, root ++ "/issues/7"));
}

test "glab ci translates statuses and follows job names in one pipeline" {
    const runs = root ++ "/actions/runs";
    const run = "{\"id\":9,\"status\":\"failure\",\"prettyref\":\"main\",\"event\":\"pull_request\"}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runs, .query = "ref=refs%2Fheads%2Fmain", .body = "{\"workflow_runs\":[" ++ run ++ "]}" },
        .{ .path = runs ++ "/9", .body = run },
        .{ .path = runs ++ "/9/jobs", .body = "[{\"id\":3,\"name\":\"check\",\"status\":\"cancelled\"}]" },
        .{ .path = root ++ "/actions/jobs/3/logs", .body = "done\n" },
        .{ .path = runs ++ "/9/cancel", .method = .POST, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "pipeline", "list", "-R", "o/r", "--ref", "main", "--status", "failed", "-Fjson" });
    try h.expectOut("\"source\":\"merge_request_event\"");
    try h.expectRun(0, &.{ "--mode", "glab", "ci", "get", "-R", "o/r", "--pipeline-id", "9", "-Fjson" });
    try h.expectOut("\"status\":\"canceled\"");
    try h.expectRun(0, &.{ "--mode", "glab", "ci", "trace", "check", "-R", "o/r", "--pipeline-id", "9" });
    try h.expectOut("done");
    try h.expectRun(0, &.{ "--mode", "glab", "ci", "cancel", "pipeline", "9", "--dry-run", "-R", "o/r" });
    try h.expectOut("/actions/runs/9/cancel");
    try equal(0, h.mock.count(.POST, runs ++ "/9/cancel"));
    try h.expectRun(0, &.{ "--mode", "glab", "ci", "cancel", "pipeline", "9", "-R", "o/r" });
    try equal(1, h.mock.count(.POST, runs ++ "/9/cancel"));
}

test "glab accounts for every runnable command and offers only supported flags" {
    const tool = &@import("../glab/glab.zig").tool;
    try equal(0, tool.pending());
    try equal(156, tool.answers.len);
    try equal(338, tool.grammar.surface.commands.len);
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "help", "mr", "create" });
    try h.expectOut("glab mr create [flags]");
    try h.expectOut("--target-branch");
    try expect(std.mem.indexOf(u8, h.stdout(), "--create-source-branch") == null);
    try expect(std.mem.indexOf(u8, h.stdout(), "--squash-before-merge") == null);
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "create", "--squash-before-merge" });
    try h.expectErr("--squash to `smith --mode glab mr merge`");
    try h.expectRun(0, &.{ "--mode", "glab", "completion", "-s", "bash" });
    try h.expectOut("--target-branch");
    try h.expectRun(0, &.{ "--mode", "glab", "completion", "fish" });
    try h.expectOut("mr create");
    try h.expectRun(0, &.{ "--mode", "glab", "alias", "set", "mine", "mr list --mine" });
    try h.expectRun(0, &.{ "--mode", "glab", "mine", "--help" });
    try h.expectOut("--mine");
    try equal(0, h.mock.requests.items.len);
}

test "glab mr fill respects a disabled push and refuses extra push destinations" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = root ++ "/pulls", .status = 201, .body = pull },
    }, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "update-ref", "refs/remotes/origin/main", "HEAD" });
    try h.git(&.{ "-C", "work", "switch", "-c", "topic" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "New topic" });
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "create", "-b", "main", "-s", "topic", "--fill", "--push=false", "-y" });
    try body(&h, .POST, root ++ "/pulls", "\"title\":\"New topic\"");
    for ([_][]const u8{ "/o/r.git", "/o/other.git" }) |suffix| {
        const url = try std.mem.concat(h.ctx.alloc, u8, &.{ try h.base(), suffix });
        try h.git(&.{ "-C", "work", "remote", "set-url", "--add", "--push", "origin", url });
    }
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "create", "-b", "main", "--fill", "--push", "-y" });
    try h.expectErr("must push only");
    try h.git(&.{ "-C", "work", "config", "--replace-all", "remote.origin.pushurl", "git@127.0.0.1:archive/o/r.git" });
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "create", "-b", "main", "--fill", "--push", "-y" });
    try h.expectErr("must push only");
    try equal(1, h.mock.requests.items.len);
}

test "glab rejects URLs for another project or kind before making a change" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const wrong = try std.mem.concat(h.ctx.alloc, u8, &.{ try h.base(), "/o/other/pulls/7" });
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "close", wrong, "-R", "o/r" });
    try h.expectErr("disagree");
    try h.expectRun(1, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "bug", "--linked-mr", wrong, "-y" });
    try h.expectErr("disagree");
    try h.expectRun(1, &.{ "--mode", "glab", "issue", "delete", wrong, "-R", "o/r" });
    try equal(0, h.mock.requests.items.len);
}

test "glab mr revoke dismisses only the caller's approval without deleting comments" {
    const reviews = pr ++ "/reviews";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = reviews, .body =
        \\[{"id":2,"state":"APPROVED","user":{"login":"dev"}},{"id":3,"state":"APPROVED","user":{"login":"me"},"body":"keep this"}]
        },
        .{ .method = .POST, .path = reviews ++ "/3/dismissals", .body = "{}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "revoke", "7", "-R", "o/r" });
    try equal(1, h.mock.count(.POST, reviews ++ "/3/dismissals"));
    try equal(0, h.mock.count(.DELETE, reviews ++ "/3"));
    try equal(0, h.mock.count(.POST, reviews ++ "/2/dismissals"));
}

test "glab repo create is private by default and updates honor explicit false" {
    const project =
        \\{"id":1,"name":"r","full_name":"o/r","html_url":"here","private":true,"default_branch":"main"}
    ;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = "/api/v1/user/repos", .status = 201, .body = project },
        .{ .method = .PATCH, .path = root, .body = project },
        .{ .path = root, .body = project },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "create", "sample", "--skipGitInit", "--readme" });
    try body(&h, .POST, "/api/v1/user/repos", "\"auto_init\":true");
    try body(&h, .POST, "/api/v1/user/repos", "\"private\":true");
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "update", "o/r", "--archive=false" });
    try body(&h, .PATCH, root, "\"archived\":false");
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "view", "o/r", "-Fjson" });
    try h.expectOut("\"path_with_namespace\":\"o/r\"");
}

test "glab milestones, releases and labels translate state and names" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/milestones/3", .method = .PATCH, .body = "{}" },
        .{ .path = root ++ "/releases/tags/v1", .body = "{\"id\":2,\"name\":\"One\",\"tag_name\":\"v1\",\"body\":\"details\"}" },
        .{ .path = root ++ "/labels", .method = .POST, .status = 201, .body = "{\"id\":4,\"name\":\"bug\",\"color\":\"ff0000\"}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "milestone", "edit", "3", "-R", "o/r", "--state", "close" });
    try body(&h, .PATCH, root ++ "/milestones/3", "\"state\":\"closed\"");
    try h.expectRun(0, &.{ "--mode", "glab", "release", "view", "v1", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"description\":\"details\"");
    try h.expectRun(0, &.{ "--mode", "glab", "label", "create", "-R", "o/r", "--name", "bug", "--color", "ff0000" });
    try body(&h, .POST, root ++ "/labels", "\"name\":\"bug\"");
}

test "glab variable import checks protection before writing and export quotes values" {
    const base = root ++ "/actions/variables";
    const item = base ++ "/KEY";
    const value = "{\"name\":\"KEY\",\"data\":\"it's here\"}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = item, .method = .POST, .status = 201 },
        .{ .path = item, .method = .PUT, .status = 204 },
        .{ .path = item, .body = value },
        .{ .path = base, .body = "[" ++ value ++ "]" },
    }, .{});
    defer h.deinit();
    h.ctx.stdin_data =
        \\[{"key":"KEY","value":"1"},{"key":"PRIVATE","value":"2","protected":true}]
    ;
    try h.expectRun(1, &.{ "--mode", "glab", "variable", "import", "-R", "o/r" });
    try h.expectErr("cannot preserve");
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "variable", "set", "KEY", "value", "-R", "o/r" });
    try body(&h, .POST, item, "\"value\":\"value\"");
    try h.expectRun(0, &.{ "--mode", "glab", "variable", "update", "KEY", "new", "-R", "o/r" });
    try body(&h, .PUT, item, "\"value\":\"new\"");
    try h.expectRun(0, &.{ "--mode", "glab", "variable", "get", "KEY", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"key\":\"KEY\"");
    try h.expectRun(0, &.{ "--mode", "glab", "variable", "export", "-R", "o/r", "-Fexport" });
    try h.expectOut("export KEY='it'\\''s here'");
}

test "glab scopes packages, runners and deploy keys to the project" {
    const pkg = "/api/v1/packages/o/generic/name/1";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pkg, .body = "{\"repository\":{\"full_name\":\"o/other\"}}" },
        .{ .path = root ++ "/actions/runners", .body = "[{\"id\":7,\"name\":\"linux\"}]" },
        .{ .path = root ++ "/keys", .body = "[{\"id\":1,\"read_only\":true}]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "packages", "delete", "-R", "o/r", "--name", "name", "--version", "1", "--yes" });
    try h.expectErr("not linked");
    try equal(0, h.mock.count(.DELETE, pkg));
    try h.expectRun(0, &.{ "--mode", "glab", "runner", "list", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"name\":\"linux\"");
    try h.expectRun(0, &.{ "--mode", "glab", "deploy-key", "list", "-R", "o/r", "-Fjson" });
    try h.expectOut("\"can_push\":false");
}

test "glab auth status excludes credentials and api accepts Forgejo paths" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" },
        .{ .method = .POST, .path = root ++ "/issues", .body = ticket, .status = 201 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "auth", "status", "-Fjson" });
    try h.expectOut("\"user\":\"me\"");
    try expect(std.mem.indexOf(u8, h.stdout(), "t0ken") == null);
    try h.expectRun(0, &.{ "--mode", "glab", "api", "repos/o/r/issues", "-f", "title=Bug", "-F", "closed=false" });
    try body(&h, .POST, root ++ "/issues", "\"closed\":false");
    try body(&h, .POST, root ++ "/issues", "\"title\":\"Bug\"");
}

test "glab schedules a new merge request at the created head and rejects drafts up front" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = root ++ "/pulls", .status = 201, .body = pull },
        .{ .path = root, .body = "{\"default_merge_style\":\"squash\"}" },
        .{ .method = .POST, .path = pr ++ "/merge", .status = 201 },
    }, .{});
    defer h.deinit();
    const create = [_][]const u8{ "--mode", "glab", "mr", "create", "-R", "o/r", "-sfix", "-bmain", "-tFix", "--auto-merge", "-y" };
    try h.expectRun(1, &(create ++ [_][]const u8{"--draft"}));
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &create);
    try body(&h, .POST, pr ++ "/merge", "\"head_commit_id\":\"abcdef1234\"");
    try body(&h, .POST, pr ++ "/merge", "\"Do\":\"squash\"");
    try body(&h, .POST, pr ++ "/merge", "\"merge_when_checks_succeed\":true");
    try h.expectOut("Will auto-merge");
}

test "glab mode persists and a leading override changes one invocation only" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try std.testing.expectEqualStrings("gh\n", h.stdout());
    try h.expectRun(0, &.{"--help"});
    try h.expectOut("--mode gh|glab");
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try h.expectRun(0, &.{ "mr", "create", "--help" });
    try h.expectOut("-d, --description");
    try h.expectRun(0, &.{ "--mode=gh", "pr", "create", "--help" });
    try h.expectOut("-d, --draft");
    try h.expectRun(0, &.{ "config", "list" });
    try h.expectOut("mode=glab\n");
    try h.expectRun(0, &.{ "--mode", "gh", "config", "get", "mode" });
    try std.testing.expectEqualStrings("glab\n", h.stdout());
    try h.expectRun(0, &.{ "help", "mr", "merge" });
    try h.expectOut("smith --mode glab mr merge");
    try h.expectRun(0, &.{ "shim", "run", "fj", "--", "version" });
    try h.expectOut("fj v");
    try h.expectRun(0, &.{ "config", "unset", "mode" });
    try h.expectRun(0, &.{ "pr", "list", "--help" });
    try h.expectRun(1, &.{ "mr", "list" });
    try h.expectRun(0, &.{ "--mode=glab", "config", "set", "mode", "gh" });
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try std.testing.expectEqualStrings("gh\n", h.stdout());
    try equal(0, h.mock.requests.items.len);
}

test "glab mode from config.zon picks the issue parser before interpreting flags" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .method = .POST, .path = root ++ "/issues", .body = ticket, .status = 201 },
    }, .{});
    defer h.deinit();
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/config.zon", .data = ".{ .mode = .glab }" });
    try h.expectRun(0, &.{ "issue", "create", "-t", "Bug", "-d", "--mode=gh", "-R", "o/r", "-y" });
    try body(&h, .POST, root ++ "/issues", "\"body\":\"--mode=gh\"");
    try h.expectRun(0, &.{ "--mode", "gh", "issue", "create", "--help" });
    try h.expectOut("--body");
    try h.expectRun(0, &.{ "issue", "create", "--help" });
    try h.expectOut("--description");
    try h.expectRun(0, &.{ "config", "set", "mode", "gh" });
    try h.expectRun(0, &.{ "issue", "create", "--help" });
    try h.expectOut("--body");
    try equal(1, h.mock.requests.items.len);
}

test "glab and gh aliases are independent and cannot change the active mode" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "alias", "set", "open", "pr create" });
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try h.expectRun(0, &.{ "alias", "set", "open", "mr create" });
    try h.expectRun(0, &.{ "open", "--help" });
    try h.expectOut("-d, --description");
    try h.expectRun(0, &.{ "--mode", "gh", "open", "--help" });
    try h.expectOut("-d, --draft");
    try h.expectRun(1, &.{ "alias", "set", "mr", "issue list" });
    try h.expectRun(1, &.{ "alias", "set", "switch", "--mode gh pr list" });
    try h.expectRun(0, &.{ "alias", "delete", "open" });
    try h.expectRun(0, &.{ "--mode=gh", "alias", "list" });
    try h.expectOut("open:\tpr create");
    try equal(0, h.mock.requests.items.len);
}

test "glab and gh mode selection rejects mistakes before executing commands" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(1, &.{"--mode"});
    try h.expectErr("gh or glab");
    try h.expectRun(1, &.{ "--mode=", "issue", "list" });
    try h.expectRun(1, &.{ "--mode", "gitlab", "issue", "list" });
    try h.expectRun(1, &.{ "--mode=gh", "--mode", "glab", "mr", "list" });
    try h.expectRun(1, &.{ "config", "set", "mode", "gitlab" });
    try h.expectErr("mode must be gh or glab");
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try std.testing.expectEqualStrings("gh\n", h.stdout());
    try equal(0, h.mock.requests.items.len);
}

test "glab completions stay on smith and include overrides in both directions" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "completion", "bash" });
    try h.expectOut("_smith_subs[\"smith@glab mr\"]");
    try h.expectOut("_smith_values[\"smith@glab mr\"]=\" --repo -R \"");
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try h.expectRun(0, &.{ "completion", "-s", "bash" });
    try h.expectOut("_smith_subs[\"smith mr\"]");
    try h.expectOut("_smith_values[\"smith mr\"]=\" --repo -R \"");
    try h.expectOut("_smith_values[\"smith config\"]=\" \"");
    try h.expectOut("_smith_subs[\"smith@gh pr\"]");
    try h.expectOut("complete -o default -F _smith smith");
    try h.expectRun(0, &.{ "completion", "fish" });
    try h.expectOut("-l mode -r -a 'gh glab'");
    try h.expectOut("@gh pr create");
    try h.expectOut("\"mr:--repo\" \"mr:-R\"");
    try expect(std.mem.indexOf(u8, h.stdout(), "config:--global") == null);
}

test "glab work items paginate issues, return glab JSON and guard other types" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/issues", .body = "[" ++ ticket ++ ",{\"pull_request\":{}},{\"number\":3,\"state\":\"open\"}]" },
        .{ .path = issue, .body = ticket },
        .{ .path = root ++ "/issues", .method = .POST, .body = ticket },
        .{ .path = issue, .method = .PATCH, .body = ticket },
        .{ .path = issue, .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "work-items", "create", "-R", "o/r", "--type", "epic", "-t", "Bug" });
    try h.expectRun(1, &.{ "--mode", "glab", "work-items", "list", "-R", "o/r", "--type", "issue,task" });
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "work-items", "list", "-R", "o/r", "--type", "issue", "--per-page", "1", "-Fjson" });
    try h.expectOut("\"next_cursor\":\"1\"");
    try h.expectOut("\"iid\":\"4\"");
    try h.expectRun(0, &.{ "--mode", "glab", "work-items", "list", "-R", "o/r", "--after", "1", "-Fjson" });
    try h.expectOut("\"iid\":\"3\"");
    try h.expectOut("\"has_next\":false");
    try h.expectRun(0, &.{ "--mode", "glab", "work-items", "create", "-R", "o/r", "--type", "issue", "--title", "Bug", "-Fjson" });
    try h.expectOut("\"workItemType\":{\"name\":\"Issue\"}");
    try h.expectRun(0, &.{ "--mode", "glab", "work-items", "update", "4", "-R", "o/r", "--duedate", "2026-10-12", "-Fjson" });
    try body(&h, .PATCH, issue, "2026-10-12T23:59:59Z");
    try h.expectRun(0, &.{ "--mode", "glab", "work-items", "delete", "4", "-R", "o/r", "-Fjson" });
    try h.expectOut("{\"deleted_work_item_id\":4}");
}

test "glab issue time is validated before creation and stored in seconds" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/issues", .method = .POST, .body = ticket },
        .{ .path = issue, .body = ticket },
        .{ .path = issue ++ "/times", .method = .POST, .body = "{}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "Bug", "--time-spent", "-10m" });
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "Bug", "--time-spent", "1h20m" });
    try body(&h, .POST, issue ++ "/times", "\"time\":4800");
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "update", "4", "-R", "o/r", "--spend", "30m" });
    try body(&h, .POST, issue ++ "/times", "\"time\":1800");
}

test "glab aggregates contributors before sorting and paging" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = root ++ "/commits", .body =
        \\[{"commit":{"author":{"name":"A","email":"a"}}},{"commit":{"author":{"name":"B","email":"b"}}},{"commit":{"author":{"name":"B","email":"b"}}}]
    }}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "contributors", "-R", "o/r", "-P1", "-Fjson" });
    try h.expectOut("[{\"name\":\"B\",\"email\":\"b\",\"commits\":2}]");
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "users", "-R", "o/r", "-P1", "--order", "name", "--sort", "asc" });
    try h.expectOut("A\ta\t1");
}

test "glab time reports include the last day and filter the user" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = root ++ "/times", .body =
        \\[{"time":1200,"user_name":"me","created":"2026-03-01T23:59:59Z","issue":{"number":4,"title":"Bug"}},{"time":1,"user_name":"you","created":"2026-03-01T12:00:00Z"},{"time":2,"user_name":"me","created":"2026-03-02T00:00:00Z"}]
    }}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "timelog", "list", "-R", "o/r", "--user", "@me", "--end-date", "2026-03-01", "-Fjson" });
    try h.expectOut("\"timeSpent\":1200");
    try h.expectOut("\"fullPath\":\"o/r\"");
    try h.expectRun(0, &.{ "--mode", "glab", "timelog", "list", "-R", "o/r", "--user", "@me", "--end-date", "2026-03-01" });
    try h.expectOut("Total: 0h 20m 0s");
    try h.expectRun(0, &.{ "--mode", "glab", "timelog", "list", "-R", "o/r", "--user", "@me", "--end-date", "2026-03-01T12:00:00Z" });
    try h.expectOut("Total: 0h 0m 0s");
    try h.expectRun(0, &.{ "--mode", "glab", "timelog", "list", "-R", "o/r", "--start-date", "2026-03-01T20:00:00Z", "--end-date", "2026-03-01" });
    try h.expectOut("Total: 0h 20m 0s");
}

test "glab to-dos expose notification IDs and mark only the requested thread" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/notifications", .body =
        \\[{"id":7,"unread":false,"subject":{"type":"Issue","title":"Old"}},{"id":9,"unread":true,"subject":{"type":"Pull","title":"Review"}}]
        },
        .{ .path = "/api/v1/notifications/threads/9", .method = .PATCH, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "todo", "list", "--type", "MergeRequest", "-Fjson" });
    try h.expectOut("\"target_type\":\"MergeRequest\"");
    try h.expectOut("\"state\":\"pending\"");
    try h.expectRun(1, &.{ "--mode", "glab", "todo", "done", "9", "--all" });
    try h.expectRun(0, &.{ "--mode", "glab", "todo", "done", "9" });
    try equal(1, h.mock.count(.PATCH, "/api/v1/notifications/threads/9"));
    try equal(0, h.mock.count(.PUT, "/api/v1/notifications"));
}

test "glab registry groups project tags and checks every version before deletion" {
    const path = "/api/v1/packages/o";
    const first =
        \\{"id":2,"name":"demo","version":"latest","type":"container","repository":{"full_name":"o/r"}}
    ;
    const other =
        \\{"id":3,"name":"demo","version":"old","type":"container","repository":{"full_name":"o/r"}}
    ;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = path, .body = "[" ++ other ++ "," ++ first ++
            \\,{"id":1,"name":"demo","version":"v0","type":"container","repository":{"full_name":"o/else"}}]
        },
        .{ .path = path ++ "/container/demo/old", .body = other },
        .{ .path = path ++ "/container/demo/latest", .body = "{\"id\":9,\"repository\":{\"full_name\":\"o/r\"}}" },
        .{ .path = path ++ "/container/demo/old", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "cr", "repository", "list", "-R", "o/r", "--include-tags", "-Fjson" });
    try h.expectOut("\"tags_count\":2");
    try h.expectOut("\"id\":2");
    try h.expectRun(0, &.{ "--mode", "glab", "cr", "tag", "view", "2", "latest", "-R", "o/r", "-Fjson" });
    try h.expectOut("o/demo:latest");
    try h.expectRun(1, &.{ "--mode", "glab", "cr", "tag", "delete", "2", "v0", "-R", "o/r", "-y" });
    try h.expectRun(1, &.{ "--mode", "glab", "cr", "repository", "delete", "2", "-R", "o/r", "-y" });
    try h.expectErr("have changed");
    try equal(0, h.mock.count(.DELETE, path ++ "/container/demo/old"));
    try h.expectRun(0, &.{ "--mode", "glab", "cr", "tag", "delete", "2", "old", "-R", "o/r", "-y" });
    try equal(1, h.mock.count(.DELETE, path ++ "/container/demo/old"));
}

test "glab runner deletion requires a matching registration in the checkout" {
    const runners = root ++ "/actions/runners";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root, .body = "{\"id\":12}" },
        .{ .path = runners ++ "/5", .body = "{\"id\":5,\"repo_id\":12}" },
        .{ .path = runners ++ "/6", .body = "{\"id\":6,\"repo_id\":0}" },
        .{ .path = runners ++ "/5", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    try h.expectRun(1, &.{ "--mode", "glab", "runner", "delete", "6", "--force" });
    try equal(0, h.mock.count(.DELETE, runners ++ "/6"));
    try h.expectRun(0, &.{ "--mode", "glab", "runner", "delete", "5", "--force" });
    try equal(1, h.mock.count(.DELETE, runners ++ "/5"));
}

test "glab ci run validates dispatch inputs and refuses ambiguous workflows" {
    const dir = root ++ "/contents/.forgejo/workflows";
    const file = "{\"name\":\"ci.yml\",\"path\":\".forgejo/workflows/ci.yml\"}";
    const other = "{\"name\":\"build.yml\",\"path\":\".forgejo/workflows/build.yml\"}";
    const dispatch = root ++ "/actions/workflows/ci.yml/dispatches";
    const yaml = "{\"content\":\"b246CiAgd29ya2Zsb3dfZGlzcGF0Y2g6CiAgICBpbnB1dHM6CiAgICAgIGVudjoKICAgICAgICByZXF1aXJlZDogdHJ1ZQo=\"}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = dir, .body = "[" ++ file ++ "]", .times = 2 },
        .{ .path = dir, .body = "[" ++ file ++ "," ++ other ++ "]" },
        .{ .path = dir ++ "/ci.yml", .body = yaml },
        .{ .path = dir ++ "/build.yml", .body = yaml },
        .{ .path = dispatch, .method = .POST, .body = "{\"id\":12}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "ci", "run", "-R", "o/r", "-b", "main", "--input", "foo:bar" });
    try equal(0, h.mock.count(.POST, dispatch));
    try h.expectRun(0, &.{ "--mode", "glab", "ci", "run", "-R", "o/r", "-b", "main", "--input", "env:string(dev)" });
    try body(&h, .POST, dispatch, "\"inputs\":{\"env\":\"dev\"}");
    try h.expectRun(1, &.{ "--mode", "glab", "ci", "run", "-R", "o/r", "-b", "main", "--input", "env:dev" });
    try h.expectErr("multiple workflows");
    try equal(1, h.mock.count(.POST, dispatch));
}

test "glab artifact checks job ownership before extracting and listing files" {
    const fixtures = @import("actions_test.zig");
    const runs = root ++ "/actions/runs";
    const archive = root ++ "/actions/artifacts/3/zip";
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try fixtures.setRoutes(&h, &.{
        .{ .path = runs, .body = "{\"workflow_runs\":[{\"id\":9,\"status\":\"success\"}]}" },
        .{ .path = runs ++ "/9/jobs", .body = "[{\"name\":\"build\"},{\"name\":\"test\"}]", .times = 1 },
        .{ .path = runs ++ "/9/jobs", .body = "[{\"name\":\"build\"}]" },
        .{ .path = runs ++ "/9/artifacts", .body = "{\"artifacts\":[{\"id\":3,\"run_id\":9}]}" },
        .{ .path = archive, .body = try fixtures.zip(h.ctx.alloc, "result.txt", "ok") },
    });
    try h.expectRun(1, &.{ "--mode", "glab", "job", "artifact", "main", "build", "-R", "o/r", "--path", "out" });
    try equal(0, h.mock.count(.GET, archive));
    try h.expectRun(0, &.{ "--mode", "glab", "job", "artifact", "main", "build", "-R", "o/r", "--path", "out", "--list-paths" });
    try h.expectOut("result.txt");
    try std.testing.expectEqualStrings("ok", try h.tmp.dir.readFileAlloc(std.testing.io, "out/result.txt", h.ctx.alloc, .limited(8)));
}

test "glab config edit validates the file before replacing smith preferences" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("SMITH_EDITOR", try h.script("mode-editor", "#!/bin/sh\nprintf '.{ .mode = .glab }' > \"$1\"\n"));
    try h.expectRun(0, &.{ "--mode", "glab", "config", "edit" });
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try h.expectOut("glab");
    try h.env.put("SMITH_EDITOR", try h.script("bad-editor", "#!/bin/sh\nprintf '.{ .mode = .invalid }' > \"$1\"\n"));
    try h.expectRun(1, &.{ "config", "edit" });
    try h.expectErr("no changes saved");
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try h.expectOut("glab");
}

test "glab mr update fills from the selected pull and respects explicit titles" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = pr ++ "/commits", .body =
        \\[{"commit":{"message":"Subject\n\nBody\n"}}]
        },
        .{ .path = pr, .method = .PATCH, .body = pull },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "update", "7", "--fill", "-t", "Explicit", "-R", "o/r", "-y" });
    try body(&h, .PATCH, pr, "\"title\":\"Explicit\"");
    try body(&h, .PATCH, pr, "\"body\":\"Body\"");
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "update", "7", "--fill-title", "-R", "o/r", "-y" });
    try body(&h, .PATCH, pr, "\"title\":\"Subject\"");
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "update", "7", "--fill-commit-body", "-R", "o/r" });
    try equal(2, h.mock.count(.PATCH, pr));
}

test "glab mr update separates merged and unmerged closed pulls with the same branch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/pulls", .query = "state=closed", .body =
        \\[{"number":6,"state":"closed","title":"Old","html_url":"url","base":{"ref":"main","sha":"a"},"head":{"ref":"fix","sha":"b","repo":{"name":"r","full_name":"o/r","html_url":"url","owner":{"login":"o"}}}},{"number":7,"state":"closed","merged":true,"title":"Fix","html_url":"url","base":{"ref":"main","sha":"a"},"head":{"ref":"fix","sha":"b","repo":{"name":"r","full_name":"o/r","html_url":"url","owner":{"login":"o"}}}}]
        },
        .{ .path = pr, .method = .PATCH, .body = pull },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "update", "fix", "--state", "merged", "-t", "Rename", "-R", "o/r" });
    try equal(1, h.mock.count(.PATCH, pr));
}

test "glab preflights attachments and uses issue and note asset endpoints" {
    const comment_assets = root ++ "/issues/comments/31/assets";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/issues", .method = .POST, .body = ticket },
        .{ .path = issue, .body = ticket },
        .{ .path = issue ++ "/assets", .method = .POST, .body = "{}" },
        .{ .path = issue ++ "/comments", .method = .POST, .body = "{\"id\":31}" },
        .{ .path = comment_assets, .method = .POST, .body = "{}" },
    }, .{});
    defer h.deinit();
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a,b.txt", .data = "abc" });
    try h.expectRun(1, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "Bug", "--attach", "a,b.txt", "--attach", "missing.txt" });
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "Bug", "--attach", "a,b.txt" });
    try body(&h, .POST, issue ++ "/assets", "abc");
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "note", "4", "-R", "o/r", "-m", "proof", "--attach", "a,b.txt" });
    try body(&h, .POST, comment_assets, "abc");
}

test "glab templates resolve against the selected project and issue links preserve direction" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root ++ "/contents/.gitlab/issue_templates/bug.md", .body = "{\"content\":\"QnVn\"}" },
        .{ .path = root ++ "/issues/3", .body = "{\"number\":3}" },
        .{ .path = root ++ "/issues", .method = .POST, .body = ticket },
        .{ .path = issue ++ "/dependencies", .method = .POST, .body = "{}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "issue", "create", "-R", "o/r", "-t", "Report", "--template", "bug", "--linked-issues", "3,3", "--link-type", "is_blocked_by" });
    try body(&h, .POST, root ++ "/issues", "\"body\":\"Bug\"");
    try body(&h, .POST, issue ++ "/dependencies", "\"index\":3");
    try equal(1, h.mock.count(.POST, issue ++ "/dependencies"));
}

test "glab mode still serves the git credential helper and isolates shell aliases" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    h.ctx.stdin_data = try std.fmt.allocPrint(h.ctx.alloc, "protocol=http\nhost=127.0.0.1:{d}\n\n", .{h.mock.port});
    try h.expectRun(0, &.{ "auth", "git-credential", "get" });
    try h.expectOut("password=t0ken");
    try h.expectRun(0, &.{ "alias", "set", "--shell", "hi", "echo hello" });
    try h.expectRun(0, &.{ "alias", "list" });
    try h.expectOut("!echo hello");
    try h.expectRun(1, &.{ "--mode", "gh", "hi" });
}

test "glab group labels resolve to the organization without a checkout" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = "/api/v1/orgs/acme/labels", .body = "[{\"id\":2,\"name\":\"bug\",\"color\":\"ff0000\"}]" }}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "label", "list", "--group", "acme", "-Fjson" });
    try h.expectOut("\"name\":\"bug\"");
}

test "glab ci delete preselects pipeline IDs by status, source and update time" {
    const runs = root ++ "/actions/runs";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runs, .body =
        \\{"workflow_runs":[{"id":11,"event":"push","status":"failure","updated":"2026-09-10T12:00:00Z"},{"id":12,"event":"schedule","status":"failure","updated":"2026-09-10T12:00:00Z"},{"id":13,"event":"push","status":"failure","updated":"2026-09-29T11:00:00Z"},{"id":14,"event":"push","status":"success","updated":"2026-09-10T12:00:00Z"}]}
        },
        .{ .path = runs ++ "/11", .method = .DELETE, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "ci", "delete", "-R", "o/r", "--paginate" });
    try h.expectRun(1, &.{ "--mode", "glab", "ci", "delete", "11", "-R", "o/r", "--status", "failed" });
    try h.expectRun(1, &.{ "--mode", "glab", "ci", "delete", "-R", "o/r", "--older-than", "0s" });
    try equal(0, h.mock.requests.items.len);
    const args = [_][]const u8{ "--mode", "glab", "ci", "delete", "-R", "o/r", "--status", "failed", "--older-than", "24h", "--source", "push", "--paginate" };
    try h.expectRun(0, &(args ++ [_][]const u8{"--dry-run"}));
    try h.expectOut("/actions/runs/11");
    try equal(0, h.mock.count(.DELETE, runs ++ "/11"));
    try h.expectRun(0, &args);
    try equal(1, h.mock.count(.DELETE, runs ++ "/11"));
}

test "glab push mirrors require explicit direction and no embedded passwords" {
    var h: Harness = undefined;
    try h.init(&.{.{ .path = root ++ "/push_mirrors", .method = .POST, .body = "{\"remote_name\":\"remote1\",\"public_key\":\"ssh-key\"}" }}, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "repo", "mirror", "o/r", "--url", "https://example.test/x/y" });
    try h.expectRun(1, &.{ "--mode", "glab", "repo", "mirror", "o/r", "--direction", "push", "--url", "https://git:secret@example.test/x/y" });
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "mirror", "o/r", "--direction", "push", "--url", "ssh://git@example.test/x/y" });
    try body(&h, .POST, root ++ "/push_mirrors", "\"use_ssh\":true");
    try h.expectOut("ssh-key");
}

test "glab mr todo reopens only a matching notification" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/notifications", .body =
        \\[{"id":2,"subject":{"html_url":"elsewhere"}},{"id":3,"subject":{"html_url":"url"}}]
        },
        .{ .path = "/api/v1/notifications/threads/3", .method = .PATCH, .query = "to-status=unread", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "todo", "7", "-R", "o/r" });
    try equal(1, h.mock.count(.PATCH, "/api/v1/notifications/threads/3"));
}

const draft_cmd = [_][]const u8{ "--mode", "glab", "mr", "note", "draft" };
const sign_in = @import("../testing/Mock.zig").Route{ .path = "/api/v1/user", .body = "{\"login\":\"me\"}" };
test "glab private drafts edit, filter, delete and publish once after a failed review" {
    const reviews = pr ++ "/reviews";
    var h: Harness = undefined;
    try h.init(&.{
        sign_in,
        .{ .path = pr, .body = pull },
        .{ .method = .POST, .path = reviews, .status = 422, .body = "{\"message\":\"bad line\"}", .times = 1 },
        .{ .method = .POST, .path = reviews, .status = 201, .body = "{\"id\":25}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "create", "7", "-R", "o/r", "-m", "first" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "update", "7", "1", "-R", "o/r", "-m", "edited" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "create", "7", "-R", "o/r", "-m", "omit" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "delete", "7", "2", "-R", "o/r", "--yes" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "create", "7", "-R", "o/r", "--file", "a", "--old-line", "2", "-m", "inline" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "list", "7", "-R", "o/r", "-Fjson", "--file", "a" }));
    try h.expectOut("inline");
    try expect(std.mem.indexOf(u8, h.stdout(), "edited") == null);
    try equal(0, h.mock.count(.POST, reviews));
    const publish = draft_cmd ++ [_][]const u8{ "publish", "7", "-R", "o/r", "--yes", "--reviewer-state", "requested_changes" };
    try h.expectRun(1, &publish);
    try h.expectRun(0, &publish);
    try body(&h, .POST, reviews, "\"event\":\"REQUEST_CHANGES\"");
    try body(&h, .POST, reviews, "\"body\":\"edited\"");
    try body(&h, .POST, reviews, "\"old_position\":2");
    try expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, reviews).?, "omit") == null);
    try h.expectRun(1, &publish);
    try h.expectErr("no drafts");
    try equal(2, h.mock.count(.POST, reviews));
}
test "glab drafts do not cross accounts or publish stale inline positions" {
    var h: Harness = undefined;
    const changed = try std.mem.replaceOwned(u8, std.testing.allocator, pull, "abcdef1234", "changed");
    defer std.testing.allocator.free(changed);
    try h.init(&.{
        .{ .path = "/api/v1/user", .body = sign_in.body, .times = 1 },
        .{ .path = "/api/v1/user", .body = "{\"login\":\"other\"}", .times = 1 },
        sign_in,
        .{ .path = pr, .body = pull, .times = 1 },
        .{ .path = pr, .body = changed },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "create", "7", "-R", "o/r", "--file", "a", "--line", "2", "-m", "private" }));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "list", "7", "-R", "o/r", "-Fjson" }));
    try h.expectOut("[]");
    try h.expectRun(1, &(draft_cmd ++ [_][]const u8{ "publish", "7", "-R", "o/r", "--yes" }));
    try h.expectErr("head changed");
    try equal(0, h.mock.count(.POST, pr ++ "/reviews"));
}
test "glab Forgejo 18 inline discussions validate membership and never fall back to a general note" {
    const reply = pr ++ "/comments/6/replies";
    const discussion = root ++ "/pulls/comments/6";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = "/api/v1/version", .body = "{\"version\":\"17.0.5\"}", .times = 1 },
        .{ .path = "/api/v1/version", .body = "{\"version\":\"18.0.0-dev\"}" },
        .{ .path = root ++ "/issues/7/comments", .body = "[]" },
        .{ .path = pr ++ "/reviews", .body = "[{\"id\":10,\"comments_count\":1}]" },
        .{ .path = pr ++ "/reviews/10/comments", .body = "[{\"id\":6,\"path\":\"a\",\"position\":3}]" },
        .{ .method = .POST, .path = reply, .status = 201, .body = "{\"html_url\":\"thread-url\"}" },
        .{ .method = .POST, .path = discussion ++ "/resolve", .body = "{}" },
        .{ .method = .POST, .path = discussion ++ "/unresolve", .body = "{}" },
    }, .{});
    defer h.deinit();
    const cmd = [_][]const u8{ "--mode", "glab", "mr", "note", "create", "7", "-R", "o/r", "--reply", "6", "-m", "done" };
    try h.expectRun(1, &cmd);
    try h.expectErr("Forgejo 18");
    try equal(0, h.mock.count(.POST, reply));
    try h.expectRun(0, &cmd);
    try body(&h, .POST, reply, "\"body\":\"done\"");
    try h.expectOut("thread-url");
    try h.expectRun(1, &.{ "--mode", "glab", "mr", "note", "resolve", "7", "9", "-R", "o/r" });
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "note", "resolve", "7", "6", "-R", "o/r" });
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "note", "reopen", "7", "6", "-R", "o/r" });
    try equal(1, h.mock.count(.POST, discussion ++ "/resolve"));
    try equal(1, h.mock.count(.POST, discussion ++ "/unresolve"));
    try equal(0, h.mock.count(.POST, root ++ "/issues/7/comments"));
}
test "glab closing issues match active same-repository references" {
    const closing = "{\"type\":\"pull_ref\",\"ref_action\":\"closes\",\"ref_issue\":{\"number\":7,\"html_url\":\"url\"}}";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = pr, .body = pull },
        .{ .path = root ++ "/issues", .body = "[" ++ ticket ++ ",{\"number\":5,\"title\":\"other\"}]" },
        .{ .path = issue ++ "/timeline", .body = "[" ++ closing ++ "," ++ closing ++ "]" },
        .{ .path = root ++ "/issues/5/timeline", .body = "[{\"type\":\"pull_ref\",\"ref_action\":\"neutered\",\"ref_issue\":{\"number\":7,\"html_url\":\"url\"}},{\"type\":\"pull_ref\",\"ref_action\":\"closes\",\"ref_issue\":{\"number\":7,\"html_url\":\"fork\"}}]" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "mr", "issues", "7", "-R", "o/r" });
    try std.testing.expectEqualStrings("#4\tBug\tlink\n", h.stdout());
}
test "glab schedules paginate individual cron declarations" {
    const dir = root ++ "/contents/.forgejo/workflows";
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = dir, .body = "[{\"name\":\"ci.yml\",\"path\":\".forgejo/workflows/ci.yml\"}]" },
        .{ .path = dir ++ "/ci.yml", .body = "{\"content\":\"bmFtZTogTmlnaHRseQpvbjoKICBzY2hlZHVsZToKICAgIC0gY3JvbjogJzAgMSAqICogKicKICAgIC0gY3JvbjogJzAgMiAqICogKicK\"}" },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "schedule", "list", "-R", "o/r", "-Fjson", "-P", "1", "-p", "2" });
    try h.expectOut("0 2 * * *");
    try h.expectOut("Nightly");
    try expect(std.mem.indexOf(u8, h.stdout(), "0 1 * * *") == null);
}

test "glab token operations require personal scope, redact secrets and authenticate deletion" {
    const path = "/api/v1/users/me/tokens";
    var h: Harness = undefined;
    try h.init(&.{
        sign_in,
        .{ .path = path, .body = "[{\"id\":12,\"name\":\"old\",\"scopes\":[\"read:user\"],\"sha1\":\"secret\",\"token_last_eight\":\"sensitive\"}]" },
        .{ .method = .DELETE, .path = path ++ "/12", .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(1, &.{ "--mode", "glab", "token", "list" });
    try h.expectRun(1, &.{ "--mode", "glab", "token", "list", "--group", "team" });
    try equal(0, h.mock.requests.items.len);
    try h.expectRun(0, &.{ "--mode", "glab", "token", "list", "--user", "@me", "-Fjson" });
    try h.expectOut("read:user");
    try expect(std.mem.indexOf(u8, h.stdout(), "secret") == null);
    try expect(std.mem.indexOf(u8, h.stdout(), "sensitive") == null);
    const revoke = [_][]const u8{ "--mode", "glab", "token", "revoke", "old", "--user", "@me" };
    h.ctx.stdin_data = "";
    try h.expectRun(1, &revoke);
    try equal(0, h.mock.count(.DELETE, path ++ "/12"));
    h.ctx.stdin_data = "password\n";
    try h.expectRun(0, &revoke);
    try equal(1, h.mock.count(.DELETE, path ++ "/12"));
    try std.testing.expectEqualStrings("Basic bWU6cGFzc3dvcmQ=", h.mock.requests.items[h.mock.requests.items.len - 1].authorization.?);
}
test "glab Docker setup keeps unrelated credentials and rejects host aliases" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("DOCKER_CONFIG", try h.path("docker"));
    try h.tmp.dir.createDirPath(std.testing.io, "docker");
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "docker/config.json", .data = "{\"credHelpers\":{\"another\":\"pass\"},\"auths\":{\"registry\":{}}}" });
    for (0..2) |_| try h.expectRun(0, &.{ "--mode", "glab", "auth", "configure-docker" });
    const docker = try h.tmp.dir.readFileAlloc(std.testing.io, "docker/config.json", h.ctx.alloc, .limited(4096));
    try expect(std.mem.indexOf(u8, docker, "another") != null and std.mem.indexOf(u8, docker, "registry") != null);
    try expect(std.mem.indexOf(u8, docker, "\"smith\"") != null and std.mem.indexOf(u8, docker, "t0ken") == null);
    const helper = [_][]const u8{ "--mode", "glab", "auth", "docker-helper", "get" };
    for ([_][]const u8{ "127.0.0.1", "127.0.0.1:99", "other.invalid", "http://127.0.0.1/anything" }) |host| {
        h.ctx.stdin_data = host;
        try h.expectRun(1, &helper);
        try equal(0, h.stdout().len);
    }
    h.ctx.stdin_data = try h.base();
    try h.expectRun(0, &helper);
    try h.expectOut("\"Username\":\"me\"");
    try h.expectOut("\"Secret\":\"t0ken\"");
    try equal(0, h.mock.requests.items.len);
}
test "glab prune protects checked out branches, exclusions, stack bases and protection patterns" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = root ++ "/branch_protections", .body = "[{\"rule_name\":\"release-*\"}]" },
    }, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    for ([_][]const u8{ "gone", "base", "current", "release-1", "keep" }) |name| try h.git(&.{ "-C", "work", "branch", name });
    try h.git(&.{ "-C", "work", "switch", "base" });
    try h.expectRun(0, &.{ "stack", "create", "features" });
    try h.git(&.{ "-C", "work", "switch", "current" });
    const cmd = [_][]const u8{ "--mode", "glab", "repo", "prune", "--merged", "-e", "ke*" };
    try h.expectRun(0, &(cmd ++ [_][]const u8{ "--dry-run", "-y" }));
    try std.testing.expectEqualStrings("gone\n", h.stdout());
    try h.git(&.{ "-C", "work", "show-ref", "--verify", "refs/heads/gone" });
    try h.expectRun(0, &(cmd ++ [_][]const u8{"-y"}));
    const remaining = try @import("../git.zig").capture(&h.ctx, &.{ "branch", "--format=%(refname:short)", "--sort=refname" });
    try std.testing.expectEqualStrings("base\ncurrent\nkeep\nmain\nrelease-1", remaining.?);
}
test "glab changelog uses a bounded revision range and Git trailers" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "old\n\nChangelog: added" });
    try h.git(&.{ "-C", "work", "tag", "v1.0.0" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "new entry\n\nChangelog: fixed" });
    try h.git(&.{ "-C", "work", "commit", "--allow-empty", "-m", "ignored" });
    try h.expectRun(0, &.{ "--mode", "glab", "changelog", "generate", "--version", "1.1.0", "--from", "v1.0.0" });
    try h.expectOut("## 1.1.0 (2026-09-29)");
    try h.expectOut("### Fixed");
    try h.expectOut("new entry");
    try expect(std.mem.indexOf(u8, h.stdout(), "old") == null and std.mem.indexOf(u8, h.stdout(), "ignored") == null);
    try equal(0, h.mock.requests.items.len);
}

test "glab repo prune requires a merged pull with an exact local tip and source repository" {
    var h: Harness = undefined;
    var routes = [_]@import("../testing/Mock.zig").Route{
        .{ .path = root, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = root ++ "/branch_protections", .body = "[]" },
        .{ .path = root ++ "/pulls", .query = "state=closed", .body = "[]" },
    };
    try h.init(&routes, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    const sha = (try @import("../git.zig").capture(&h.ctx, &.{ "rev-parse", "HEAD" })).?;
    for ([_][]const u8{ "merged", "ahead", "fork" }) |b| try h.git(&.{ "-C", "work", "branch", b });
    const src = "[{\"merged\":true,\"head\":{\"ref\":\"merged\",\"sha\":\"SHA\",\"repo\":{\"full_name\":\"o/r\"}}},{\"merged\":true,\"head\":{\"ref\":\"ahead\",\"sha\":\"old\",\"repo\":{\"full_name\":\"o/r\"}}},{\"merged\":true,\"head\":{\"ref\":\"fork\",\"sha\":\"SHA\",\"repo\":{\"full_name\":\"other/r\"}}}]";
    routes[2].body = try std.mem.replaceOwned(u8, h.ctx.alloc, src, "SHA", sha);
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "prune", "--dry-run" });
    try std.testing.expectEqualStrings("merged\n", h.stdout());
}

test "glab generated help and Fish completion preserve the selected interface" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try h.expectRun(0, &.{ "help", "auth", "git-credential" });
    try h.expectOut("smith auth git-credential");
    try h.expectRun(0, &.{ "help", "reference" });
    try h.expectOut("smith issue close <arg> [flags]");
    try h.expectOut("smith stack infer <base>..<tip>");
    try h.expectRun(0, &.{ "help", "man" });
    try h.expectOut("issue close\\fR <arg>");
    try h.expectRun(0, &.{ "help", "skill" });
    try h.expectOut("smith --mode gh pr list --json");
    try h.expectRun(0, &.{ "completion", "-s", "fish", "--no-desc" });
    try h.expectOut("-a git-credential");
    try expect(std.mem.indexOf(u8, h.stdout(), " -d '") == null);
    try h.expectRun(0, &.{ "completion", "-s", "fish" });
    try h.expectOut(" -d '");
}

test "glab fork with remote uses the clone and refuses an explicit target before creation" {
    var h: Harness = undefined;
    try h.init(&.{.{ .method = .POST, .path = root ++ "/forks", .status = 202, .body =
        \\{"id":5,"name":"r","full_name":"me/r","owner":{"login":"me"},"html_url":"https://forge.test/me/r","clone_url":"https://forge.test/me/r.git"}
    }}, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    try h.expectRun(1, &.{ "--mode", "glab", "repo", "fork", "o/r", "--remote" });
    try equal(0, h.mock.count(.POST, root ++ "/forks"));
    try h.expectRun(0, &.{ "--mode", "glab", "repo", "fork", "--remote" });
    try equal(1, h.mock.count(.POST, root ++ "/forks"));
    try h.git(&.{ "-C", "work", "remote", "get-url", "upstream" });
    try std.testing.expectEqualStrings("https://forge.test/me/r.git", (try @import("../git.zig").capture(&h.ctx, &.{ "remote", "get-url", "origin" })).?);
}

test "glab Docker selects the exact active host ahead of port aliases" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/hosts.zon", .data =
        \\.{ .hosts = .{
        \\ .{ .name = "git.example:3000", .user = "alias", .token = "first" },
        \\ .{ .name = "git.example", .user = "inactive", .token = "second", .active = false },
        \\ .{ .name = "git.example", .user = "exact", .token = "third" },
        \\} }
    });
    h.ctx.stdin_data = "git.example";
    try h.expectRun(0, &.{ "--mode", "glab", "auth", "docker-helper", "get" });
    try h.expectOut("\"Username\":\"exact\"");
    try h.expectOut("\"Secret\":\"third\"");
}

test "glab nested container tags are verified and deleted using one escaped name" {
    const path = "/api/v1/packages/o";
    const tag = path ++ "/container/team%2Fdemo/old";
    const image =
        \\{"id":3,"name":"team/demo","version":"old","type":"container","repository":{"full_name":"o/r"}}
    ;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = path, .body = "[" ++ image ++ "]" },
        .{ .path = tag, .body = image },
        .{ .method = .DELETE, .path = tag, .status = 204 },
    }, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "--mode", "glab", "cr", "tag", "delete", "3", "old", "-R", "o/r", "-y" });
    try equal(1, h.mock.count(.DELETE, tag));
}

test "glab draft publication stops after an uncertain response until drafts are reconciled" {
    const reviews = pr ++ "/reviews";
    var h: Harness = undefined;
    try h.init(&.{
        sign_in,
        .{ .path = pr, .body = pull },
        .{ .method = .POST, .path = reviews, .status = 502 },
    }, .{});
    defer h.deinit();
    const create = draft_cmd ++ [_][]const u8{ "create", "7", "-R", "o/r", "-m", "original" };
    const publish = draft_cmd ++ [_][]const u8{ "publish", "7", "-R", "o/r", "--yes" };
    try h.expectRun(0, &create);
    try h.expectRun(1, &publish);
    try h.expectRun(1, &publish);
    try h.expectErr("may have succeeded");
    try equal(1, h.mock.count(.POST, reviews));
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "list", "7", "-R", "o/r" }));
    try h.expectOut("original");
    try h.expectRun(0, &(draft_cmd ++ [_][]const u8{ "delete", "7", "1", "-R", "o/r", "--yes" }));
    try h.expectRun(0, &create);
}

test "glab preferences survive a legacy writer replacing config.zon" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.expectRun(0, &.{ "config", "set", "editor", "vim" });
    try h.expectRun(0, &.{ "config", "set", "mode", "glab" });
    try h.expectRun(0, &.{ "alias", "set", "mine", "mr list --mine" });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/config.zon", .data = ".{ .editor = \"nano\" }" });
    try h.expectRun(0, &.{ "config", "path" });
    try h.expectOut("config-v2.zon");
    try h.expectRun(0, &.{ "config", "get", "mode" });
    try h.expectOut("glab");
    try h.expectRun(0, &.{ "alias", "list" });
    try h.expectOut("mr list --mine");
    try h.expectRun(0, &.{ "config", "get", "editor" });
    try h.expectOut("vim");
    try h.expectRun(0, &.{ "config", "unset", "mode" });
    try h.expectRun(0, &.{ "config", "path" });
    try h.expectOut("config-v2.zon");
    try h.expectOut("hosts.zon");
}

test "glab prune restores a branch checked out during the ref transaction" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = root, .body = "{\"default_branch\":\"main\"}" },
        .{ .path = root ++ "/branch_protections", .body = "[]" },
    }, .{});
    defer h.deinit();
    try h.clone("work", "o", "r");
    try h.git(&.{ "-C", "work", "branch", "racing" });
    try h.tmp.dir.createDirPath(std.testing.io, "work/.git/hooks");
    _ = try h.script("work/.git/hooks/reference-transaction",
        \\#!/bin/sh
        \\if [ "$1" = committed ] && grep -q ' 00* refs/heads/racing$'; then
        \\    printf 'ref: refs/heads/racing\n' > .git/HEAD
        \\fi
        \\
    );
    try h.expectRun(1, &.{ "--mode", "glab", "repo", "prune", "--merged", "-y" });
    try h.expectErr("restored");
    try h.git(&.{ "-C", "work", "show-ref", "--verify", "refs/heads/racing" });
}
