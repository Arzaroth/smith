# Wiki pages

`smith wiki` supports list, view, create, edit, delete, history, clone.

Use `-R` to choose a repository, `--web` to open a page and `--json`
for API output on reads. The API under `/repos/{owner}/{repo}/wiki`
uses `/pages`, `/page/{title}`, `/new` and `/revisions/{title}`.
Page content goes over the API as base64. Create and edit accept
`--body`, `--body-file` or the editor, plus a commit message.

`clone` gets the repository's clone URL and uses the wiki Git repository.
It accepts `--path`, `--ssh` and `--identity-file`. gt calls history
`revisions`. fj calls the list `contents`.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/wiki.zig`
- `src/wiki.zig`
- `src/shim/fj_wiki.zig`
- `src/shim/gt_wiki.zig`
