# config, alias

Smith reads preferences and aliases at startup from `config.zon` next to
`hosts.zon` in `$SMITH_CONFIG_DIR`. Saving a mode or glab alias switches
the active file to `config-v2.zon` to isolate older writers. A file that does
not parse is reported and ignored there, so it never blocks the commands
that repair it; `config` and `alias`, which rewrite it, refuse to until it
is fixed or deleted.

**config** `get`, `set`, `unset`, `list` over six keys (`get` and `list`
show the default of an unset key):
- `mode` selects `gh` (default) or [glab](#glab-mode) command syntax.
- `git_protocol`: `ssh` (default) or `https`, given to hosts logged in to
  afterwards. With `-h HOST` (`--host`), `get`, `set` and `list` read or
  change a logged-in host's own protocol in `hosts.zon` instead (every
  account on it), the one key that exists per host; `get -h` of another
  key prints its global value. A command that declares its own `-h` keeps
  help on `--help` only, as gh's `config` does.
- `editor`: used after `SMITH_EDITOR` and before `VISUAL`/`EDITOR`.
- `browser`: used after `SMITH_BROWSER` and before `BROWSER`.
- `pager`: used after `SMITH_PAGER` and before `PAGER`; see
  [../architecture/output.md](../architecture/output.md).
- `prompt`: `enabled` (default) or `disabled`. Disabled, or with
  `SMITH_PROMPT_DISABLED` set, a terminal behaves like a script: no
  prompts, no editor, `--yes` needed for deletions, `--title` and `--body`
  needed for creation (`Ctx.interactive`). Secrets and variables are then read
  from standard input.

**gh-mode alias** `set <name> <expansion>`, `list`, `delete [<name> | --all]`,
`import [<file> | -]`:
- `set <name> -` reads the expansion from standard input.
- `import` reads gh's alias file, a YAML map of `name: expansion` lines
  (plain, single- or double-quoted, or `|` and `>` block values, `#`
  comments), checks every entry as `set` would before writing any, and, as
  gh does, skips a name already taken unless `--clobber`, with a warning.
  Nested YAML is refused.
- `set` refuses to replace an alias without `--clobber`, and `--shell` (`-s`)
  is the same as a leading `!`, as in gh. An empty expansion or an
  unterminated quote is refused.
- Expanded in `app.dispatch` when the first word is not a smith command, so
  an alias can never shadow one (`set` refuses such names, and expansions
  whose first word is not a command unless they start with `!`).
- The expansion is split like a shell would (quotes, backslashes); `$1`…
  take the words after the alias, and words no placeholder took are
  appended: `bugs` for `issue list --label $1` makes `smith bugs ui -L 5`
  run `issue list --label ui -L 5`. A placeholder with no argument is an
  error (`not enough arguments for alias`), as in gh.
- `!` aliases run with `sh -c`, the arguments as `$1`…, and exit with the
  shell's status.
- Aliases do not expand inside aliases.

## glab mode

`app.dispatch` selects a leading `--mode gh` or `--mode glab` before expanding
aliases. Without an override it reads `Settings.mode` from the active file,
defaulting to `.gh`. `config get mode` always shows the saved preference or
its default. `config unset mode` works from either mode.

- `src/glab/glab.zig` uses the recorded grammar and the shared command
  parser. Its supported commands feed smith's own help and completion.
  Only gt and fj participate in shim installation and executable dispatch.
- glab supports `alias set`, `alias list` and `alias delete NAME`. Set replaces
  an existing alias, accepts `--shell` and checks command names in glab mode.
- `Settings.aliasFor` selects `aliases` or `glab_aliases`. The gt shim uses
  its own `gt_aliases`. The Git credential helper remains available in either
  command mode. All preference writers take `config.zon.lock` across the
  final comparison and rename, including when migrating to v2. They
  compare the active path and contents with the snapshot they loaded.
  `config edit` runs the editor and validates its output before locking.
- `src/glab/common.zig` resolves repositories and validates explicit URLs
  against `-R`. `mr.zig` checks push destinations and supplies the observed
  head to `pr.submitMerge`. `ci.zig` translates pipelines to Actions runs.
  `reports.zig` reads tracked time, commit authors and notification threads.
  `registry.zig` groups linked container versions by image name.
  `shapes.zig` maps response fields for JSON.

See the [mode guide](../../docs/glab.md) and [command inventory](../../docs/glab-1.141.0.tsv).

## Settings paths

In gh mode, `config path` prints the settings and login file locations.
In glab mode it prints the active settings path or its directory with `--dir`.
gt aliases use a separate collection. See [shim](shim.md) for how gt and
fj read smith settings and apply environment overrides.

## Local glab operations

`src/glab/draft.zig` uses the authenticated account and pull request
identity to choose a locked private file. Only publication sends a review.
An inline draft records its head commit. `note.zig` checks Forgejo
capabilities for replies and thread resolution.

`credentials.zig` maps Docker's get operation to an exact configured registry,
and uses a separate password-authenticated request for personal token
revocation. `maintenance.zig` handles schedule listing, trailer-based
changelogs and local pruning. Pruning owns its preview because the shared
HTTP dry run cannot suppress Git writes.

## Sources

- `src/shim/gt_local.zig`

- `src/settings.zig`
- `src/cmd/settings.zig`
- `src/app.zig` (`dispatch`, `shellAlias`)
- `src/tests/settings_test.zig`
- `src/glab/local.zig`
- `src/glab/draft.zig`
