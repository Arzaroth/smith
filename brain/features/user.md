# User profiles

`smith user` supports view, search, activity, starred, following, followers, follow, unfollow, blocked, block, unblock, edit.

Use `--hostname` for a specific server. Reads use `/user`, `/users/{name}`
and `/users/search`. List commands accept `--limit` and `--json`.
Follow and unfollow use `/user/following/{name}`. Blocking and unblocking
use the instance's `/user/block` and `/user/unblock` endpoints.

`edit` accepts profile fields, including `--name`, `--bio`, `--pronouns`,
`--location`, `--website`, email and activity visibility. An empty text
clears a field. fj exposes separate subcommands for these edits.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/user.zig`
- `src/shim/fj_user.zig`
- `src/shim/gt_user.zig`
