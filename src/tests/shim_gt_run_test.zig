const std = @import("std");
const Harness = @import("../testing/Harness.zig");
const gt = @import("shim_gt.zig");
const expect = std.testing.expectEqualStrings;
const base = "/api/v1/repos/o/r";
const runs = base ++ "/actions/runs";
const run = runs ++ "/54";
const job = base ++ "/actions/jobs/23";
const workflows = base ++ "/contents/.forgejo/workflows";
const file = workflows ++ "/ci.yml";
const dispatch = base ++ "/actions/workflows/ci.yml/dispatches";
const failed =
    \\{"id":54,"index_in_repo":7,"workflow_id":"ci.yml","prettyref":"main","title":"Checks","commit_sha":"aabbccdd","status":"failure","trigger_user":{"login":"alice"}}
;
const job_data =
    \\{"id":23,"run_id":54,"name":"linux","status":"failure","attempt":2,"task_id":128,"runs_on":["x"]}
;
const contents =
    \\[{"type":"file","name":"ci.yml","path":".forgejo/workflows/ci.yml","html_url":"https://test/ci"}]
;
const definition =
    \\{"content":"bmFtZTogQ0kKb246CiAgd29ya2Zsb3dfZGlzcGF0Y2g6CiAgICBpbnB1dHM6CiAgICAgIHJlbGVhc2U6CiAgICAgICAgdHlwZTogYm9vbGVhbgogICAgICAgIHJlcXVpcmVkOiB0cnVlCg=="}
;

test "gt run lists Forgejo runs and keeps run numbers separate from API IDs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runs, .query = "run_number=7", .body = "{\"workflow_runs\":[" ++ failed ++ "]}" },
        .{ .path = runs, .query = "status=failure", .body = "{\"workflow_runs\":[" ++ failed ++ "]}" },
        .{ .path = run, .body = failed },
        .{ .path = run ++ "/jobs", .body = "[" ++ job_data ++ "]" },
        .{ .path = job, .body = job_data },
        .{ .path = workflows, .body = contents },
        .{ .path = file, .body = definition },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "run", "list", "--actor", "alice", "--status", "failure", "--json", "id,attempt,run_number,conclusion,status,workflow" });
    try expect("[{\"attempt\":2,\"conclusion\":\"failure\",\"id\":54,\"run_number\":7,\"status\":\"completed\",\"workflow\":\"CI\"}]\n", h.stdout());
    const url = try std.fmt.allocPrint(h.ctx.alloc, "{s}/o/r/actions/runs/7", .{try h.base()});
    try gt.run(&h, 5, &.{ "run", "view", url, "--exit-status", "--json", "id,run_number" });
    try expect("{\"id\":54,\"run_number\":7}\n", h.stdout());
    try gt.run(&h, 0, &.{ "run", "jobs", "54", "--json", "id,name,run_attempt" });
    try expect("[{\"id\":23,\"name\":\"linux\",\"run_attempt\":2}]\n", h.stdout());
    try gt.run(&h, 6, &.{ "run", "watch", "54", "--expect-head", "deadbeef" });
    try gt.run(&h, 5, &.{ "run", "watch", "54", "--expect-head", "aabb", "--json", "conclusion" });
    try expect("{\"conclusion\":\"failure\"}\n", h.stdout());
}

test "gt run watch and log following time out before the second poll" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = run, .body = "{\"id\":54,\"status\":\"running\"}" },
        .{ .path = run ++ "/jobs", .body = "[]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 3, &.{ "run", "watch", "54", "--timeout", "100ms" });
    try std.testing.expectEqual(1, h.mock.count(.GET, run));
    try gt.run(&h, 3, &.{ "run", "logs", "54", "--follow", "--timeout", "100ms" });
    try std.testing.expectEqual(2, h.mock.count(.GET, run));
}

