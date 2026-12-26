# Teams

`smith team` supports list, view, create, edit, delete, member, repo.

Use `team list ORG` and `team view ORG/TEAM`. Lookup uses
`/orgs/{org}/teams/search` and checks the organization before changing
`/teams/{id}`. Creation uses the organization's team collection. Pass
`--permission` for a general policy or repeated `--unit repo.code=read`
for specific permissions. Editing merges units unless `--unit-replace`
is given. Explicit false values can revoke access.

`member` and `repo` each support list, add and remove under `/teams/{id}`.
Use `--yes` after checking the target of an unattended removal. fj puts
teams under `org team`. Native smith and gt use `team`.

This group extends the gh command set for Forgejo. See the [shim inventory](../../docs/shims/README.md) for command and flag mappings.

## Sources

- `src/cmd/organization.zig`
- `src/shim/gt_org.zig`
- `src/shim/fj_org.zig`
