# Roadmap

The agreed backlog, in delivery order, with the decisions taken on each item so
they are not lost. How things work lives in [brain/](brain/BRAIN.md); the
reasoning behind the shape is in [brain/decisions.md](brain/decisions.md).
Deferred chores that are not features go in [TODO.md](TODO.md).

The target is feature parity with `gh` (and the parts of `glab` Forgejo can
back), command for command, so existing muscle memory works. Where Forgejo has
no equivalent, the command is listed under Not planned rather than faked.

API reference: `https://<host>/swagger.v1.json`. Developed against Forgejo
16.0.5. Workflow and job reruns use the Forgejo 17 API.

## P0 - Foundation

- [x] Zig 0.17 project, mise toolchain and tasks, `--help`/`--version`, gate
      (`mise run check`: fmt, shellcheck, tests, safe build).
- [x] Argument parsing: nested `<command> <subcommand>`, long and short flags,
      `--flag=value`, clustered short flags, repeatable and comma-separated
      values, `--` passthrough, per-command `--help`. Decided: hand-written
      over the standard library, no dependency; the command tree is data,
      and help and completion are generated from it.
- [x] Host config at `$XDG_CONFIG_HOME/smith/hosts.zon`, mode 0600, one entry
      per host: `token`, `user`, `git_protocol` (ssh|https), `ssh_host`,
      `scheme` (https default, http for LAN instances and tests).
      `SMITH_TOKEN`, `SMITH_HOST` and `SMITH_CONFIG_DIR` override. Decided:
      ZON, since `std.zon` reads and writes it with no dependency.
- [x] HTTP client over `std.http.Client`: token header, JSON decoded into
      structs that ignore unknown fields, API error messages surfaced, a 401
      pointing at `auth login`. Decided: page/limit pagination rather than
      `Link` headers, since the Actions endpoints do not send them; std's
      redirect handling off, same-host redirects followed by smith (std 0.17
      leaks the token across hosts and never sends privileged headers).
- [x] Repo resolution: `-R [host/]owner/repo` or `host:owner/repo`, else the git remotes
      (`upstream` before `origin`, then any), each read both as configured and
      after `insteadOf`, mapping `ssh_host` back to the API host; an
      unconfigured https remote only if it answers as a Forgejo.
- [x] Output: aligned tables and colour on a TTY only, tab-separated when
      piped, `NO_COLOR`/`CLICOLOR_FORCE`; relative times; `--json` dumps the
      API objects verbatim; `--web` opens the page. git's own output goes to
      stderr.
- [x] Test harness: a mock Forgejo served in the test binary, temporary git
      repos (with a bare repo behind `insteadOf` for `pr checkout`), no
      network and no real `$HOME`.
- [x] CI (`.github/workflows/ci.yml`): `mise run check`, on Forgejo Actions
      and on GitHub Actions through the mirror.

## P1 - MVP: clone, pull requests, issues, pipelines

- [x] `auth login` without creating a token by hand: the browser (OAuth
      authorization code, S256 PKCE, loopback redirect, refresh tokens renewed
      before expiry) or username, password and TOTP (creating a scoped token),
      chosen from what the instance offers; `--with-token` on stdin for
      scripts. Decided: borrow the built-in public client (`tea`, then
      `git-credential-oauth`), else a smith app registered once per host.
      `auth status`, `auth switch`, `auth logout`, `auth token`, several hosts
      and several accounts per host (one active). Decided: `SMITH_TOKEN`
      reaches the default host only, `SMITH_TOKEN_<HOST>` any one host.
      Capabilities probed at
      login: Forgejo or Gitea and version, OAuth with PKCE, built-in clients,
      page size, and `ssh_host` from a repo's `ssh_url`.
- [x] git authenticated by the login, like gh: `auth setup-git` installs
      `auth git-credential` as git's credential helper for HTTPS, offered after
      an HTTPS login; an SSH login offers to add (or generate) the machine's
      key when none of `~/.ssh/*.pub` is on the account.
- [x] `repo clone <owner/repo|repo|url> [dir] [-- <git flags>]`: protocol from
      config; a fork gets an `upstream` remote, like gh. `repo view [--web]`,
      `repo list [owner]`.
- [x] `pr list` (`--state open|closed|merged|all`, `--author`, `--label`,
      `--base`, `-L`), `pr view [<n>|<branch>] [--comments]`, `pr diff`
      (`--patch`, `--name-only`). Open question: `--head`, which Forgejo's
      list endpoint cannot filter on.
- [x] `pr create` (`--title`, `--body`, `--body-file`, `--fill`, `--base`,
      `--head`, `--draft`, `--label`, `--assignee`, `--reviewer`, `--web`).
      Decided: `--draft` is Forgejo's `WIP:` title prefix, since the API has no
      draft flag. Title prompted and body opened in `$EDITOR` on a TTY only.
      The branch must be pushed; a branch pushed to a fork opens as
      `owner:branch`.
- [x] `pr checkout <n>`: same-repo head tracks `<remote>/<branch>`; a fork's
      or headless pull request's head is fetched from `refs/pull/<n>/head`.
- [x] `pr merge <n>` (`--merge|--squash|--rebase|--rebase-merge|--ff-only`,
      default the repository's style, `--delete-branch`, `--auto` =
      `merge_when_checks_succeed`, `--admin`), `pr close`, `pr reopen`,
      `pr comment`, `pr ready` (drops `WIP:`), `pr edit`.
- [x] `pr checks <n> [--watch [--fail-fast]]`: the head commit's combined status. Decided:
      read commit statuses rather than Actions runs, so Woodpecker, Drone and
      other external CI show up too. Exit 1 on failure, 8 while pending.
