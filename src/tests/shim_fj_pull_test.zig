const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");
const pull = @import("../shim/fj_pull.zig");

const repository = "/api/v1/repos/o/r";
const opened = "{\"number\":3,\"title\":\"Three\",\"body\":\"text\",\"state\":\"open\",\"user\":{\"login\":\"ann\"}," ++
    "\"additions\":4,\"deletions\":1,\"base\":{\"ref\":\"main\",\"label\":\"main\",\"repo\":{\"id\":1,\"full_name\":\"o/r\"}},\"head\":{\"ref\":\"topic\",\"label\":\"topic\",\"sha\":\"abc\",\"repo\":{\"id\":1,\"full_name\":\"o/r\"}}}";
const described = "{\"id\":1,\"name\":\"r\",\"owner\":{\"login\":\"o\"},\"full_name\":\"o/r\",\"ssh_url\":\"ssh://git@127.0.0.1/o/r.git\",\"default_branch\":\"main\",\"html_url\":\"https://forge.test/o/r\"}";

test "fj pr create opens a pull request from the pushed branch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repository, .body = described },
        .{ .path = repository ++ "/compare/main...topic", .body = "{\"commits\":[{\"commit\":{\"message\":\"Subject\\n\\nRest of it\\n\"}}]}" },
        .{ .path = repository ++ "/labels", .body = "[]" },
        .{ .method = .POST, .path = repository ++ "/pulls", .status = 201, .body = "{\"number\":3,\"title\":\"Three\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "create", "-r", "o/r", "--base", "main", "--head", "topic", "Three", "--body", "text" });
    try std.testing.expectEqualStrings("created pull request #3: Three\n", h.stdout());
    try std.testing.expectEqualStrings("{\"base\":\"main\",\"head\":\"topic\",\"title\":\"Three\",\"body\":\"text\"}", h.mock.lastBody(.POST, repository ++ "/pulls").?);

    try h.clone("clone", "o", "r");
    try h.git(&.{ "-C", "clone", "checkout", "-q", "-b", "topic" });
    try fj.run(&h, 1, &.{ "pr", "create", "--autofill" });
    try h.expectErr("not pushed");
    try h.git(&.{ "-C", "clone", "config", "branch.topic.remote", "origin" });
    try h.git(&.{ "-C", "clone", "config", "branch.topic.merge", "refs/heads/topic" });
    try fj.run(&h, 0, &.{ "pr", "create", "--autofill" });
    try std.testing.expectEqualStrings("{\"base\":\"main\",\"head\":\"topic\",\"title\":\"Subject\",\"body\":\"Rest of it\\n\"}", h.mock.lastBody(.POST, repository ++ "/pulls").?);

    try fj.run(&h, 2, &.{ "pr", "create", "--agit", "Three", "--body", "text", "--milestone", "v1" });
    try std.testing.expectEqual(2, h.mock.count(.POST, repository ++ "/pulls"));
    try h.git(&.{ "-C", "clone", "config", "remote.origin.pushurl", "https://other.invalid/o/r" });
    try fj.run(&h, 1, &.{ "pr", "create", "--agit", "Three", "--body", "text" });
    try h.expectErr("Git destination does not match");
    try h.git(&.{ "-C", "clone", "config", "remote.origin.pushurl", "ssh://git@127.0.0.1:2223/o/r.git" });
    try fj.run(&h, 1, &.{ "pr", "create", "--agit", "Three", "--body", "text" });
    try h.expectErr("Git destination does not match");

    const base = try h.base();
    const qualified = try std.fmt.allocPrint(h.arena.allocator(), "{s}/o/r", .{base});
    try @import("../git.zig").checkLiteral(&h.ctx, qualified);
    try h.git(&.{ "-C", "clone", "config", "url.https://elsewhere.invalid/.pushInsteadOf", base });
    try fj.run(&h, 1, &.{ "pr", "create", "--agit", "-r", qualified, "Three", "--body", "text" });
    try h.expectErr("Git would rewrite");
}

test "fj pr create --base ^ targets the parent of a fork" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = "/api/v1/repos/me/r", .body = "{\"id\":2,\"full_name\":\"me/r\",\"parent\":" ++ described ++ "}" },
        .{ .path = repository, .body = described },
        .{ .path = repository ++ "/compare/main...me%3Atopic", .body = "{\"commits\":[]}" },
        .{ .method = .POST, .path = repository ++ "/pulls", .status = 201, .body = "{\"number\":3,\"title\":\"Three\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "create", "-r", "me/r", "--base", "^", "--head", "topic", "Three", "--body", "text" });
    try std.testing.expectEqualStrings("{\"base\":\"main\",\"head\":\"me:topic\",\"title\":\"Three\",\"body\":\"text\"}", h.mock.lastBody(.POST, repository ++ "/pulls").?);
    try fj.run(&h, 1, &.{ "pr", "create", "-r", "o/r", "--base", "^", "--head", "topic", "Three", "--body", "text" });
    try h.expectErr("there is no upstream");
}

