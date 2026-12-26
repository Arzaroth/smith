const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const fj = @import("shim_fj.zig");

test "fj issue close validates each explicit server and the repository root before writing" {
    var h: Harness = undefined;
    const endpoint = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{.{ .method = .PATCH, .path = endpoint, .body = "{\"number\":7,\"title\":\"One\",\"state\":\"closed\"}" }}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.clone("clone", "o", "r");
    const a = h.arena.allocator();
    const base = try h.base();
    const authority = base["http://".len..];
    const qualified = try std.fmt.allocPrint(a, "{s}/o/r#7", .{authority});
    const secure = try std.fmt.allocPrint(a, "https://{s}", .{authority});
    const secure_repo = try std.fmt.allocPrint(a, "{s}/o/r#7", .{secure});

    try h.git(&.{ "-C", "clone", "remote", "add", "different", "https://other.invalid/o/r" });
    try h.git(&.{ "-C", "clone", "remote", "add", "nested", "git@other.invalid:prefix/o/r.git" });
    try h.git(&.{ "-C", "clone", "remote", "add", "secure", try std.fmt.allocPrint(a, "{s}/o/r", .{secure}) });
    try fj.run(&h, 2, &.{ "issue", "close", "7", "--remote", "nested" });
    try fj.run(&h, 2, &.{ "issue", "close", "git@other.invalid:prefix/o/r.git#7" });
    try fj.run(&h, 2, &.{ "issue", "close", "o/r?x#7" });
    try fj.run(&h, 2, &.{ "issue", "close", "other.invalid:123/r#7" });
    try fj.run(&h, 2, &.{ "issue", "close", "other.invalid:98765/o/r#7" });
    try fj.run(&h, 2, &.{ "issue", "close", "https://a%40b@other.invalid/o%2Fr/r#7" });
    try fj.run(&h, 2, &.{ "--host", "other.invalid", "issue", "close", qualified, "-w", "stop" });
    try fj.run(&h, 2, &.{ "issue", "close", qualified, "--remote", "different" });
    try fj.run(&h, 2, &.{ "--host", secure, "issue", "close", "o/r#7" });
    try fj.run(&h, 2, &.{ "issue", "close", secure_repo });
    try fj.run(&h, 2, &.{ "issue", "close", "7", "--remote", "secure" });
    try std.testing.expectEqual(0, h.mock.requests.items.len);

    try fj.run(&h, 0, &.{ "--host", base, "issue", "close", qualified, "--remote", "origin" });
    try std.testing.expectEqual(1, h.mock.count(.PATCH, endpoint));
    const escaped = try std.fmt.allocPrint(a, "http://alice%40example.org@{s}/o/r.git", .{authority});
    try h.git(&.{ "-C", "clone", "remote", "add", "escaped", escaped });
    try fj.run(&h, 0, &.{ "issue", "close", "7", "--remote", "escaped" });
    try std.testing.expectEqual(2, h.mock.count(.PATCH, endpoint));
}

