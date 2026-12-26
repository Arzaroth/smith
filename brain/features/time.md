# Time tracking

`smith time list [<issue>]` reads repository or issue time entries. It accepts
`-R`, `--user`, `--limit` and `--json`. Use `--mine` by itself for the signed-in
user's entries across repositories. `time status` reads running stopwatches
from `/user/stopwatches`. Both print Forgejo objects with `--json`.

`time create <issue> <duration>` posts whole seconds to the issue's
`/times` endpoint. For example, `1h30m` records 5400 seconds. `time delete
<issue> <entry-id>` deletes that entry. `time reset <issue>` clears your
entries on the issue. Both require confirmation or `--yes`.

`time start <issue>` and `time stop <issue>` post to `/stopwatch/start` and
`/stopwatch/stop` under the issue. Stopping logs the elapsed time. To discard
it, `time cancel <issue>` asks before deleting `/stopwatch/delete`.

gh has no time command. gt uses the same writes, adds date filters, paging and
page totals, and flattens issue and repository fields for JSON.

## Sources

- `src/cmd/time.zig`, `src/tracking.zig`, `src/shim/gt_time.zig`
- `src/tests/time_test.zig`, `src/tests/shim_gt_time_test.zig`
- `tools/compare/gt-metadata.txt`