test "fj pr view finds the pull request of the branch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repository, .body = described },
        .{ .path = repository ++ "/branches", .body = "[{\"name\":\"main\"},{\"name\":\"topic\"}]" },
        .{ .path = repository ++ "/pulls/main/topic", .body = opened },
        .{ .path = repository ++ "/pulls/main/denied", .status = 403 },
        .{ .path = repository ++ "/pulls/3", .body = opened },
        .{ .path = repository ++ "/pulls/3/files", .body = "[{\"additions\":4,\"deletions\":1}]" },
        .{ .path = repository ++ "/pulls/4", .status = 404, .body = "{\"message\":\"no such\"}" },
        .{ .path = repository ++ "/pulls", .body = "[" ++ opened ++ "]" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "view", "o/r#3" });
    try h.expectOut("Three #3\nBy ann \u{2014} Open \u{2014} +4 -1\nFrom `topic` into `main`\n\n> text\n");
    try fj.run(&h, 1, &.{ "pr", "view", "o/r#4" });
    try fj.run(&h, 1, &.{ "pr", "close", "o/r#4" });
    try std.testing.expectEqual(2, h.mock.count(.GET, repository ++ "/pulls/4"));
    try std.testing.expectEqual(0, h.mock.count(.PATCH, repository ++ "/issues/4"));

    try h.clone("clone", "o", "r");
    try h.git(&.{ "-C", "clone", "checkout", "-q", "-b", "local" });
    try fj.run(&h, 1, &.{ "pr", "view" });
    try h.expectErr("could not guess pull request number");
    try h.git(&.{ "-C", "clone", "config", "branch.local.remote", "origin" });
    try h.git(&.{ "-C", "clone", "config", "branch.local.merge", "refs/heads/denied" });
    const before = h.mock.count(.GET, repository ++ "/branches");
    try fj.run(&h, 1, &.{ "pr", "close" });
    try std.testing.expectEqual(1, h.mock.count(.GET, repository ++ "/pulls/main/denied"));
    try std.testing.expectEqual(before, h.mock.count(.GET, repository ++ "/branches"));
    try h.git(&.{ "-C", "clone", "config", "branch.local.merge", "refs/heads/topic" });
    try fj.run(&h, 0, &.{ "pr", "view" });
    try h.expectOut("Three #3\n");
}

test "fj pr checkout takes the pull request's head to a branch of its own" {
    var h: Harness = undefined;
    const forge = "forge";
    try h.init(&.{}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.git(&.{ "init", "-q", "-b", "main", forge });
    try h.git(&.{ "-C", forge, "commit", "-q", "--allow-empty", "-m", "pulled" });
    try h.git(&.{ "-C", forge, "update-ref", "refs/pull/3/head", "HEAD" });
    const source = try std.fmt.allocPrint(h.arena.allocator(), "{{\"full_name\":\"o/r\",\"clone_url\":\"{s}\"}}", .{try h.slashPath(forge)});

    var served: Harness = undefined;
    try served.init(&.{
        .{ .path = repository, .body = source },
        .{ .path = repository ++ "/pulls/3", .body = opened },
    }, .{});
    defer served.deinit();
    try fj.setUp(&served);
    try served.clone("clone", "o", "r");
    try fj.run(&served, 0, &.{ "pr", "checkout", "3", "--ssh=false", "--branch-name", "mine" });
    try std.testing.expectEqualStrings("Checked out PR #3: Three\nOn new branch mine\n", served.stdout());
    try served.git(&.{ "-C", "clone", "rev-parse", "--verify", "refs/heads/mine" });
    try fj.run(&served, 0, &.{ "pr", "checkout", "3", "--ssh=false", "--branch-name", "mine" });
    try served.expectOut("Updated branch to latest commit\n");

    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "forge/generated", .data = "upstream" });
    try h.git(&.{ "-C", forge, "add", "generated" });
    try h.git(&.{ "-C", forge, "commit", "-q", "-m", "track generated" });
    try h.git(&.{ "-C", forge, "update-ref", "refs/pull/3/head", "HEAD" });
    try served.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "clone/.git/info/exclude", .data = "generated\n" });
    try served.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "clone/generated", .data = "private" });
    try fj.run(&served, 1, &.{ "pr", "checkout", "3", "--ssh=false", "--branch-name", "mine" });
    try std.testing.expectEqualStrings("private", try served.tmp.dir.readFileAlloc(std.testing.io, "clone/generated", served.arena.allocator(), .limited(100)));
    try served.git(&.{ "-C", "clone", "commit", "-q", "--allow-empty", "-m", "unpublished" });
    try fj.run(&served, 1, &.{ "pr", "checkout", "3", "--ssh=false", "--branch-name", "mine" });
    try served.expectErr("has commits outside the pull request");
    try served.git(&.{ "-C", "clone", "rev-parse", "--verify", "mine^" });

    try served.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "clone/new", .data = "x" });
    try served.git(&.{ "-C", "clone", "add", "new" });
    try fj.run(&served, 1, &.{ "pr", "checkout", "3", "--ssh=false" });
    try served.expectErr("uncommitted changes");
    try fj.run(&served, 1, &.{ "pr", "checkout", "3", "--ssh=false", "--branch-name=--upload-pack=x" });
    try fj.run(&served, 1, &.{ "pr", "checkout", "^3", "--ssh=false" });
}