test "fj issue close comments first and prints what it closed" {
    var h: Harness = undefined;
    const issue = "/api/v1/repos/o/r/issues/7";
    try h.init(&.{
        .{ .method = .POST, .path = issue ++ "/comments", .status = 201, .body = "{\"id\":4}" },
        .{ .method = .PATCH, .path = issue, .body = "{\"number\":7,\"title\":\"One\",\"state\":\"closed\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "close", "o/r#7", "-w", "all done" });
    try std.testing.expectEqualStrings("Closed issue #7: \"One\"\n", h.stdout());
    try std.testing.expectEqualStrings("{\"body\":\"all done\"}", h.mock.lastBody(.POST, issue ++ "/comments").?);
    try fj.run(&h, 2, &.{ "issue", "close", "o/r#x" });
}

const repository = "/api/v1/repos/o/r";

/// An editor for `ctx.editText`, by absolute path.
fn editor(h: *Harness, body: []const u8) !void {
    try h.env.put("SMITH_EDITOR", try h.script("editor", body));
}

test "fj issue create sends a title, a body and a milestone's ID" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repository ++ "/issue_config", .body = "{\"blank_issues_enabled\":true}" },
        .{ .path = repository ++ "/issue_templates", .body = "[]" },
        .{ .path = repository ++ "/milestones", .query = "name=v1", .body = "[{\"id\":5,\"title\":\"v1.1\"},{\"id\":4,\"title\":\"v1\"}]" },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":9,\"title\":\"Hey\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "create", "-r", "o/r", "Hey", "--body", "you" });
    try std.testing.expectEqualStrings("{\"title\":\"Hey\",\"body\":\"you\"}", h.mock.lastBody(.POST, repository ++ "/issues").?);
    try h.expectErr("created issue #9: Hey");

    try fj.run(&h, 0, &.{ "issue", "create", "-r", "o/r", "Hey", "--body", "you", "--milestone", "v1" });
    try std.testing.expect(std.mem.indexOf(u8, h.mock.lastBody(.POST, repository ++ "/issues").?, "\"milestone\":4") != null);

    try editor(&h, "#!/bin/sh\nprintf 'typed' > \"$1\"\n");
    try fj.run(&h, 0, &.{ "issue", "create", "-r", "o/r", "Hey" });
    try std.testing.expectEqualStrings("{\"title\":\"Hey\",\"body\":\"typed\"}", h.mock.lastBody(.POST, repository ++ "/issues").?);

    try fj.run(&h, 2, &.{ "issue", "create", "-r", "o/r", "Hey", "--body", "you", "--web" });
    try fj.run(&h, 1, &.{ "issue", "create", "-r", "o/r", "Hey", "--template", "none" });
    try h.expectErr("does not have any issue templates");
    try std.testing.expectEqual(3, h.mock.count(.POST, repository ++ "/issues"));
}

const form =
    \\name: Bug
    \\about: Something broke
    \\labels: [bug]
    \\body:
    \\  - type: input
    \\    id: version
    \\    attributes:
    \\      label: Version
    \\    validations:
    \\      required: true
    \\  - type: checkboxes
    \\    id: terms
    \\    attributes:
    \\      label: Terms
    \\      options:
    \\        - label: Agreed
;

test "fj issue create fills a form in through the editor" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = repository ++ "/issue_config", .body = "{\"blank_issues_enabled\":true}" },
        .{ .path = repository ++ "/issue_templates", .body = "[{\"name\":\"Bug\",\"about\":\"Something broke\",\"file_name\":\".forgejo/issue_template/bug.yaml\"}]" },
        .{ .path = repository ++ "/raw/.forgejo%2Fissue_template%2Fbug.yaml", .body = form, .content_type = "text/plain" },
        .{ .path = repository ++ "/labels", .body = "[{\"id\":3,\"name\":\"bug\"}]" },
        .{ .method = .POST, .path = repository ++ "/issues", .status = 201, .body = "{\"number\":9,\"title\":\"x\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "templates", "-r", "o/r" });
    try h.expectOut("bug - Bug\n> Something broke\n");

    try editor(&h,
        \\#!/bin/sh
        \\form=$(sed 's/^> *$/> 1.2/;s/\[ \]/[x]/' "$1") || exit 1
        \\printf '%s\n' "$form" > "$1"
        \\
    );
    try fj.run(&h, 0, &.{ "issue", "create", "-r", "o/r", "x", "--template", "bug" });
    const sent = h.mock.lastBody(.POST, repository ++ "/issues").?;
    try std.testing.expect(std.mem.indexOf(u8, sent, "### Version\\n\\n1.2\\n\\n### Terms\\n\\n- [x] Agreed\\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, sent, "\"labels\":[3]") != null);

    try editor(&h, "#!/bin/sh\ntrue\n");
    try fj.run(&h, 1, &.{ "issue", "create", "-r", "o/r", "x", "--template", "bug" });
    try h.expectErr("missing required field");
    try fj.run(&h, 1, &.{ "issue", "create", "-r", "o/r", "x" });
    try h.expectErr("uses issue templates");
    try std.testing.expectEqual(1, h.mock.count(.POST, repository ++ "/issues"));
}