test "gt run rerun, cancel and delete validate targets and withhold writes during dry runs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = run, .body = failed },
        .{ .path = run ++ "/jobs", .body = "[" ++ job_data ++ "]" },
        .{ .path = job ++ "/rerun", .method = .POST, .status = 204 },
        .{ .path = run, .method = .DELETE, .status = 204 },
        .{ .path = runs ++ "/55", .body = "{\"id\":55,\"status\":\"running\"}" },
        .{ .path = runs ++ "/55/jobs", .body = "[]" },
        .{ .path = runs ++ "/55/cancel", .method = .POST, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 2, &.{ "run", "rerun", "54", "--job", "linux", "--failed" });
    try gt.run(&h, 1, &.{ "run", "rerun", "54", "--job", "other" });
    try gt.run(&h, 0, &.{ "run", "rerun", "54", "--job", "linux", "--dry-run", "--json", "id" });
    try h.expectOut("/actions/jobs/23/rerun");
    try std.testing.expectEqual(0, h.mock.count(.POST, job ++ "/rerun"));
    try gt.run(&h, 0, &.{ "run", "rerun", "54", "--job", "linux" });
    try std.testing.expectEqual(1, h.mock.count(.POST, job ++ "/rerun"));
    try gt.run(&h, 1, &.{ "run", "cancel", "54" });
    try gt.run(&h, 0, &.{ "run", "cancel", "55" });
    try std.testing.expectEqual(1, h.mock.count(.POST, runs ++ "/55/cancel"));
    try gt.run(&h, 2, &.{ "run", "delete", "54" });
    try std.testing.expectEqual(0, h.mock.count(.DELETE, run));
    try gt.run(&h, 0, &.{ "run", "delete", "54", "--yes" });
    try std.testing.expectEqual(1, h.mock.count(.DELETE, run));
}

test "gt run logs selects an attempt and tails each log without timestamps" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = run, .body = failed },
        .{ .path = run ++ "/jobs", .body = "[" ++ job_data ++ "]" },
        .{ .path = job ++ "/logs", .query = "attempt=2", .body = "start\n2026-03-04T12:00:00Z end\n" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "run", "logs", "54", "--tail", "1", "--job", "linux" });
    try expect("end\n", h.stdout());
    try gt.run(&h, 0, &.{ "run", "logs", "54", "--follow", "--timestamps" });
    try expect("start\n2026-03-04T12:00:00Z end\n", h.stdout());
    try gt.run(&h, 2, &.{ "run", "logs", "54", "--follow", "--tail", "4" });
}

test "gt workflow run checks the declared input types and ref before dispatch" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = workflows, .body = contents },
        .{ .path = file, .body = definition },
        .{ .method = .POST, .path = dispatch, .status = 201, .body = "{\"id\":54,\"run_number\":7}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "workflow", "list", "--json", "id,name" });
    try expect("[{\"id\":\"ci.yml\",\"name\":\"CI\"}]\n", h.stdout());
    try gt.run(&h, 0, &.{ "workflow", "view", "CI", "--yaml" });
    try h.expectOut("workflow_dispatch");
    for ([_][]const u8{ "unknown=1", "release=maybe" }) |pair| try gt.run(&h, 2, &.{ "workflow", "run", "ci.yml", "--ref", "main", "-f", pair });
    try gt.run(&h, 2, &.{ "workflow", "run", "ci.yml", "--ref", "main" });
    try std.testing.expectEqual(0, h.mock.count(.POST, dispatch));
    try gt.run(&h, 0, &.{ "workflow", "run", "CI", "--ref", "feat", "-f", "release=0", "--json", "id,url" });
    try expect("{\"id\":54,\"url\":null}\n", h.stdout());
    try expect("{\"ref\":\"feat\",\"inputs\":{\"release\":\"false\"},\"return_run_info\":true}", h.mock.lastBody(.POST, dispatch).?);
}