test "fj pr search asks for pull requests only" {
    var h: Harness = undefined;
    const found = "[{\"number\":3,\"title\":\"Three\",\"user\":{\"login\":\"ann\"}}]";
    try h.init(&.{.{
        .path = repository ++ "/issues",
        .query = "type=pulls",
        .raw = std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Total-Count: 1\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ found.len, found }),
    }}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "search", "-r", "o/r" });
    try std.testing.expectEqualStrings("1 pull request\n#3: Three (by ann)\n", h.stdout());
    try fj.run(&h, 2, &.{ "pr", "search", "-r", "o/r", "--all", "--page", "2" });
}

test "fj pr merge sends the method, the message and whether to delete the branch" {
    var h: Harness = undefined;
    const merge = repository ++ "/pulls/3/merge";
    try h.init(&.{
        .{ .path = repository, .body = "{\"default_merge_style\":\"rebase\"}" },
        .{ .path = repository ++ "/pulls/3", .body = opened },
        .{ .method = .POST, .path = merge, .times = 1 },
        .{ .method = .POST, .path = merge, .status = 405, .body = "{\"message\":\"not allowed\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "merge", "o/r#3", "-M", "squash", "-t", "T", "-m", "M", "-d" });
    const sent = h.mock.lastBody(.POST, merge).?;
    for ([_][]const u8{ "\"Do\":\"squash\"", "\"MergeTitleField\":\"T\"", "\"MergeMessageField\":\"M\"", "\"delete_branch_after_merge\":true" }) |part|
        try std.testing.expect(std.mem.indexOf(u8, sent, part) != null);
    try h.expectOut("Merged PR #3");
    try fj.run(&h, 1, &.{ "pr", "merge", "o/r#3", "-M", "merge" });
    try fj.run(&h, 2, &.{ "pr", "merge", "o/r#3", "-M", "nope" });
    try std.testing.expectEqual(2, h.mock.count(.POST, merge));
}

test "fj pr status waits until no check is pending" {
    var h: Harness = undefined;
    const status = repository ++ "/commits/abc/status";
    try h.init(&.{
        .{ .path = repository ++ "/pulls/3", .body = opened },
        .{ .path = status, .times = 1, .body = "{\"state\":\"pending\",\"statuses\":[{\"status\":\"pending\",\"context\":\"ci\"}]}" },
        .{ .path = status, .body = "{\"state\":\"success\",\"statuses\":[{\"status\":\"success\",\"context\":\"ci\"}]}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    const wait = pull.first_wait_ms;
    pull.first_wait_ms = 1;
    defer pull.first_wait_ms = wait;
    try fj.run(&h, 0, &.{ "pr", "status", "o/r#3", "--wait" });
    try h.expectOut("- Success \u{2014} ci");
    try std.testing.expectEqual(2, h.mock.count(.GET, status));
}

test "fj pr review request asks people and teams" {
    var h: Harness = undefined;
    const path = repository ++ "/pulls/3/requested_reviewers";
    try h.init(&.{
        .{ .path = repository ++ "/pulls/3", .body = opened },
        .{ .method = .POST, .path = path, .status = 201, .body = "[]" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "pr", "review", "o/r#3", "request", "ann", "bob", "--team", "devs" });
    try std.testing.expectEqualStrings("{\"reviewers\":[\"ann\",\"bob\"],\"team_reviewers\":[\"devs\"]}", h.mock.lastBody(.POST, path).?);
}
