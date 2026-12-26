# Project boards

`smith project` and `gt project` manage Forgejo 18 boards. Unlike gh,
they use the repository by default. Choose `-R OWNER/REPO`, `--org NAME`
or `--account` for the corresponding collection under `/repos`, `/orgs`
or `/users`. The API token needs project access.

- `list` filters by `--state open|closed|all` before applying `--page`
  and `--limit`. The default is open. `view --web` opens the board.
- Select a project by ID or title. `--by-name` treats digits as a title.
  `create` takes a title argument or `--title`. Use `--force` to update
  a matching title. Use `--board-template` for initial columns in smith
  and `--template` in gt. Smith reserves `--template` for output.
- `edit` accepts `--title`, `--description` and `--card-type`. Forgejo
  ignores an empty description on update, so smith refuses to clear one.
  `close` and `reopen` set the status. PATCH returns 204, followed by
  GET for the updated board. `delete` requires confirmation or `--yes`.
  Multiple selections are resolved before the first write.
- Forgejo omits creation and update timestamps and issue counts from its
  board response. Those fields are null in JSON. The API does not expose
  board workflows or moving a card between columns.

## Sources

- `src/cmd/project.zig`
- `src/shim/gt_project.zig`
- `src/capabilities.zig`
- `src/tests/shim_gt_project_test.zig`