test "gt run download picks the latest artifact and refuses drive-qualified archive paths" {
    var h: Harness = undefined;
    try h.init(&.{}, .{});
    defer h.deinit();
    const fixtures = @import("actions_test.zig");
    const archive = base ++ "/actions/artifacts/9/zip";
    try fixtures.setRoutes(&h, &.{
        .{ .path = run ++ "/artifacts", .body = "{\"artifacts\":[{\"id\":8,\"name\":\"build\"},{\"id\":9,\"name\":\"build\"}]}" },
        .{ .path = archive, .body = try fixtures.zip(h.ctx.alloc, "C:/bad", "x"), .times = 1 },
        .{ .path = archive, .body = try fixtures.zip(h.ctx.alloc, "a.txt", "ok") },
    });
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "run", "artifact", "list", "54", "--json", "id" });
    try expect("[{\"id\":8},{\"id\":9}]\n", h.stdout());
    try gt.run(&h, 1, &.{ "run", "download", "54", "-n", "build", "-D", "out" });
    try h.expectErr("drive path");
    try gt.run(&h, 0, &.{ "run", "download", "54", "-n", "build", "-D", "out" });
    try expect("ok", try h.tmp.dir.readFileAlloc(std.testing.io, "out/a.txt", h.ctx.alloc, .limited(8)));
}

test "gt run refuses a job URL for an earlier attempt before rerun or logs" {
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = runs, .query = "run_number=7", .body = "{\"workflow_runs\":[" ++ failed ++ "]}" },
        .{ .path = run, .body = failed },
        .{ .path = run ++ "/jobs", .body = "[" ++ job_data ++ "]" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    const url = try std.fmt.allocPrint(h.ctx.alloc, "{s}/o/r/actions/runs/7/jobs/0/attempt/1", .{try h.base()});
    for ([_][]const u8{ "rerun", "logs" }) |action| {
        try gt.run(&h, 1, &.{ "run", action, url });
        try h.expectErr("does not match attempt 1");
    }
    try std.testing.expectEqual(0, h.mock.count(.POST, job ++ "/rerun"));
    try std.testing.expectEqual(0, h.mock.count(.GET, job ++ "/logs"));
}

test "gt workflow escapes YAML on a terminal and omits optional blank answers" {
    const source = "on:\n  workflow_dispatch:\n    inputs:\n      release:\n        type: boolean\n# \x1b[0m\n";
    const enc = std.base64.standard.Encoder;
    var buf: [enc.calcSize(source.len)]u8 = undefined;
    var storage: [buf.len + 32]u8 = undefined;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = workflows, .body = contents },
        .{ .path = file, .body = try std.fmt.bufPrint(&storage, "{{\"content\":\"{s}\"}}", .{enc.encode(&buf, source)}) },
        .{ .method = .POST, .path = dispatch, .status = 201, .body = "{\"id\":54,\"run_number\":7}" },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "workflow", "view", "ci.yml", "--yaml" });
    try expect(source, h.stdout());
    h.ctx.stdin_tty = true;
    h.ctx.stdout_tty = true;
    h.ctx.stdin_data = "\n";
    try gt.run(&h, 0, &.{ "workflow", "view", "ci.yml", "--yaml" });
    try h.expectOut("# ?[0m");
    try gt.run(&h, 0, &.{ "workflow", "run", "ci.yml", "--ref", "main" });
    try expect("{\"ref\":\"main\",\"inputs\":{},\"return_run_info\":true}", h.mock.lastBody(.POST, dispatch).?);
}

test "gt rerun follows transitive dependencies through shared and cyclic jobs only once" {
    const jobs =
        \\[{"id":23,"name":"root","status":"failure"},
        \\ {"id":24,"name":"a","status":"success","needs":["root","b"]},
        \\ {"id":25,"name":"b","status":"success","needs":["root","a"]},
        \\ {"id":26,"name":"leaf","status":"failure","needs":["a","b"]}]
    ;
    var h: Harness = undefined;
    try h.init(&.{
        .{ .path = run, .body = failed },
        .{ .path = run ++ "/jobs", .body = jobs },
        .{ .path = job ++ "/rerun", .method = .POST, .status = 204 },
    }, .{});
    defer h.deinit();
    try gt.setUp(&h);
    try gt.run(&h, 0, &.{ "run", "rerun", "54", "--failed" });
    try std.testing.expectEqual(1, h.mock.count(.POST, job ++ "/rerun"));
    try std.testing.expectEqual(0, h.mock.count(.POST, base ++ "/actions/jobs/26/rerun"));
}
