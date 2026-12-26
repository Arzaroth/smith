# Packages

`smith package` supports list, versions, view, upload, delete, link, unlink.

The native command selects `--hostname` and `--owner`, defaulting to the
signed-in user. `list` filters by `--type` and `--search`. `versions` filters
the owner's `/packages/{owner}` collection by type and exact name.
`view` with no version picks the newest creation time, then loads files.
Read commands accept `--json`.

`upload` sends generic package files to `/api/packages/{owner}/generic/...`.
`delete` removes one version after confirmation or `--yes`. `link` and
`unlink` change the repository association. gt can infer an owner from
the clone and requests collection deletion with `--all`.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/package.zig`
- `src/packages.zig`
- `src/shim/gt_package.zig`