- [x] `issue list` (`--state`, `--label`, `--assignee`, `--author`,
      `--mention`, `--search`, `-L`), `issue view [--comments]`,
      `issue create`, `issue close`, `issue reopen`, `issue comment`,
      `issue edit`.
- [x] `run list` (`--branch`, `--status`, `--event`, `--workflow`,
      `--commit`, `-L`), `run view [<id>]` (jobs and their status),
      `run view --log|--log-failed [--job <id>]`, `run watch [<id>]`,
      `run cancel <id>`. Forgejo Actions only (`/actions/runs`).
- [x] `browse [<path>|<n>]`, `api <path>` passthrough (`-X`, `-f`/`-F`,
      `--input`, `--paginate`, `-H`, `{owner}`/`{repo}`),
      `completion <bash|zsh|fish>`.
- [x] Release pipeline: `mise run dist` cross-compiles stripped static
      binaries for x86_64/aarch64 Linux (musl) and macOS, `.deb` and `.rpm` packages and
      a source tarball, with `SHA256SUMS`; a
      `v*` tag runs `.github/workflows/release.yml`, which builds natively,
      signs, checks the installs and publishes on GitHub.

## P2 - gh parity

- [x] System keyring for tokens, like gh: Secret Service on Linux, keychain
      on macOS; `hosts.zon` keeps the rest of the entry. Falls back to the
      0600 file with a warning when the keyring refuses, or on `auth login
      --insecure-storage`. Decided: through `secret-tool` / `security` with
      secrets on stdin, keeping the binary static.
- [x] `pr review` (`--approve`, `--request-changes`, `--comment`),
      `pr status` (current branch with its checks, yours, review requested),
      `pr update-branch` (merge or rebase the base in), `pr list --head`
      (client-side).
- [x] `repo create` (including `--hash-algorithm`, `--source` and `--push`), `repo fork
      [--clone | --remote]`, `repo delete` (typed confirmation), `repo edit`
      (enable/disable toggles), `repo sync` (fork or mirror), `repo archive`,
      `repo unarchive`, `repo set-default` (`remote.<name>.smith-resolved`).
- [x] `release list|view|create|edit|upload|download|delete|delete-asset`,
      multipart uploads, downloads that follow storage redirects without the
      token.
- [x] `label list|create|edit|delete|clone`, `milestone
      list|view|create|edit|close|reopen|delete` (glab has it, gh does not),
      `--milestone` on issues and pull requests.
- [x] `run download` (artifacts unpacked with std.zip), `workflow list`
      (from the workflow directories) and `workflow run` (dispatch with
      inputs). `run rerun <id>` and `run rerun --job <id>` on Forgejo 17+.
- [x] `secret` and `variable` at repository, organization and user scope.
- [x] `search repos|issues|prs`, `status` (assigned, review requests,
      mentions across the host), `notification list` and `read`.
- [x] `ssh-key`, `gpg-key`, `org list`.
- [x] `alias set|list|delete` (placeholders, `!` shell aliases, never
      shadowing a command), `config get|set|unset|list` (mode, editor, browser,
      git_protocol) in `config.zon`.
- [x] `--jq` on every `--json` (through the system jq), `--template` (a
      built-in Go-template subset).
- [x] gh's remaining config and alias surface: `pager` and `prompt` keys,
      `config -h HOST`, `alias import`, `alias set NAME -`, `alias delete
      --all`; issue and pull request creation ends with submit or cancel.

## Later

- OAuth2 device flow login, if Forgejo gains it.
- `pr checkout` into a new worktree.
- `auth logout` revoking a password-route token (needs the password again).
- Packaging: publish the PKGBUILDs on the AUR (`mise run aur` renders them),
  Homebrew tap, Nix flake. The `.deb` and `.rpm` ship with each release.

## glab commands on Forgejo

- [x] Manage [stacked pull requests](docs/stacks.md) in both command modes,
      including branch reordering, conflict recovery and pull request sync.
- [x] Select gh or glab 1.141.0 syntax with `--mode` or `smith config set mode`.
      [Coverage](docs/glab-1.141.0.tsv) tracks each command, the flags
      smith handles and the reasons some commands are unavailable.
- [x] Check glab releases with `mise run upstream` and verify the command
      inventory against the built binary in `mise run check`.

## Full stand-ins for gt and fj

The [compatibility tables](docs/shims/README.md) track commands and flags
against the pinned releases, including explicit refusals.

- [x] Compare gh, gt, fj and the Forgejo API with `mise run upstream`.
- [x] Manage project boards and review conversations on Forgejo 18.
- [x] Parse both command trees and check each path for a handler or refusal.
- [x] Support gt JSON fields, schema queries, exit codes and dry runs.
- [x] Compare fj's piped English output on disposable Forgejo instances.
- [x] Install both launchers on Windows and both symbolic links on Unix.
- [x] Add branches, tags, commits, wiki pages, deploy keys and attachments.
- [x] Add comments, reviews, dependencies, timelines, locking and pinning.
- [x] Add organizations, teams, user profiles and administration.
- [x] Add webhooks, runners, tracked time and packages.

## Not planned

- `codespace`, `copilot`, `attestation`, `ruleset`, `cache`: no Forgejo
  equivalent.
- `gist`: Forgejo has no gists.
- `release edit --latest` promoting an older release: Forgejo shows the
  newest full release as latest and has no field or endpoint to choose
  another, so `--latest` only clears the pre-release flag.
