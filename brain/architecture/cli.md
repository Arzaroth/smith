# Command line

`app.dispatch` selects the [command mode](../features/settings.md#glab-mode)
before expanding aliases or parsing command flags. A leading `--mode` wins
over the saved preference for this invocation. In glab mode, `Tool.execute`
uses the recorded glab grammar. Translated commands that delegate to
`app.execute` go directly to the native tree, avoiding another mode lookup.

The default gh syntax uses `app.root`, a tree of `cli.Command` values
containing names, summaries, flags, subcommands and handlers.

- **Parsing** (`cli.parse`): long flags (`--state closed`, `--state=closed`),
  short flags with attached or separate values (`-L5`, `-L 5`), clustered
  booleans (`-dl bug`), booleans with a value as pflag takes them (`=true`,
  `=0`, `-d=false`; the last occurrence wins; `=false` records the opposite
  flag where there is one: `--enable-wiki=false` is `--disable-wiki`,
  `release edit --draft=false` is `--publish`), repeatable flags whose values are also split on commas
  (`Args.all`), negative numbers kept as positionals, `--` passthrough for
  commands that declare `passthrough` (`repo clone ... -- --depth 1`).
  `-h` is help unless the command declares its own `-h` (`config --host`);
  `--help` always is.
- **Dispatch** (`app.run`): walks the leading words down the tree
  (`cli.resolve`), prints help for a group, rejects unknown subcommands, then
  parses and calls `run`. A command returns its exit code. A command with
  `pages` set (lists, views, `pr diff`) starts the pager first, and
  `app.run` stops it after flushing.
  Started as `gt` or `fj`, smith uses that CLI's grammar instead
  (`Tool.run`, see [shim](../features/shim.md)).
- **Exit codes**: 0 ok, 1 failure or usage error, 4 authentication failed
  (a 401, `error.AuthRequired`), 8 checks still pending
  (`pr checks`, `run view --exit-status`), following gh.
- **Errors**: `Ctx.fail` prints the message and returns `error.Reported`,
  which `app.run` maps to exit 1. Anything else unexpected prints
  `smith: <error name>`.
- **Context** (`Ctx`): arena allocator for the whole invocation, `Io`,
  environment map, buffered stdout/stderr writers, TTY facts, fixed "now",
  the shared HTTP client, an optional git working directory and stdin
  override. Every child process gets `ctx.env`.

## Shared operations

`cmd/shared.zig` binds selected gt and fj handlers to the native command
tree. Its flags come from the intersection of grammar and handler options,
with smith's help, repository and output conventions. A shared boolean can
opt into preserving an explicit false value, for example when revoking
an administrator's rights. Native parsing and alias expansion happen once.

## Sources

- `src/cmd/shared.zig`
- `src/shim/surface.zig`

- `src/cli.zig`
- `src/app.zig`
- `src/Ctx.zig`
- `src/main.zig`
