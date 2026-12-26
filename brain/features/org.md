# Organizations

`smith org` supports list, view, create, edit, delete, member, activity, visibility, label.

Organizations use `/orgs` and `/orgs/{org}`. Profile options include
`--visibility`, `--full-name`, `--description` and `--website`.
`member list|remove|publicize|conceal` operates on the organization's
members or public members. `visibility --set public|private` changes the
signed-in user's membership visibility. `activity` reads its feed.

`org label list|create|edit|delete` takes the organization first, binding
the label operation to `/orgs/{org}/labels`. The clone plays no role.
See [teams](team.md) for access grants.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/organization.zig`
- `src/shim/gt_org.zig`
- `src/shim/fj_org.zig`
- `src/shim/gt_label.zig`
