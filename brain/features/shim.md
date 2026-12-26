# Standing in for gt, fj and glab

Under the names `gt` (Gitea CLI), `fj` (forgejo-cli) and `glab` (GitLab CLI),
smith uses its own logins to answer tools that expect those commands.
T3 Code is one. Why it is built this way: [decisions](../decisions.md).

**The name decides.** `main` asks `Tool.called(argv[0])` and hands over to
`Tool.run`. Each tool controls argument parsing and help.

**One tool is three things**:

- `src/shim/<tool>.zon`, its recorded grammar: every command with its aliases,
  arity, flags and JSON fields. Generated, never edited.
- `answers` in `src/shim/<tool>.zig`: what smith does for a command, and in
  `takes` every flag it honours. `Tool.validate` checks both against the
  grammar at compile time.
- `refusals`: commands that will never have an answer, and why.

`surface.parse` reads arguments in the tool's dialect. cobra (gt and glab) takes global
flags anywhere and values only attached to an optional flag; clap (fj) also
takes arguments ahead of a subcommand. A command without an answer or a flag
outside `takes` is a usage error. `Tool.pending` counts the commands left; a
test for each tool pins the number, so it can only change on purpose.

Exit codes are the tool's (`exit`): gt has 2 for usage and 4 for a missing
login, fj 2 for usage and 1 for the rest. With `GITEA_CLI_ERROR_FORMAT=json` a
gt failure is one JSON object, after any head `api --include` printed.

**gt JSON** (`output.zig`): `--json <fields>` prints sorted keys, minified in a
pipe, null for a field without a value. `--csv`, `--jq` and `--template` go
through the same code.

**gt's lists and views** (`gt_read.zig`) ask the API themselves instead of
going through smith's commands, because gt's fields differ from both the API's
and smith's. `shape.zig` holds each object as a table: field, where the API
keeps it, what it becomes. A compile-time check fails when the recorded grammar
has a field no table gives. Fields that cost a request (`reviews`,
`review_decision`, `merged_by`, `blocked_by`) are only fetched when asked for.
Their text output is smith's own.

**gt's repository** (`gt_target.zig`): an argument's URL, `--repo`,
`GITEA_CLI_REPO`, `--remote`, git config `gt.repository`, smith's default
remote, the remote the branch tracks, `upstream`, `origin`, then the others if
they agree. Two that disagree are an error.

**Which server and login.** gt: `--host`, `GITEA_CLI_HOST`,
`GITEA_INSTANCE_URL`, then smith's default. `GITEA_TOKEN` replaces the login on
the instance the environment names and is an error (exit 4) anywhere else. fj: `--remote`, `--host`, the clone's only
remote or the one its branch tracks, then `FJ_FALLBACK_HOST`; it has no
default server, so neither does the shim.

## glab on Forgejo

`app.execute` hands `smith glab` to the same `Tool.run` entry point as the
standalone name. It does so before parsing native flags. `glab.zig` filters
the recorded grammar for both help and shell completion. Usage and login
errors exit with code 1. See [the command guide](../../docs/shims/glab.md).

- `glab_common.zig` resolves repositories and references. An explicit URL
  must agree with `-R`. `glab_local.zig` keeps aliases under a `glab:` prefix
  in smith's settings and sends raw API requests to Forgejo.
- `glab_mr.zig` translates merge requests to pull requests and checks push
  destinations before publishing. Both merge entry points supply the
  observed head commit to the shared `pr.submitMerge` helper.
- `glab_shapes.zig` translates fields, states and nested users for JSON.
  `glab_ci.zig` maps pipelines to Actions runs and resolves job names in
  the selected run.

## What T3 Code relies on

- `gt api --include` writes the status line and headers to standard **error**;
  T3 reads the status, `Link` and `X-Total-Count` there. Exit 4 without a
  response means signed out.
- `gt auth status --json` prints `[]` and exits 0 when signed out. An `error`
  opening with "cannot reach" means the server gave no verdict, so the login
  shows as unknown rather than signed out.
- `gt version` must succeed: that is how it tells Gitea's gt from Graphite's.
- It reads fj's logins only from fj's `keys.json`, and only once an fj exists.
  Without that file it falls back to gt.

## Installing

`shim install <gt|fj|glab>` makes a symbolic link to `Ctx.ownPath`, smith's name on
`PATH`, so package upgrades keep it working. It goes next to smith when that
directory is writable, else in `~/.local/bin`. A link is smith's when it points
at a file named `smith` or at this binary; anything else is never replaced or
removed. Another program of that name on `PATH` needs `--force`. fj is refused,
`--force` or not, while a `keys.json` lists hosts: installing it would bring
those old tokens back into use. On Windows a copy acts as a launcher.
The matching `.shim` file identifies the installed smith to run and records the
digest of the copy for ownership checks. Upgrades replace the target smith.

`shim run <gt|fj|glab> -- <args>` answers once, without a link.

## Writing

Batches (`gt_common.Batch`) go on past a selection that fails and exit with its
code. A comment left with a change is posted first and taken back when the
change fails. `--dry-run` reads for real, withholds every other request and
reports it (`api.DryRun`), and `--sudo` sends the header on every request.
Losing something asks first: without a terminal and `--yes` that is a usage
error, and a no is exit code 3.

## Compared with the real tools

`mise run compare` starts two Forgejo servers with the same contents for each
file in `tools/compare/`, runs its lines through the real gt or fj on one and
through smith on the other, and prints the lines whose output, exit code or
effect on the server differ. The real tools run in a sandbox, away from the
developer's home and logins.

## The upstream check

`mise run upstream` compares the latest releases with the pinned grammars.
It reads help for gh, gt and fj in bubblewrap without a network or a home
directory. For glab it parses generated command pages inside the source
archive without executing glab. The checker verifies published checksums
for gh, gt and glab. fj publishes none.

A difference gives exit code 1. `mise run upstream-pin <tool> [version]`
records a new grammar. For gt, fj and glab a new runnable command changes
the `pending` count until smith handles it or records a refusal. The gh
inventory in `tools/gh.zon` tracks potential features for native smith.
These checks require downloads and run separately from the local gate.

What each gt and fj command still needs from smith is listed in
`docs/shims/*.tsv`: `direct` same command and flags, `translate` other names,
`improve-flags` smith lacks a flag, `improve` smith lacks the command, `server`
Forgejo has no API for it, `none` not a forge command.

[glab-1.141.0.tsv](../../docs/shims/glab-1.141.0.tsv) lists each runnable
command with its supported flags or a reason for refusal. After updating the
pin, check each command with `smith glab <command> --help` and refresh the
inventory and counts in `src/tests/shim_glab_test.zig`.

## Sources

- `src/shim/Tool.zig`
- `src/shim/surface.zig`
- `src/shim/output.zig`
- `src/shim/shape.zig`
- `src/shim/glab.zig`, `src/shim/glab_*.zig`
- `src/shim/gt.zig`
- `src/shim/gt_target.zig`
- `src/shim/gt_common.zig`, `src/shim/gt_shapes.zig`
- `src/shim/gt_*.zig`: gt's commands by subject
- `src/shim/fj.zig`
- `src/shim/fj_common.zig`, `src/shim/fj_render.zig`
- `src/shim/fj_*.zig`: fj's commands by subject
- `tools/compare.py`
- `src/cmd/shim.zig`
- `tools/surface.py`
