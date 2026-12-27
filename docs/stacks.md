# Stacked pull requests

A stack is an ordered set of local Git branches. The first pull request
targets the base branch. Each later one targets the branch before it.
Both command modes share the branches and stack metadata. You can start
in one mode and finish in the other.

## Build a stack

Start on a local branch that already exists on the selected Forgejo remote.
Use a short stack name that Git can use in a branch name.

```sh
git switch main
smith stack create menu
smith stack save -m 'Add the menu model' src/menu.zig
smith --mode glab stack save -m 'Render the menu' src/view.zig
smith stack list
smith stack sync
```

Each save commits the index, including any paths you supplied, on a new
branch. Use `-a` for all modified and deleted tracked files. Use `-m` or
`-d` to supply a commit message. With an interactive terminal you can
leave it out to use your editor.

For existing linear commits, use `smith stack infer --all --name menu
main..HEAD`. The left side must be a local branch. Without `--all`, choose
which commits end layers. Inference creates new branch names pointing to
the selected commits and leaves the original branch intact.

## Navigate and revise

`first`, `prev`, `next` and `last` check out layers. `move` prompts for a
layer number or branch. `switch NAME` checks out another stack's tip.
`delete NAME` forgets the stack and keeps the local and remote branches.

```sh
smith stack first
smith stack amend -a
smith stack sync --skip-push
smith stack last
```

Amend normally keeps the message. Use `--reword -m 'New title'` to update
only the message. Sync replays subsequent layers on their new parents.
`--skip-push` keeps the operation local. Combine it with `--update-base` to
use the local base branch. Otherwise `--update-base` fetches the remote base.

To reorder, give every branch once, from bottom to top, or use the editor
by running `smith stack reorder` without arguments.

```sh
smith stack reorder smith/menu/2 smith/menu/1
```

Start a replay with a clean worktree. Smith refuses to replay layers that
contain merge commits because flattening them can lose merge resolutions. If Git stops on a conflict, edit and
stage the affected files, then use `smith stack reorder --continue`.
`smith stack reorder --abort` cancels the replay. These commands also
recover a replay started by sync. Run them in the original worktree.
Use Smith to continue a conflict so it can verify the active Git operation.
If the rebase ended outside Smith before its result was recorded, save any
detached work, run `smith stack reorder --abort` and retry. If Git has
already committed the branch updates, use `--continue` to finish saving
the new order. Run sync again to publish after recovery.

## Publish and follow reviews

`smith stack sync` checks the remote, fast-forwards layers with remote
edits when possible and stops on divergence. A stack is bound to the
Forgejo repository selected for its first online sync. Use `-R OWNER/REPO`
to select a matching Git remote. Smith requires a single matching push
destination and pushes the layer tips atomically with explicit leases.

Sync creates pull requests and updates their targets after a reorder.
`--label`, `--assignee`, `--reviewer` and `--template` apply to new requests.
The template can be a local file or a name under
`.forgejo/PULL_REQUEST_TEMPLATE`. Use `--skip-mr-creation` or
`--skip-mr-retargeting` to disable those steps individually. Git push and
the Forgejo requests are separate operations. Rerunning sync discovers
existing open pull requests. Smith records the intended tips before pushing
and compares them with the remote on retry. If someone advanced the remote
after a successful push, Smith verifies that the remote still contains
the published commit and checks for local divergence before fast-forwarding.
It also retains outstanding
reviewer requests and checks which reviewers are already assigned.

Once the bottom request merges into the base, sync retires its layer and
replays the remaining layers onto the updated base. The local branch
remains available for inspection. Out-of-order merges and rewritten remote
history require manual reconciliation. Use `smith --mode glab repo prune
--dry-run` to preview cleanup.