test "fj issue edit changes one thing at a time" {
    var h: Harness = undefined;
    const issue = repository ++ "/issues/7";
    try h.init(&.{
        .{ .path = issue, .body = "{\"number\":7,\"title\":\"One\",\"body\":\"old\",\"state\":\"open\"}" },
        .{ .method = .PATCH, .path = issue, .status = 201, .body = "{\"number\":7,\"title\":\"Two\"}" },
        .{ .path = issue ++ "/comments", .body = "[{\"id\":40,\"body\":\"a\"},{\"id\":41,\"body\":\"b\"}]" },
        .{ .method = .PATCH, .path = repository ++ "/issues/comments/41", .body = "{\"id\":41}" },
        .{ .path = repository ++ "/labels", .body = "[{\"id\":3,\"name\":\"bug\"},{\"id\":4,\"name\":\"ui\"}]" },
        .{ .path = repository, .body = "{\"owner\":{\"login\":\"o\"}}" },
        .{ .path = "/api/v1/orgs/o/labels", .status = 404, .body = "{}" },
        .{ .method = .POST, .path = issue ++ "/labels", .body = "[]" },
        .{ .method = .DELETE, .path = issue ++ "/labels/ui", .status = 204 },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "title", "Two" });
    try std.testing.expectEqualStrings("{\"title\":\"Two\"}", h.mock.lastBody(.PATCH, issue).?);

    try editor(&h, "#!/bin/sh\necho more >> \"$1\"\n");
    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "body" });
    try std.testing.expectEqualStrings("{\"body\":\"oldmore\\n\"}", h.mock.lastBody(.PATCH, issue).?);
    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "comment", "1", "new" });
    try std.testing.expectEqualStrings("{\"body\":\"new\"}", h.mock.lastBody(.PATCH, repository ++ "/issues/comments/41").?);
    try fj.run(&h, 1, &.{ "issue", "edit", "o/r#7", "comment", "2", "new" });

    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "labels", "-a", "bug", "-r", "ui" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, issue ++ "/labels/ui"));
    try std.testing.expectEqualStrings("{\"labels\":[3]}", h.mock.lastBody(.POST, issue ++ "/labels").?);
    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "labels", "-a", "nah" });
    try h.expectOut("'nah' doesn't exist");
    try std.testing.expectEqual(1, h.mock.count(.POST, issue ++ "/labels"));

    try fj.run(&h, 0, &.{ "issue", "edit", "o/r#7", "milestone", "--unset" });
    try std.testing.expectEqualStrings("{\"milestone\":0}", h.mock.lastBody(.PATCH, issue).?);
}

test "fj issue comment takes its text from an argument, a file or the editor" {
    var h: Harness = undefined;
    const comments = repository ++ "/issues/7/comments";
    try h.init(&.{.{ .method = .POST, .path = comments, .status = 201, .body = "{\"id\":4}" }}, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "body.md", .data = "piped" });
    try fj.run(&h, 0, &.{ "issue", "comment", "o/r#7", "word" });
    try std.testing.expectEqualStrings("{\"body\":\"word\"}", h.mock.lastBody(.POST, comments).?);
    try fj.run(&h, 0, &.{ "issue", "comment", "o/r#7", "--body-file", "body.md" });
    try std.testing.expectEqualStrings("{\"body\":\"piped\"}", h.mock.lastBody(.POST, comments).?);
    try fj.run(&h, 2, &.{ "issue", "comment", "o/r#7", "word", "--body-file", "-" });
    try editor(&h, "#!/bin/sh\nexit 3\n");
    try fj.run(&h, 1, &.{ "issue", "comment", "o/r#7" });
    try std.testing.expectEqual(2, h.mock.count(.POST, comments));
}

