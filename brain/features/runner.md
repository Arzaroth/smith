# Actions runners

`smith runner` supports list, view, delete, token.

Choose a repository with `-R`, an organization with `--org`, your
account with `--user` or the instance with `--global`. These map to a
prefix of `/repos/{owner}/{repo}`, `/orgs/{org}`, `/user` or `/admin`.
The suffix is `/actions/runners`, with a runner ID for reads or deletion.
Listing accepts `--limit` and `--json`. Deletion requires confirmation.

`token` reads `/actions/runners/registration-token`. Treat its output
as a secret. The gt layer refuses runner groups and enable or disable
operations on Forgejo.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/runner.zig`
- `src/cmd/owner.zig`
- `src/shim/gt_runner.zig`
