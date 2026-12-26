# run

Forgejo Actions runs (`/repos/{o}/{r}/actions/...`). A run is named by its
API id (what `run list` prints); the number in the web URL is
`index_in_repo`. Without an id, `view` and `watch` take the latest run of the
current branch.

| Command | Endpoints |
|---|---|
| `run list` | `GET .../actions/runs?ref=refs/heads/<b>&status=&event=&workflow_id=&head_sha=` |
| `run view [--log \| --log-failed] [-j id]` | `GET .../actions/runs/{id}`, `.../runs/{id}/jobs`, `.../actions/jobs/{job}/logs` |
| `run watch` | polls `GET .../actions/runs/{id}` and its jobs every `-i` seconds (default 3) |
| `run cancel` | `POST .../actions/runs/{id}/cancel` |
| `run rerun <id>` | `POST .../actions/runs/{id}/rerun` |
| `run rerun --job <id>` | `POST .../actions/jobs/{id}/rerun` |
| `run download` | `GET .../actions/runs/{id}/artifacts`, `GET .../actions/artifacts/{id}/zip` |

- Statuses: `success`; `failure` and `cancelled` count as failed; `skipped`;
  `waiting`, `running`, `blocked` and `unknown` as pending. `watch` stops
  on a `blocked` run with `need_approval` (a run from a fork waiting for
  someone to approve it, which no amount of waiting fixes) with exit 8, and
  on `unknown` with exit 1; a run `blocked` only because a job waits on
  another (`needs:`) is watched on.
- `--exit-status` exits 1 for a failed run and, on `view`, 8 for one still
  running.
- Log lines are prefixed with the job name and a tab.
- `download` unpacks each artifact into `-D/<name>/` (through a temporary
  zip file streamed from the server, which `std.zip` needs), `-n` globs pick
  artifacts, expired ones are skipped with a warning. A destination that
  already exists is refused rather than merged into, and artifact names must
  be plain file names.
- Forgejo 17+ can rerun a completed run or a completed job and its
  dependents, even while the parent run is active. Use the job ID printed
  by `run view`. If both IDs are given, the job wins with a warning.

## Jobs and artifacts

`run jobs`, `run artifacts` and `run delete` use the repository's
`/actions/runs/{id}` endpoints. Run URLs carry the repository index.
The reader checks the resolved run number and any job attempt before
acting. Downloaded files are checked for traversal and drive prefixes.
See [runners](runner.md) for registration and removal.

## Sources

- `src/shim/gt_run.zig`
- `src/shim/gt_actions.zig`
- `src/shim/gt_artifact.zig`
- `src/unpack.zig`

- `src/cmd/run.zig`
- `src/tests/run_test.zig`
