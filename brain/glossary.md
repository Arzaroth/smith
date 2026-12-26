# Glossary

- **Host**: a Forgejo instance, named by the hostname its web UI and API
  answer on (`git.example.com`). Config and tokens are keyed by it.
- **SSH host**: the hostname git uses over SSH when it differs from the host
  (`box.example.com`). Remote URLs are mapped back to their host through it.
- **Repo reference**: `owner/repo`, optionally prefixed `host/`, as taken by
  `-R` and `repo clone`.
- **Run**: a Forgejo Actions workflow run. Its jobs carry the logs.
- **Checks**: the combined commit status of a commit, which any CI can post,
  Forgejo Actions included.
- **Gate**: `mise run check`; must be green before a merge or release.
- **Draft**: a pull request whose title starts with `WIP: `.
- **Headless pull request**: one whose head is a ref rather than a branch
  (AGit flow, or a deleted head branch); checked out from
  `refs/pull/<n>/head`.
- **Mock**: the in-process Forgejo stand-in the tests talk to.
- **Account**: a login on a host, keyed by host and user; a host can have
  several, one of them active.
- **Default host**: the host used outside a clone: `SMITH_HOST`, else
  `default_host`, else the only one.
- **Keyring account**: an account whose `keyring = true`; its secrets are in
  the system keyring, the rest of its entry in `hosts.zon`.
- **Alias**: a shortcut in `config.zon`; `!` ones run with sh.

- A **shim** lets the smith executable answer as gt or fj. See the
  [compatibility contract](features/shim.md).
- A **recorded grammar** lists command paths, aliases, arguments and
  accepted flag spellings for one pinned CLI release.
