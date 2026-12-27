# Decisions

Non-obvious choices and why they were made. Append, do not rewrite history;
when a decision is reversed, add the reversal with its reason.

## Zig, standard library only (2026-09-29)

Chosen for fun over Rust, which the sibling tools (remuda, selvedge) use. The
cost is a pre-1.0 language whose standard library breaks between releases, so
the Zig version is pinned in `.mise.toml` and bumped deliberately. No
third-party packages: the standard library covers HTTP, TLS and JSON, and
every dependency would be one more thing to port on each Zig bump.

## Shell out to git (2026-09-29)

Clone, fetch and checkout run the user's `git` rather than a library, so SSH
keys, agents, credential helpers and `insteadOf` rewrites behave exactly as
they do in the terminal.

## gh's command surface (2026-09-29)

Commands and flags copy `gh` wherever Forgejo can back them, so muscle memory
carries over. Where Forgejo has no equivalent (gists, codespaces), the command
is absent rather than approximated.

## Forgejo first, GitHub mirror (2026-09-29)

The repo lives on git.arzaroth.com and is push-mirrored to GitHub, so smith is
developed through its own pull requests and pipelines. CI lives in
`.github/workflows/`, like the sibling repos: Forgejo's runners read it too,
and the same file runs on both sides of the mirror, so it installs mise with
the `mise.run` script rather than an action only one side can resolve. The
mirror's GitHub token therefore needs the Workflows permission.

## One arena per invocation (2026-09-29)

Every command allocates from the process arena and frees nothing
individually. An invocation lives for a few HTTP calls, so per-object
ownership would add error paths without saving memory. Tests wrap the same
code in an arena over `std.testing.allocator`.

## ZON for the config file (2026-09-29)

`hosts.zon` rather than JSON or TOML: `std.zon` parses and serialises it with
no dependency, and it reads like the rest of the project. The file is small
and edited by `smith auth` far more often than by hand.

## Auth header and redirects handled by smith (2026-09-29)

Zig 0.16's HTTP client never sends `privileged_headers`, and the standard
authorization header it does send is kept on a redirect to any host. smith
therefore sends the token through the standard header, turns std's redirects
off, and follows a redirect only within the same scheme, host and port. The
bug was invisible in manual testing against public repositories, which is
why the mock records the authorization header.

## git's output on stderr (2026-09-29)

Commands that run git (`repo clone`, `pr checkout`, `pr merge -d`) send its
stdout to smith's stderr: smith's stdout is for what smith produces, so it
can be piped. The test runner makes this a hard rule too, since a test
binary's stdout is the build runner's protocol pipe.

## Remotes matched on both URLs (2026-09-29)

A remote identifies the forge either by the URL git fetches from (after
`insteadOf`) or by the URL as configured. Aliases like `fj:owner/repo` only
parse after rewriting; a rewrite to a local mirror only parses before it.

## Drafts as a title prefix (2026-09-29)

Forgejo has no draft flag in its API; its UI treats a `WIP:` title prefix as a
draft. `pr create --draft`, `pr ready` and the `draft` state in `pr list`
work on that prefix.

## Checks from commit statuses (2026-09-29)

`pr checks` reads the head commit's combined status rather than Actions runs,
so Woodpecker, Drone and anything else that posts statuses shows up next to
Forgejo Actions.

## Login without handling tokens (2026-09-29)

Creating a token by hand is not a login. `auth login` offers the browser
(OAuth authorization code with PKCE and a loopback redirect, like gh) and the
terminal (username, password and TOTP, which create a scoped token, like tea),
and chooses between them from what the instance and the machine offer.
Pasting a token stays as `--with-token` for scripts.

For the browser route smith borrows Forgejo's built-in public clients (`tea`,
then `git-credential-oauth`) rather than asking every user to register an
application: they exist on default installs and accept any loopback port.
The cost is a consent screen naming that client. An instance without them
gets a one-time registration, remembered per host.

## Capabilities probed, not assumed (2026-09-29)

Instances differ by version, fork (Forgejo or Gitea) and configuration. What
smith depends on is learnt at login from unauthenticated endpoints, including
whether a built-in OAuth client exists, told apart by the token endpoint's
`invalid_client` versus any other error for a made-up code.