test "fj issue links other issues, of other repositories too" {
    var h: Harness = undefined;
    const path = repository ++ "/issues/7/dependencies";
    try h.init(&.{
        .{ .method = .POST, .path = path, .status = 201, .body = "{}" },
        .{ .method = .DELETE, .path = path, .status = 201, .body = "{}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 0, &.{ "issue", "depend", "add", "o/r#7", "3", "p/q#4" });
    try std.testing.expectEqualStrings("Added 2 dependencies to #7\n", h.stdout());
    try std.testing.expectEqual(2, h.mock.count(.POST, path));
    try std.testing.expectEqualStrings("{\"index\":4,\"owner\":\"p\",\"repo\":\"q\"}", h.mock.lastBody(.POST, path).?);
    try fj.run(&h, 0, &.{ "issue", "depend", "remove", "o/r#7", "3", "4" });
    try std.testing.expectEqualStrings("Removed 2 dependencies from #7\n", h.stdout());
    try fj.run(&h, 1, &.{ "issue", "depend", "add", "o/r#7", "https://elsewhere.test/o/r#3" });
    try std.testing.expectEqual(2, h.mock.count(.POST, path));
}

test "fj milestone acts only on the milestone with that very title" {
    var h: Harness = undefined;
    const list = repository ++ "/milestones";
    try h.init(&.{
        .{ .path = list, .query = "name=v1", .body = "[{\"id\":5,\"title\":\"v1.1\"},{\"id\":4,\"title\":\"V1\"}]" },
        .{ .path = list, .query = "name=v", .body = "[{\"id\":5,\"title\":\"v1.1\"}]" },
        .{ .method = .DELETE, .path = list ++ "/4", .status = 204 },
        .{ .method = .PATCH, .path = list ++ "/4", .body = "{\"id\":4,\"title\":\"v2\",\"state\":\"closed\",\"created_at\":\"2026-01-02T03:04:05Z\",\"updated_at\":\"2026-01-02T03:04:05Z\"}" },
    }, .{});
    defer h.deinit();
    try fj.setUp(&h);
    try fj.run(&h, 1, &.{ "milestone", "delete", "-r", "o/r", "v" });
    try h.expectErr("Could not find the specified milestone");
    try fj.run(&h, 0, &.{ "milestone", "edit", "-r", "o/r", "v1", "--new-title", "v2", "--state", "closed" });
    try std.testing.expectEqualStrings("{\"title\":\"v2\",\"state\":\"closed\"}", h.mock.lastBody(.PATCH, list ++ "/4").?);
    try fj.run(&h, 0, &.{ "milestone", "delete", "-r", "o/r", "v1" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, list ++ "/4"));
}

test "fj issue editor preserves a quoted argument and appends the path separately" {
    if (@import("../platform.zig").windows) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try h.env.put("SMITH_EDITOR",
        \\sh -c "printf edited >> \$0"
    );
    try std.testing.expectEqualStrings("before edited", try h.ctx.editText("draft.md", "before "));
    try h.env.put("SMITH_EDITOR", "  ");
    try std.testing.expectError(error.Reported, h.ctx.editText("draft.md", ""));
    try h.env.put("SMITH_EDITOR", "cat '");
    try std.testing.expectError(error.Reported, h.ctx.editText("draft.md", ""));
}

test "fj issue forms reject an untouched required textarea" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    try editor(&h, "#!/bin/sh\ntrue\n");
    const text = "body: [{type: textarea, attributes: {label: Details}, validations: {required: true}}]";
    try std.testing.expectError(error.Reported, @import("../shim/fj_form.zig").fill(&h.ctx, .{ .form = true, .text = text }, null));
    try h.expectErr("missing required field");
}
