# workflow, secret, variable

**workflow**
- `list`: the workflow files of the first of `.forgejo/workflows`,
  `.gitea/workflows`, `.github/workflows` that exists, read through
  `/repos/{o}/{r}/contents/{dir}` (Forgejo has no workflow listing endpoint).
- `run <file>`: `POST .../actions/workflows/{file}/dispatches` with `ref`
  (`-r`, else the repository's default branch, as gh does), `inputs` from
  repeated `-F key=value` (`@file` reads the value from a file) and
  `-f key=value` (taken literally), and `return_run_info`, whose run id is offered to
  `smith run watch`. The workflow must declare `workflow_dispatch`.

**secret** and **variable** act on the current repository, an organization
(`--org`) or your account (`--user`):

| | Repository | Organization | User |
|---|---|---|---|
| secrets | `/repos/{o}/{r}/actions/secrets` | `/orgs/{org}/actions/secrets` | `/user/actions/secrets` (set and delete only) |
| variables | `/repos/{o}/{r}/actions/variables` | `/orgs/{org}/actions/variables` | `/user/actions/variables` |

- `secret set` reads the value from `--body`, else a no-echo prompt on a
  terminal, else stdin (trailing newline dropped). Values cannot be read back.
  `--body` puts the value in the process list, so its help steers to stdin.
- `secret delete` and `variable delete` ask first on a terminal and need
  `--yes` without one, like every other deletion.
- `variable set` tries `PUT` (update) and falls back to `POST` (create) on a
  404; `variable get` prints the value.

## Workflow inspection

`workflow view` reads the definition at an optional `--ref`, opens it
with `--web` or prints it with `--yaml`. The reader discovers workflows
in repository files. A dispatch validates declared inputs. A server may
return a run ID without a web URL.

## Sources

- `src/shim/gt_workflow.zig`

- `src/cmd/workflow.zig`
- `src/cmd/secret.zig`
- `src/tests/actions_test.zig`
