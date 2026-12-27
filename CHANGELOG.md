# Changelog

All notable changes to smith are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.11.1] - 2026-12-27

### Added

- `smith shim install gt` and `smith shim install fj` let tools use smith's
  logins with Gitea CLI and forgejo-cli commands. Use `smith shim run` to
  try a command without installing a link or Windows launcher. Unsupported
  commands and flags fail explicitly.
- Branch and tag protection, commit comparisons, wiki pages, package
  versions, repository migrations, deploy keys, stars and subscriptions.
- Issue and pull request attachments, comment management, dependencies,
  timelines, locking and pinning, plus reviews and backports.
- Organizations, team access, profile editing and instance administration.
- Runners, webhooks, workflow inspection, job and artifact listings, inbox
  updates, label import and export, milestone membership and release assets.
- Login renewal, connection checks, PowerShell completion and an upstream
  comparison for gh, gt, fj, glab and the Forgejo API.
- Project boards, threaded pull request replies and conversation resolution
  on Forgejo 18 through both smith and gt.
- `smith time` logs time, manages time entries and controls stopwatches
  on issues and pull requests.
- Select glab syntax with `smith --mode glab mr list` or save it with
  `smith config set mode glab`. Both modes use smith's Forgejo login and
  have separate aliases. The default remains `gh`. The [mode guide](https://github.com/Arzaroth/smith/blob/v0.11.1/docs/glab.md)
  covers the 156 translated commands and supported flags.
- Edit preferences with `smith --mode glab config edit`. Smith validates
  the file before saving it.
- Use glab syntax for issue work items, time reports, push mirrors,
  contributors, notification to-dos, container images and Actions workflow
  dispatch. The upstream check now includes glab, and `mise run check`
  verifies the published glab command inventory.
- [Native stacks](https://github.com/Arzaroth/smith/blob/v0.11.1/docs/stacks.md) in both command modes, with branch
  navigation, inference, conflict recovery and chained pull request sync.
- glab mode can stage private reviews, list closing issues, prune merged
  branches, read workflow schedules, generate changelogs, manage personal
  tokens and configure Docker. Forgejo 18 adds replies and thread resolution.

### Changed

- Saving a command mode or glab alias moves preferences to `config-v2.zon`.
  Older versions keep using `config.zon`. Run `smith config path` to find
  the active file. Smith's config and alias commands reject stale saves
  when another Smith command changes preferences. Direct file edits bypass
  Smith's lock and can be overwritten.

### Fixed

- Install jq for the Arch source package tests. Both Arch packages list
  jq as an optional dependency for `--jq`.
- Preserve quoted arguments when launching the configured editor.
- Keep nonstandard SSH ports when resolving Git remotes.
- Retry keyring reads when another process replaces the same account's
  credentials during a lookup.

### Security

- Drop custom request headers when following redirects to another host
  and redact credentials in diagnostic output.

## [0.11.0] - 2026-12-27

- Tagged but never published. The Arch source package tests needed jq,
  which was missing from the build environment.

## [0.10.2] - 2026-12-18

### Security

- Apple Developer ID signing and notarization for the Intel and Apple silicon
  macOS release binaries.

## [0.10.1] - 2026-12-18

- Tagged but never published. The Mac signing runner could not find the
  Developer ID identity in its keychain search list.

## [0.10.0] - 2026-12-16

### Added

- `run rerun <id>` and `run rerun --job <id>` for Forgejo 17 and later.
- `repo create --hash-algorithm sha1|sha256`. With `--source`, Smith uses
  the local Git object format and rejects a conflicting flag.
- `pr checks --watch --fail-fast` stops on the first failed check, even
  while other checks are pending.

### Changed

- `pr checks` rejects `--interval` without `--watch` and JSON output with
  `--watch`.
- Source builds and `install.sh --dev` use Zig 0.17.1. The Arch source
  package accepts Zig 0.17.1 and later 0.17 patches.

### Fixed

- Concurrent commands share a browser token renewal. `auth token` and
  `auth status --show-token` return the renewed token.

## [0.9.0] - 2026-10-17

### Added

- Windows: `install.ps1`, a per-user `.msi` and a `.zip` in each
  release, built for x64 and run under emulation on arm64. Settings and
  tokens go to `%APPDATA%\smith`, the local day for due dates comes from
  Windows' time zone, and the browser opens through the default handler.
- Releases are signed with smith's release key (`packaging/smith.asc`,
  fingerprint `32B7A2C3ED7783FC29CFE17740ED673184E5C6E9`): the `.rpm`s, the Arch
  packages and `SHA256SUMS`, which covers every other file.
- Releases carry Arch packages: `smith-cli-bin` for x86_64 and aarch64,
  and the rendered PKGBUILDs.
- The release archives carry the shell completions next to the man page.

### Changed

- Every release is built and tested natively on x86_64 and arm64 Linux and
  on Apple silicon and Intel macOS, tested on Windows, and installed on
  Debian, Fedora, Arch, macOS and Windows before it is published.
- `install.sh` run from Git Bash or MSYS on Windows points at
  `install.ps1`.

### Removed

- Releases are published on GitHub only: git.arzaroth.com keeps the ones up
  to 0.8.0, and `install.sh` no longer takes `--from forgejo`.

## [0.8.0] - 2026-10-15

### Added

- `auth setup-git` makes git use smith's login over HTTPS through
  `auth git-credential`, a git credential helper; a browser login is renewed
  before git gets it. `auth login` offers it after an HTTPS login.
- `auth login` over SSH offers to add one of your `~/.ssh/*.pub` keys to
  the account when none is there yet, or to generate one, so the first
  clone does not end at `Permission denied (publickey)`; `--skip-ssh-key`
  turns the offer off.

### Fixed

- `auth login --password` with an email as the username: smith looks up the
  account's username instead of failing with `user redirect does not exist`
  (HTTP 404).

## [0.7.0] - 2026-10-11

### Added

- A man page, `smith(1)`: `smith help man` prints it, the `.deb` and `.rpm`
  install it and the release archives carry `smith.1`.
- The `.deb` and `.rpm` have a changelog (`changelog.gz`, `rpm -q
  --changelog smith-cli`) made from `CHANGELOG.md`.

## [0.6.0] - 2026-10-10

### Added

- RPM packages: each release has `smith-cli-<version>-1.x86_64.rpm` and
  `.aarch64.rpm`, with bash, zsh and fish completions.

### Changed

- The Linux binaries are static PIE, loaded at a random address, and make
  their relocated read-only data read-only again at start.
- The Arch PKGBUILD `smith-cli` builds with Arch's own `zig` (0.16.x)
  instead of downloading one.

## [0.5.0] - 2026-10-09

### Added

- Debian packages: each release has `smith-cli_<version>_amd64.deb` and
  `_arm64.deb`, with bash, zsh and fish completions.
- PKGBUILDs for Arch, `smith-cli` (from source) and `smith-cli-bin`, in
  `packaging/arch`; not on the AUR yet.
- A source tarball, `smith-<version>.tar.gz`, among the release assets.

## [0.4.0] - 2026-09-29

### Added

- Boolean flags take a value as in gh (`=true`, `=false`, `=0`, `-d=false`):
  `repo edit --enable-wiki=false`, `release edit --draft=false`.
- `issue view` and `pr view` show the milestone.
- `repo list` takes gh's `--fork`, `--source`, `--visibility`, `--archived`,
  `--no-archived`, `-l/--language` and `--topic`.

### Fixed

- `milestone create --due` meant the end of that day in UTC, so a Forgejo
  east of UTC stored the next day; it is now the end of the day where you
  are, and due dates show as local days.
- `pr merge` retries for a few seconds when Forgejo says "try again later"
  (it is still checking the branch right after a push or `pr update-branch`),
  and otherwise says the branch may conflict.
- `pr merge -d` fast-forwards the base branch it switches to, from the pull
  request's repository, and leaves local branches alone outside a clone of
  that repository.
- `secret delete` and `variable delete` ask first and take `--yes`, like
  every other deletion; scripts that delete secrets or variables need to
  add `--yes`.
- `repo sync` on a fork that is already up to date says so, and on a fork
  it cannot sync says why, instead of Forgejo's "You can't sync this
  branch".

## [0.3.1] - 2026-09-29

### Added

- `install.sh`: `curl -fsSL https://raw.githubusercontent.com/Arzaroth/smith/master/install.sh | sh`
  installs the latest release (or `--version`), checked against the
  release's `SHA256SUMS`; `--dev` builds master from source.

### Fixed

- `smith --version` works without `HOME` set.

## [0.3.0] - 2026-09-29

### Added

- `smith config` has `pager` (with `SMITH_PAGER` and `PAGER`; lists, views
  and diffs page on a terminal) and `prompt` (`disabled`, or
  `SMITH_PROMPT_DISABLED`, never asks), and `-h HOST` for a host's own
  `git_protocol`.
- `smith alias import` reads gh's alias file; `alias set NAME -` reads the
  expansion from standard input; `alias delete --all`.
- `issue create` and `pr create` on a terminal end with submit, edit the
  body again, or cancel (exit 2).
- `SMITH_JQ` picks the jq program; jq's own error message is shown.
- `smith help reference` prints every command and flag as Markdown;
  `smith help skill` prints a SKILL.md so coding agents know how to use
  smith; `smith help <command>` shows a command's help, and `help
  environment`, `exit-codes` and `formatting` are gh's help topics.
- `smith api` takes `--jq` and `--template`.
- `--template` covers Go's text/template as gh documents it: pipelines,
  variables, `with`, `else if`, `printf`, comparisons, and gh's `tablerow`,
  `tablerender`, `truncate`, `color`, `autocolor`, `hyperlink`, `timefmt`,
  `pluck` and `contains`; errors name their position.

### Changed

- `run watch` stops on a run that needs approval (exit 8) or whose status
  Forgejo does not know (exit 1) instead of waiting forever.
- `pr list -s merged` and `--head` read on until they have `-L` results;
  `--head` lets Forgejo 16 narrow the list on the server.

### Fixed

- Piping smith into a program that stops reading early (`| head`) no
  longer ends with `smith: WriteFailed`.
- A request after a 204 no longer waits for the server to close the
  connection (seconds per `release upload --clobber`, `label delete` and
  similar on a kept-alive connection).
- The release workflow can publish on Forgejo, whose runner reaches the
  server over plain http.

## [0.2.0] - 2026-09-29

### Added

- Tokens are kept in the system keyring (Secret Service on Linux, the keychain
  on macOS) when there is one, and in `hosts.zon` otherwise or with
  `auth login --insecure-storage`. The browser login gives up after five
  minutes without a sign-in.
- `smith pr review` (approve, request changes, comment), `pr status`,
  `pr update-branch`, and `pr list --head`.
- `smith repo create` (also from a local clone, with `--push`), `fork`,
  `edit`, `sync` (a fork from its parent, a mirror from its source),
  `archive`, `unarchive`, `delete` and `set-default`.
- `smith release` list, view, create with assets, edit, upload, download,
  delete and delete-asset.
- `smith label` (with `clone` from another repository) and `smith milestone`;
  `--milestone` on issues and pull requests.
- `smith run download` unpacks a run's artifacts; `smith workflow list` and
  `workflow run` dispatch a workflow with inputs (`-F`, with `@file`, and
  `-f`, as in gh).
- `smith secret` and `smith variable`, for a repository, an organization or
  your account.
- `smith search` (repositories, issues, pull requests), `smith status` (what
  needs you across the host), `smith notification`, `smith ssh-key`,
  `smith gpg-key` and `smith org list`.
- `smith alias` (`set --clobber` to replace one, `--shell` for `!`) and
  `smith config` (editor, browser, git protocol).
- `-q/--jq` and `-t/--template` on every command with `--json`.
- Release archives for Linux and macOS, x86_64 and aarch64, published on
  both forges when a version is tagged.

### Fixed

- Server text quoted in smith's own messages (titles, names) can no longer
  carry terminal escape sequences.

## [0.1.0] - 2026-09-29

### Added

- `smith auth login` signs you in without making a token by hand: in the
  browser, like `gh auth login`, or in the terminal with your username,
  password and two-factor code. It picks the browser when the instance offers
  it and one can be opened; `--web`, `--password` and `--with-token` choose
  explicitly. A browser login renews itself.
- Login looks at what the instance offers first: Forgejo or Gitea and which
  version, browser sign-in, its page size, and the SSH hostname it advertises,
  so SSH remotes map back to the right host.
- `smith auth status`, `switch`, `logout` and `token`. Logins are kept in
  `~/.config/smith/hosts.zon` with mode 0600, as many hosts as you like and
  several accounts per host: `auth switch` changes the default host or the
  active account.
- `SMITH_TOKEN` is used for the default host only, so it never reaches
  another instance; `SMITH_TOKEN_<HOST>` sets a token for one host, and
  `SMITH_HOST` picks the default.
- smith works out the host and repository from the clone's git remotes
  (`upstream` first, then `origin`), or from `-R [HOST/]OWNER/REPO`. A remote
  on a forge that is not Forgejo, such as a GitHub mirror, is skipped, and
  the error says which remotes were checked.
- `smith repo clone`, `view` and `list`, taking `OWNER/REPO`, `HOST/OWNER/REPO`
  or `HOST:OWNER/REPO` (the SSH hostname works too). Cloning a fork adds an `upstream`
  remote for its parent.
- `smith issue list`, `view`, `create`, `close`, `reopen`, `comment` and
  `edit`, with labels by name, assignees, comments, and bodies from a flag, a
  file, standard input or your editor.
- `smith pr list`, `view`, `diff`, `create`, `checkout`, `merge`, `close`,
  `reopen`, `comment`, `ready`, `edit` and `checks`. Drafts are Forgejo's
  `WIP:` prefix; `pr create --fill` takes the title and body from the commits
  and opens from a fork when the branch is pushed to one; `pr checkout`
  handles forks; `pr merge` supports every Forgejo merge style, `--auto` and
  `--delete-branch`; `pr checks` shows every commit status and can `--watch`.
- `smith run list`, `view` (with `--log` and `--log-failed`), `watch` and
  `cancel` for Forgejo Actions.
- `smith api` for any API endpoint, `smith browse` to open a repository,
  issue, pull request or file, and `smith completion` for bash, zsh and fish.
- `--json` on list and view commands prints the API objects as Forgejo sent
  them; `--web` opens the page instead.
- `smith --help` and `smith --version`.
- Piped output follows gh's machine format: plain numbers, whole text,
  timestamps and a state column; exit code 4 when authentication failed.
- Built for servers you do not control: nothing a server sends can become a
  git option or a terminal escape sequence, environment tokens only go to
  exactly-named https hosts you configured, and `--web` only opens web
  addresses.