## Environment tokens are aimed at one host (2026-09-29)

`SMITH_TOKEN` used to replace the token of whatever host a command resolved
to, so with two hosts configured, or a clone pointing somewhere unexpected,
a token meant for one instance could be sent to another. It now reaches only
the default host; `SMITH_TOKEN_<HOST>` targets any other. gh splits the same
way (`GH_TOKEN` for github.com, `GH_ENTERPRISE_TOKEN` for `GH_HOST`).

## Accounts rather than hosts (2026-09-29)

The config holds one entry per *(host, user)* with one active per host,
rather than a nested map of hosts to accounts: every existing reader keeps
seeing a flat list and `Config.find` keeps returning one entry per host, so
only `auth` had to learn about accounts.

## Hostile servers are in the threat model (2026-09-29)

smith talks to instances the user may not control, reached from a clone's
remotes or a `-R` typo, so the max review of the MVP treated server data as
untrusted: a name from the API never reaches git where it could read as an
option (`--`, and refusing names that start with `-`), environment tokens go
only to exactly-named trusted https hosts, `--web` opens only http(s) URLs,
and control characters are stripped before server text reaches the
terminal.

## A fork's branch never lands on ours (2026-09-29)

`pr checkout` of a fork whose branch is called `main` used to fast-forward
the user's `main` onto the fork, and `-d` could delete a same-named branch
of the user's own. Checkouts now fall back to `pr-<n>` when the name is
taken, smith marks the branches it makes (`branch.<name>.smith-pr`), and `-d`
only deletes those, or a same-repository branch tracking the head.

## Piped output follows gh's machine format (2026-09-29)

Tables piped to another program print plain numbers, whole text, raw
timestamps and the state that colour carries on a terminal, so scripts
written against gh's piped output port over.

## The token follows the API, not the URL (2026-09-29)

Forgejo lets anyone who can edit a release add an external asset, whose
download URL is whatever they typed, and `release download` fetched it with
the token. Redirects already dropped the token off-host; now an absolute URL
gets it only when its scheme, host and port are the API's own, from the
first request.

## Scrub stderr as a whole (2026-09-29)

smith's confirmations and errors quote server text (titles, names, tags) in
some sixty places. Rather than wrapping each, stderr on a terminal goes
through `term.Scrubber`, which applies `term.clean`'s rule to everything
written, so a new message cannot forget. smith never writes escape sequences
to stderr itself; piped stderr stays byte-exact.

## Stream release assets and artifacts (2026-09-29)

Uploads and downloads used to be read whole into memory (up to 2 GiB for an
upload). They now stream between the file and the socket, and downloads land
in a temporary file renamed into place, so a failed transfer leaves nothing
half-written.

## Filtered lists read until they have enough (2026-09-29)

`pr list -s merged` and `--head` used to fetch four times `-L` and filter,
coming back short in busy repositories. They now read whole pages until `-L`
items pass or the list ends, which can mean many requests for a rare match;
a correct answer was preferred over a small bound. The max review added
a ceiling of 100 pages (failing on incomplete results) so a hostile or enormous server
cannot keep smith paging forever.

## Opt-in paging (2026-09-29)

Commands ask for the pager (`cli.Command.pages`) rather than smith paging
everything on a terminal: prompts, the editor, watch modes and `api` output
would fight a pager for the terminal. Lists, views and `pr diff` page, as in
gh.

## A blocked run ends the watch (2026-09-29)

Forgejo's `blocked` is a run from a fork waiting for someone to approve it,
which waiting will not change, so `run watch` stops with exit 8 (pending, as
gh reports) and says what it needs; `unknown` stops with exit 1.

## Agents get a reference and a skill, not an MCP server (2026-09-29)

Coding agents already have a shell, and smith already has `--json`, `--jq`
and non-interactive flags, so an MCP server would only restate the CLI and
drift from it. Instead `smith help reference` renders the command tree as
Markdown and `smith help skill` prints a `SKILL.md`; both come from the
binary, so what an agent reads always matches the smith it runs.

## --dev builds from source, no nightly release (2026-09-29)

