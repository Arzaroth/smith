# Standing in for gt

T3 Code only knows Forgejo through `fj` and `gt` (Gitea's CLI, once `tea`).
Under the name `gt`, smith answers what it runs, from smith's own logins.

**The name decides.** `main` compares argv[0] (`gt.isCalled`) and runs
`gt.root`, a command tree of its own, through `app.runAsGt`. Aliases and
preferences do not apply there. Anything outside the tree is an unknown
command: other gt flags differ from smith's, so nothing is passed on.

| Command | Answer |
|---|---|
| `version` | `gt version 2.0.0 (smith <version>)` |
| `auth status --json <fields>` | an array of `host` (a URL), `user`, `active`, `verified`, `error`; `[]` and exit 0 when signed out |
| `... --verify` | asks each server for `/user`; without it no server is called and `verified` is null |
| `config get default_host` | the default server's URL, or exit 1 |
| `config get ssh_host --host <url>` | that server's SSH host, or exit 1 |
| `api --host <url> [--user] [--method] [--input -] [--include] <url>` | the body on standard output, exit 1 outside 2xx, 4 without a login |

What T3 Code relies on beyond the obvious:

- `--include` writes the status line and headers to standard **error**; it
  reads the status, `Link` and `X-Total-Count` there.
- An `error` opening with "cannot reach" means the server gave no verdict, so
  the login shows as unknown rather than signed out.
- `version` must succeed: that is how it tells Gitea's gt from Graphite's.

**`shim install | uninstall`**: a symbolic link to `Ctx.ownPath`, smith's
name on `PATH`, so package upgrades keep it working. It goes next to smith
when that directory is writable, else in `~/.local/bin`. A link is smith's
when it points at a file named `smith` or at this binary; anything else is
never replaced or removed. Another gt on `PATH` needs `--force`. Windows is
refused: links need elevation there, and a copy would go stale on upgrade.

## Sources

- `src/shim/gt.zig`
- `src/cmd/shim.zig`
- `src/main.zig`
