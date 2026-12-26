# Instance administration

`smith admin` supports user, org, email, cron.

These operations require instance permissions. `user` lists, views,
creates, edits, renames and deletes accounts, and manages SSH keys.
The API uses `/admin/users` and user-specific paths. Pass `--password-file`
with a file or `-` for stdin. Edits preserve the login source. Explicit
`--admin=false` removes administrator rights. Deletion accepts `--purge`
and requires confirmation or `--yes`.

`org list` reads `/admin/orgs`. `org create --owner` creates for a specific
user. `email list --query` searches `/admin/emails/search`. `cron list`
and `cron run` use `/admin/cron`. Badge operations are unavailable.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/organization.zig`
- `src/shim/gt_admin.zig`
