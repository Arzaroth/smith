# Native stacks

`src/cmd/stack.zig` owns the command tree, layer selection and replay.
`src/glab/stack.zig` derives the glab flag lists from that tree and passes
the parsed arguments to the same handlers. The two modes share
`smith-stacks.json` in Git's common directory. `src/state.zig` locks a
separate file and replaces JSON with an owner-only temporary file.

A layer records its branch and previous parent commit. When a parent
changes, Smith rebases the original range onto the new parent with a
detached HEAD. The replay records the worktree, original branch, old tips,
new order and progress. Git updates the branches together with
`update-ref --stdin`, checking each old tip. Recovery must run from
the initiating worktree. Git hooks and credentials remain Git's.

`src/cmd/stack_publish.zig` checks the selected repository, imports
fast-forward edits, handles merged layers and leases each push against
the last observed tip. It records the pull request number after creation.
The stack tests use temporary Git repositories and cross both parsers.
See the [user guide](../../docs/stacks.md) for examples.
