# Branches

`smith branch` supports list, view, create, rename, delete, protection.

Use `-R` to select the repository. The commands operate on the server
through `/repos/{owner}/{repo}/branches`. An optional `--source` selects
the starting ref. Deleting a branch needs confirmation or `--yes`.

`protection list|view|set|delete` uses `/branch_protections` under the same
repository. Set a rule with `--required-approvals`, repeated `--allow-push`
and `--status-check`. The two explicit clearing options are `--no-push`
and `--no-status-check`. The gt front end uses `protect` and `unprotect`.
Forgejo has no merge queue API.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/branch.zig`
- `src/shim/gt_branch.zig`
