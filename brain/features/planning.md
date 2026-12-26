# label, milestone

**label** (`/repos/{o}/{r}/labels`): `list`, `create <name>` (`-c rrggbb`,
with or without `#`; a random colour otherwise; `-d`, `--exclusive` for a
scoped label), `edit <name>` (`-n` renames), `delete <name>`, and `clone
<source-repo>`, which creates the source's labels missing here and, with
`--force`, overwrites those that exist. Labels are found by name,
case-insensitively.

**milestone** (`/repos/{o}/{r}/milestones`): `list` (`-s open|closed|all`,
with progress as closed/total), `view`, `create <title>` (`--due
YYYY-MM-DD`, stored as the end of that day in the local zone, `-d`), `edit`, `close`,
`reopen`, `delete`. A milestone is named by title or id: Forgejo's
`/milestones/{id}` accepts either. Due dates show as the local day they fall on, whatever
zone Forgejo answers in (it uses its own); the offset comes from
`src/localtime.zig`, see
[../architecture/output.md](../architecture/output.md).

`issue list`, `issue create`, `issue edit` and `pr create` take
`-m/--milestone`, resolved to an id through the same endpoint before
anything is written.

## Bulk operations

`label export` and `label import` transfer definitions, with `--org` for
an organization. `milestone issue list|add|remove` targets a milestone
by number or `--by-name` and can update multiple items. Organization
label commands are also documented under [organizations](org.md).

## Sources

- `src/shim/gt_label.zig`
- `src/shim/gt_milestone.zig`

- `src/cmd/label.zig`
- `src/cmd/milestone.zig`
- `src/cmd/common.zig` (`milestoneId`)
- `src/tests/planning_test.zig`
