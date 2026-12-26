# Commits

`smith commit` supports list, view, status, diff, compare, pr.

List commits with an optional ref, `--path` and `--limit`. Use `-R` for
the repository. Reads use `/commits`, `/git/commits/{ref}`,
`/commits/{sha}/statuses` and `/commits/{sha}/pull`. Native `status` returns
1 on failure and 8 while pending.

`compare` accepts two refs or a triple-dot range and calls `/compare/{base}...{head}`.
`diff` requests a patch or diff by SHA. `--path`, `--exclude`, `--name-only`,
`--name-status` and `--stat` operate on a diff.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/commit.zig`
- `src/shim/gt_commit.zig`