`install.sh --dev` builds master's tip on the user's machine instead of
downloading a rolling nightly release. A nightly would need a CI build on
every push and a moving tag, and the Forgejo push mirror syncs tags to
GitHub, so a tag made on one side would fight the other. Building takes a
minute or two, needs no git (a source tarball of the exact commit), and
always matches master; the Zig it builds with is pinned and checked.

## Due dates are local days (2026-09-29)

`--due 2026-12-31` was sent as 23:59:59 UTC; a Forgejo in Paris stored it as
00:59:59 on January 1st and every view showed the wrong day. A person typing
or reading a date means their own day, so smith now sends the end of that
day at the machine's offset and shows due dates in the local zone. The
offset comes from the zone file through `std.tz`, plus an evaluator for its
POSIX rule footer, rather than from `date`, to stay free of child processes
and of GNU/BSD differences.

## Distribution packages from the release assets (2026-10-09)

Zig has no `cargo-deb`, so the `.deb` comes from nfpm (pinned in
`.mise.toml`): it repackages the static musl binary that the archives
already ship, with completions and docs, and needs neither dpkg nor a
Debian machine. The Arch packages are named `smith-cli` and `smith-cli-bin`
because the AUR's `smith` is an unrelated editor that installs a `smith`
binary too, so both conflict with it; they are not uploaded yet.
`smith-cli` builds from the release's source tarball with Arch's `zig`,
held to the pinned patch or a newer patch in the same minor version
(`zig>=0.17.1`, `zig<0.18.0`) since Zig breaks its standard library between
minor versions: when Arch moves on, the package cannot be built until smith
does, which an AUR package that downloads its own Zig would avoid, at the
price of running a compiler Arch did not build. It runs the test suite in
`check()`. The `.rpm` comes from the same nfpm config, with Fedora's paths
(`site-functions`, `%license`, `%doc`) and a file dependency for
`secret-tool` (its package is `libsecret` on Fedora, `secret-tool` on
openSUSE) where they differ from Debian's. The release archives are not
byte-reproducible, so the PKGBUILDs are rendered from the very archives a
release ships: in its `arch` job (attached as the PKGBUILD tarball), or
after it from its published `SHA256SUMS` (`mise run aur`) for the AUR.
Both package formats carry a changelog converted from `CHANGELOG.md`
(`packaging/changelog.awk`, one entry per bullet; it stops on a heading
without a date, a release without bullets or a line it cannot place, so
the gate's `packaging-check` catches a `CHANGELOG.md` it would misread). nfpm builds the rpm's
`%changelog` from it, but its Debian rendering neither wraps lines nor
uses the name lintian wants for a native package (`changelog.gz`), so the
`.deb` ships a `changelog.gz` the script writes itself and `mise run dist`
gives nfpm the changelog for the rpm only. The man page is generated
(`smith help man`) like the completions, not written by hand, so it lists
the same commands and flags as `--help`.

## Static PIE on Linux (2026-10-09)

The Linux binaries and the test binary are built with `pie = true`: a static
PIE that relocates itself at start, so the kernel loads it at a random
address. A fixed load address would hand an attacker who found a
memory-safety bug the location of every gadget; smith reads data from
servers it treats as hostile. ReleaseSafe's checks make such a bug unlikely.
PIE moves the pointer tables (vtables included) from read-only `.rodata` to
`.data.rel.ro`, which only a loader makes read-only again, and a static
binary has none: `relro.protect`, first thing in `main`, finds the
`PT_GNU_RELRO` segment through the auxiliary vector and `mprotect`s it, as
glibc's loader would. Debug builds use Zig's own linker, which emits no
RELRO segment, so its test runs in ReleaseSafe in the gate. The binary grows
by about 1.4%.

## Releases on GitHub only (2026-10-16)

The release builds, tests, signs and checks on GitHub's runners and is
published there alone, as wyrmyon's are; the Forgejo repository keeps its
releases up to 0.8.0 and `install.sh` lost `--from forgejo`. Only GitHub
has native arm64 Linux, macOS and Windows runners, a Forgejo build would
give a second set of bytes for the same version, and copying GitHub's files
to Forgejo needs a Forgejo token kept on GitHub, one more credential for a
mirror nobody installed from. Forgejo Actions still runs the gate on pull
requests; its copy of the release workflow skips itself. Each release is a
draft until every file is up.

## A signing key of smith's own (2026-10-16)

Releases are signed with a key used for smith alone, not one shared with
the other projects: its private half sits in GitHub's secrets, so a
leak, a rotation or a revocation stays within one project, and importing
it into rpm or pacman trusts smith's packages and nothing else. A primary
key with per-project subkeys would not give that last property. The public
half is `packaging/smith.asc`; once it is committed a release refuses to
go out unsigned.

## Windows by word-splitting, not a shell (2026-10-16)

On Windows smith runs the pager and editor settings by splitting them into
words (double quotes keep a path with spaces together) instead of handing
them to `sh -c`, since a Windows machine may have no `sh`; only `!`
aliases, which are shell scripts by definition, need one (Git for Windows
brings it). Every program smith starts is looked up on `PATH` first
(`platform.executable`), as Windows would otherwise try the current
directory before it and run a `git.cmd` a cloned repository planted.
Tokens stay in `hosts.zon` there: a Credential Manager backend can come
later. The x64 binary is cross-compiled on Linux and only tested and
packaged on Windows; arm64 Windows runs it under emulation, since Zig
0.16.0's optimized aarch64 Windows builds crash. The MSI is per-user, so it
needs no elevation, and unsigned: Authenticode needs a paid certificate,
and `SHA256SUMS.asc` already covers it.

## Standing in for gt and fj, from their recorded grammar (2026-12-26)

Each CLI's commands, flags, arity and JSON field names are recorded from a
release's `--help` (`tools/surface.py`), and the parser runs on that record.
A handwritten tree would drift, and a flag it forgot would be a wrong action
instead of an error. Text is never recorded, so no licence question arises.
A command or flag smith does not handle is refused, never ignored.

- smith never writes tokens to fj's `keys.json`, not even as an option: they
  would leave the keyring for a plain file and go stale on refresh.
- What gt or fj can do and smith cannot becomes a public smith command, not
  code only the shim reaches.
- gt's text is documented as unstable, so its JSON and exit codes are matched.
  fj has no JSON, so its piped English text is.

## Select the command syntax before parsing flags (2026-12-26)

`smith config set mode glab` changes the default grammar. `smith --mode gh`
or `smith --mode glab` selects one grammar for a single invocation. The
setting belongs to smith because both modes use the same Forgejo logins.
The standalone shim names remain `gt` and `fj`.

Rewriting `mr` to `pr` before parsing would change the meaning of short
flags. For example, `smith --mode glab mr create -d` takes a description
and `smith --mode gh pr create -d` marks a draft. The adapter parses the
flags first, then calls a shared command or a Forgejo endpoint.

The generated command pages in the glab source release identify which flags
take values. The upstream checker reads those pages and records the grammar
in `glab.zon`. The handlers own the translation to Forgejo and explain
operations for which the server has no equivalent. Login, token storage and
the REST API remain smith's.

## Shared command handlers and native parsing (2026-12-26)

Native commands can bind a handler selected by command path at compile time.
This keeps a single implementation for operations such as editing team
permissions. The binding supplies smith's own host, repository and output
rules so environment variables for another CLI cannot redirect a write.

A gt dry run keeps the request structure but masks URL fields, even when
the upstream tool shows them. A secret may be embedded in the path with
no query string to identify it.

## Keep stack state in the clone and private reviews in the user profile (2026-12-26)

Switching command modes should preserve a stack, including its branch
order, pull requests and recovery state. The native command tree supplies
both parsers. Store its state beside Git's refs and check for other
worktrees before replay. A shared clone may have several Forgejo accounts.
Draft files use owner-only permissions on Unix and user-scoped encryption
on Windows. Check the head before publishing line comments.

## Isolate preferences that older versions discard (2026-12-27)

Older smith binaries silently omit unknown fields when saving preferences.
Once Smith saves a mode or glab alias it uses `config-v2.zon` for the whole
profile. The original file remains available for older binaries. Keeping
one active file lets `config edit` replace all preferences together.
