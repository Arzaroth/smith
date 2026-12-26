# Tags

`smith tag` supports list, view, create, delete, protect, unprotect, protection.

Use `-R` for the repository, `--target` for the ref and `--message` for
an annotated tag. The repository endpoints are `/tags` and `/git/tags/{sha}`.
Use `--yes` for unattended deletion.

`protect` accepts several patterns with `--allow-user` and `--allow-team`.
`protection list` reads `/tag_protections`. A matching pattern updates the
rule by ID. `unprotect` deletes a rule after confirmation.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/tag.zig`
- `src/shim/gt_tag.zig`
