# smith

A command-line client for [Forgejo](https://forgejo.org), in the spirit of
`gh` and `glab`: clone repositories, open, review and merge pull requests,
work issues, follow Actions runs, cut releases, without leaving the terminal.

> Smith defaults to `gh` syntax. [Glab mode](docs/glab.md) translates 156 of
> 277 commands from glab 1.141.0. Both modes support [stacked pull requests](docs/stacks.md).
> See the [roadmap](ROADMAP.md) for Forgejo limitations and the
> [compatibility tables](docs/shims/README.md) for `gt` and `fj`.

## Why another one

Forgejo already has `tea` (Gitea's CLI) and `fj` (forgejo-cli). smith copies
`gh`'s command surface specifically, so muscle memory carries over:
`smith pr checkout 42`, `smith run watch`, `smith issue list --label bug`.
It is also written in Zig, mostly because why not.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/Arzaroth/smith/master/install.sh | sh
```

This installs the latest release into `~/.local/bin` (`--dir` or
`SMITH_INSTALL_DIR` to change it): a static binary for Linux (x86_64,
aarch64) or macOS (Intel, Apple silicon), checked against the release's
`SHA256SUMS` (which catches a corrupted download; it comes from the same
release, so it is not a signature). Running it again upgrades in place, or
says smith is up to date. Pass options after `sh -s --`:

```sh
curl -fsSL https://raw.githubusercontent.com/Arzaroth/smith/master/install.sh | sh -s -- --version 0.3.0
curl -fsSL https://raw.githubusercontent.com/Arzaroth/smith/master/install.sh | sh -s -- --dev
```

`--dev` builds the tip of master from source (a minute or two) with Zig
0.17.1: yours if it is on `PATH`, else through mise, else a download from
ziglang.org checked against its published checksum; `smith --version` then
says `<version>-dev+<commit>`. Releases are published on GitHub only; the
Forgejo repository keeps the ones up to 0.8.0. Other systems (FreeBSD,
32-bit ARM) can build it (below). To uninstall, delete the
binary; `smith auth logout` first removes its tokens from the keyring, and
`~/.config/smith` holds its settings.

### macOS

Starting with 0.10.2, both Mac archives include a Developer ID
signed and notarized `smith`. The install command stays the same. Standalone
executables cannot carry a stapled ticket, so Gatekeeper may need to reach
Apple on first launch. To check the installed release online, run

```sh
codesign --verify --strict --check-notarization -R '=identifier "com.arzaroth.smith" and notarized' "$(command -v smith)"
```

Local builds, including `--dev`, do not go through Apple's notary service.

### Windows

On Windows 10 and 11 (x64, and arm64 through x64 emulation), in PowerShell:

```powershell
powershell -c "irm https://raw.githubusercontent.com/Arzaroth/smith/master/install.ps1 | iex"
```

It installs `smith.exe` into `%LOCALAPPDATA%\Programs\smith`, checked against
the release's `SHA256SUMS`, and adds that directory to your `PATH`;
`SMITH_VERSION` picks a release. Each release also has a per-user x64 `.msi`
that installs into the same directory (unsigned, so SmartScreen asks
once), and a `.zip`. The settings live in `%APPDATA%\smith`; tokens stay in
`hosts.zon` there, as Windows has no keyring smith uses yet. `!` aliases
need `sh` on `PATH` (Git for Windows has one), and the pager and editor
settings are split into words rather than run by a shell.

### Packages

On Debian and Ubuntu, each release has a `.deb` for amd64 and arm64, and
on Fedora, openSUSE and other RPM systems an `.rpm` for x86_64 and aarch64
(the same static binary, with shell completions and the man page):

```sh
sudo apt install ./smith-cli_<version>_amd64.deb
sudo dnf install ./smith-cli-<version>-1.x86_64.rpm
sudo zypper install ./smith-cli-<version>-1.x86_64.rpm
```

For Arch, each release carries `smith-cli-bin` packages for x86_64 and
aarch64 (`sudo pacman -U` the file) and `smith-<version>-pkgbuild.tar.gz`
with the PKGBUILDs for `smith-cli` (built from source) and `smith-cli-bin`
(the release binary); they are not on the AUR yet.
In a checkout, `mise run aur <version>` fills them in for a published release
under `dist/aur`, ready for `makepkg -si`. They are `smith-cli` because the
AUR's `smith` is an unrelated text editor with a `smith` of its own; the
command is `smith` either way.

### Signatures

Releases from 0.9.0 on are signed with smith's release key,
[`packaging/smith.asc`](packaging/smith.asc), fingerprint
`32B7A2C3ED7783FC29CFE17740ED673184E5C6E9`: the `.rpm`s, the Arch packages (a `.sig`
next to each) and `SHA256SUMS` (`SHA256SUMS.asc`), which lists every other
file of the release. Each release also carries the key as
`smith-release-key.asc`. Trust it once:

```sh
curl -fsSL https://raw.githubusercontent.com/Arzaroth/smith/master/packaging/smith.asc -o smith.asc
gpg --import smith.asc && gpg --verify SHA256SUMS.asc SHA256SUMS   # any file
sudo rpm --import smith.asc                                         # Fedora, openSUSE
sudo pacman-key --add smith.asc && sudo pacman-key --lsign-key 32B7A2C3ED7783FC29CFE17740ED673184E5C6E9  # Arch
```

## Getting started

```sh
smith auth login --hostname git.example.com   # opens your browser to sign in
smith repo clone owner/repo
cd repo
```

Login opens the instance's sign-in page in your browser, like `gh auth login`,
and renews itself afterwards. Without a browser, or with `--password`, it asks
for your username, password and two-factor code and creates a token for
smith; `--with-token` reads one from standard input for scripts. The token
goes to your system keyring (Secret Service on Linux, the keychain on macOS)
when there is one. Login also finds the SSH hostname your instance
advertises, so `git@ssh.example.com:owner/repo` remotes map back to
`git.example.com`.

Login then sets git up to use it. Over SSH, the default, it offers to add one of
your `~/.ssh` keys to the account, or to generate one, when none is there yet
(`--skip-ssh-key` to skip). Over HTTPS (`-p https`) it offers to make smith
git's credential helper for the host, which `smith auth setup-git` also does
at any time.

Inside a clone, smith works out the host and `owner/repo` from the git
remotes (`upstream`, then `origin`; `smith repo set-default` picks another);
`-R [HOST/]OWNER/REPO` overrides it anywhere. Public repositories on an https
remote work without logging in.

## Commands

smith uses `gh` syntax by default. To use `mr` and `ci` with the same Forgejo
login, select [glab mode](#glab-mode) with `smith --mode glab` or
`smith config set mode glab`.

```sh
smith pr list | view | diff | create | checkout | merge | checks | review | reviews
smith pr status | update-branch | ready | comment | close | reopen | edit | delete
smith pr backport | clean | commits
smith stack create | save | amend | list | switch | delete | infer
smith stack first | last | prev | next | move | reorder | sync
smith issue list | view | create | close | reopen | comment | edit | delete | templates
smith issue lock | unlock | pin | unpin | attachment | dependency | timeline  # also pr
smith issue list-comments | view-comment | edit-comment | delete-comment    # also pr
smith repo clone | view | list | create | fork | edit | sync | archive | unarchive | delete
smith repo set-default | rename | transfer | migrate | activity | deploy-key | readme
smith repo star | unstar | star-status | watch | unwatch | watch-status | license | gitignore
smith branch list | view | create | rename | delete | protection
smith tag list | view | create | delete | protect | unprotect | protection
smith commit list | view | status | compare | diff | pr
smith run list | view | watch | cancel | rerun | download | jobs | artifacts | delete
smith workflow list | view | run
smith runner list | view | delete | token
smith webhook list | view | create | edit | delete | test
smith release list | view | create | edit | upload | download | delete
smith release list-assets | rename-asset | delete-asset
smith project list | view | create | edit | close | reopen | delete
smith package list | versions | view | upload | delete | link | unlink
smith wiki list | view | create | edit | delete | history | clone
smith label list | create | edit | delete | clone | import | export
smith time list | create | delete | reset | start | stop | cancel | status
smith milestone list | view | create | edit | close | reopen | delete | issue
smith secret list | set | delete          # --org ORG or --user for other scopes
smith variable list | get | set | delete
smith search repos | issues | prs
smith status                              # what needs you across the host
smith notification list | view | read | mark-unread | pin | unpin | watch
smith ssh-key list | view | add | delete
smith gpg-key list | view | add | delete | token | verify
smith user view | search | edit | activity | starred | followers | following | follow | unfollow
smith user blocked | block | unblock
smith org list | view | create | edit | delete | member | activity | visibility | label
smith team list | view | create | edit | delete | member | repo
smith admin user | org | email | cron
smith activity [<user>]
smith auth login | status | switch | refresh | logout | token | setup-git
smith alias set | list | delete | import
smith config get | set | unset | list | path
smith api <endpoint> [-X METHOD] [-f key=value] [-F key=typed] [--paginate]
smith doctor [-R OWNER/REPO]
smith browse [<n> | <path>[:<line>]] [--settings] [--actions]
smith completion bash | zsh | fish | powershell
smith shim install | uninstall | run <gt|fj>
smith help [<command>] | reference | skill
```

Every command has `--help`. Commands that show API objects take `--json` to
print them as Forgejo sent them, `-q/--jq EXPR` to filter them with jq, and
`-t/--template` for a Go-style template:

```sh
smith pr list -q '.[].head.ref'
smith release view -t '{{.tag_name}}: {{len .assets}} assets{{"\n"}}'
smith issue list -t '{{range .}}#{{.number}} {{.title}} ({{timeago .updated_at}}){{"\n"}}{{end}}'
smith pr list -t '{{range .}}{{tablerow (printf "#%v" .number | autocolor "green") .title .head.ref}}{{end}}'
```

- Drafts are Forgejo's `WIP:` title prefix; `pr ready` removes it.
- `pr checks` reads commit statuses, so any CI that posts them shows up, not
  only Forgejo Actions. It exits 1 when a check failed and 8 while one is
  pending. Use `smith pr checks 12 --watch --fail-fast` to stop as soon as
  a check fails. `--interval` and `--fail-fast` require `--watch`, which
  cannot be combined with JSON output.
- On Forgejo 17 or later, `smith run rerun 41` restarts a completed run.
  Use `smith run view 41` to find job IDs. `smith run rerun --job 501`
  restarts that job and its dependents.
- `smith repo create tool --private --hash-algorithm sha256` sets the Git
  object format. With `--source`, Smith detects the local format and rejects
  a conflicting choice before creating the remote.
- `pr checkout` handles pull requests from forks through `refs/pull/<n>/head`,
  as `pr-<n>` when the fork's branch is named like one of yours.
- Piped, lists print plain numbers, whole text, timestamps and a state
  column, like gh's machine format. Exit codes follow gh: 1 on failure, 4
  when authentication failed, 8 while checks are pending.
- Deleting anything asks first on a terminal, and needs `--yes` without one.

## Several hosts and accounts

Log in to as many instances as you like; inside a clone, the remotes decide
which one a command talks to. Outside one, smith uses the default host: the
first you logged in to, until `smith auth switch --hostname other.example`.

Logging in to the same host as another user adds an account rather than
replacing the first. `smith auth switch` flips between them (`--user` picks
one), `smith auth status` shows which is active, and `auth logout` / `auth
token` take `--user`.

`SMITH_TOKEN` is only ever sent to the default host, so a token cannot leak
to another instance; `SMITH_TOKEN_<HOST>` sets one for a specific host.

## Aliases and preferences

```sh
smith alias set co 'pr checkout'
smith alias set bugs 'issue list --label bug --assignee $1'
smith alias set standup '!smith status && smith notification list'
smith config set editor 'nvim'
smith config set pager 'less -R'
smith config set -h git.example.com git_protocol https
smith alias import aliases.yml             # gh's alias file
```

`$1`… take the alias's arguments (a missing one is an error), extra
arguments are appended, and a leading `!` (or `--shell`) runs the rest with
`sh`. An alias can never take a smith command's name, and replacing one
needs `--clobber`; `alias import` reads gh's YAML alias file.
Preferences (`mode`, `git_protocol` for new logins, or per host with `-h`,
`editor`, `browser`, `pager`, and `prompt disabled` to never ask) and
aliases live in the preferences file shown by `smith config path`.

## Configuration

`~/.config/smith/` (or `$XDG_CONFIG_HOME/smith`, or `$SMITH_CONFIG_DIR`)
holds `hosts.zon` (mode 0600: hosts and accounts, and tokens when there is no
keyring) and `config.zon` (preferences and aliases). Saving a mode or glab
alias moves preferences to `config-v2.zon` so older smith versions cannot
erase those settings. The original file stays available to older versions.
Concurrent commands
coordinate updates through `hosts.zon.lock` and share one token renewal
per account through `refresh-<hash>.lock`.

| Variable | Effect |
|---|---|
| `SMITH_TOKEN` | Token for the default host only (its exact name, https unless configured) |
| `SMITH_TOKEN_<HOST>` | Token for one host, e.g. `SMITH_TOKEN_GIT_EXAMPLE_COM` |
| `SMITH_HOST` | Default host when not in a clone |
| `SMITH_CONFIG_DIR` | Where the config files live |
| `SMITH_KEYRING` | `none` to keep tokens in `hosts.zon`, or `secret-tool` / `security` |
| `SMITH_LOGIN_TIMEOUT` | Seconds the browser login waits (default 300) |
| `SMITH_EDITOR`, `VISUAL`, `EDITOR` | Editor for bodies (`config set editor` sits after `SMITH_EDITOR`) |
| `SMITH_BROWSER`, `BROWSER` | Browser for `--web` (`config set browser` sits after `SMITH_BROWSER`) |
| `SMITH_PAGER`, `PAGER` | Pager for lists, views and diffs on a terminal (`config set pager` sits between them; `cat`, or `SMITH_PAGER=` empty, for none) |
| `SMITH_PROMPT_DISABLED` | Never prompt, as if `config set prompt disabled` |
| `SMITH_JQ` | The jq program `--jq` runs |
| `NO_COLOR`, `CLICOLOR_FORCE` | Colour off, colour on |

## For coding agents

`smith help reference` prints every command, flag, exit code and
environment variable as one Markdown page, generated from the command tree.
`smith help skill` prints a skill that teaches Claude Code (or any agent
that reads `SKILL.md` files) to use smith: install it once with

```sh
mkdir -p ~/.claude/skills/smith
smith help skill > ~/.claude/skills/smith/SKILL.md
```

## glab mode

Put `--mode` before the command to choose the syntax for one invocation.
Both modes use smith's Forgejo login and the same repository.

```sh
smith --mode glab mr list -R team/site -F json
smith --mode gh pr list -R team/site
```

To make glab syntax the default, run `smith config set mode glab` first.
This saves your preferences in `config-v2.zon`, where older Smith versions
cannot overwrite the mode. Use `smith config path` to find that file for
later edits.

```sh
smith config set mode glab
smith mr create -s fix-nav -b main -t 'Fix navigation' -d 'Keep the menu open'
smith ci list --ref main
smith --mode gh pr checks
smith config unset mode
```

Here `-b` selects the target branch and `-d` supplies the description. Use
`--draft` to open a draft. The example assumes `fix-nav` is already pushed.
With `--fill`, add `--push=false` to keep git from pushing the current branch.

`smith config get mode` reports the saved default. `smith config set mode gh`
and `smith config unset mode` both restore gh syntax. See the [glab mode
guide](docs/glab.md) for aliases, completions and command coverage.

## Stacked pull requests

`smith stack` works in both modes. Start on the branch that should receive
the first pull request. Each save commits a layer on its own branch.

```sh
smith stack create navigation
smith stack save -m 'Add the menu model' src/menu.zig
smith stack save -m 'Render the menu' src/view.zig
smith stack sync
```

`sync` pushes the branches and opens pull requests in order. Use
`smith stack sync --skip-push` to replay changes locally. See
[working with stacks](docs/stacks.md) for existing commits, reordering,
review feedback and recovery.

## Tools that expect gt or fj

Some tools, T3 Code among them, only know Forgejo through `gt` (Gitea's CLI) or
`fj` (forgejo-cli). To have them use smith's logins instead:

```sh
smith shim install gt
```

This links `gt` to smith, next to smith itself or in `~/.local/bin` (`--dir`
picks another place). The tool must have that directory on its `PATH`; restart
it afterwards. `smith shim run gt -- auth status` tries it without installing.

The stand-ins use smith's logins. They cover all 173 runnable paths in
forgejo-cli 0.7.0 and implement 302 of 345 paths in Gitea CLI 2.3.0. The
remaining 43 gt paths return an error. These include operations Forgejo
doesn't expose and managing gt's own extensions, skills and updates.
The [compatibility tables](docs/shims/README.md) list each command, flag,
smith counterpart and known differences. Use `gt schema` to see the JSON
fields and types that scripts can request.

Forgejo 18 adds project boards and review conversations. Try
`smith project list --org acme` or `smith pr reviews resolve 42 17`.
On older servers, replies post on the same line as the original comment.

smith never copies credentials into either CLI's files. For T3 Code, install
gt. T3 Code reads fj credentials directly from `keys.json` and falls back
to gt when that file is absent. smith refuses to install fj when the file
lists logins. It also refuses to overwrite an unrelated executable.

On Windows the stand-in starts the installed smith using a companion
`.shim` file, so upgrades take effect without recreating it. Remove a
stand-in with `smith shim uninstall gt` or `smith shim uninstall fj`.

## Shell completion

```sh
smith completion bash > ~/.local/share/bash-completion/completions/smith
smith completion zsh > "${fpath[1]}/_smith"
smith completion fish > ~/.config/fish/completions/smith.fish
```

## Man page

The packages install `smith(1)` and the Linux and macOS archives carry `smith.1`.
`smith help man` prints it anywhere:

```sh
mkdir -p ~/.local/share/man/man1
smith help man > ~/.local/share/man/man1/smith.1
```

## Building

Install Git and jq before running the tests. The compiler and build tools
come from [mise](https://mise.jdx.dev).

```sh
mise install          # Zig 0.17.1, shellcheck, nfpm
mise run build        # zig-out/bin/smith
mise run test         # unit and invocation tests (-Dtest-filter=... for a subset)
mise run check        # the gate: zig fmt --check, shellcheck, installer and packaging checks, tests, safe build
mise run upstream     # compare gh, gt, fj, glab and the Forgejo API with their recorded releases
mise run upstream --refresh glab  # recheck even when the glab version matches
mise run glab-inventory          # verify the command inventory against the built CLI
mise run dist         # release archives, .deb and .rpm packages and the source tarball in dist/
mise run aur 0.9.0    # the Arch PKGBUILDs for a published release (0.9.0 or later), in dist/aur
mise run coverage     # line coverage under kcov (needs kcov installed)
```

The only dependency is the Zig standard library: HTTP, TLS and JSON included,
so the binary is static. Git operations shell out to your `git`, so SSH keys
and credential helpers behave exactly as they do in your terminal; `--jq`
uses your `jq`, and the keyring its command-line helper. How it all fits
together is in [brain/](brain/BRAIN.md).

## Licence

MIT, see [LICENSE](LICENSE).
