# glab commands on Forgejo

Use `smith glab` in a checkout with a Forgejo remote, or select a repository
with `-R owner/repo` where the command accepts it. Run `smith auth status` to
check the login. For a new host, use `smith auth login --hostname forge.example`.

```sh
smith glab mr list -R team/site --assignee @me -F json
smith glab mr create -R team/site -s fix-nav -b main -t 'Fix navigation' -d 'Keep the menu open'
smith glab mr view 42 -R team/site --comments
smith glab mr note 42 -R team/site -m 'Ready for review' --unique
smith glab issue list -R team/site --label bug
smith glab ci list -R team/site --ref main
smith glab ci trace test -R team/site --pipeline-id 7
smith glab repo view team/site -F json
smith glab release view v1.0 -R team/site
```

## Choosing the command name

`smith glab mr list` and `smith shim run glab -- mr list` use the same parser.
Both work with the real GitLab CLI installed. For a program that executes
`glab` directly, use `smith shim install glab`. To keep the change local to a
single process, choose a separate directory and put it first on that process's
`PATH`. If glab is already on the path, installation requires `--force`. Even
with this flag smith refuses to replace another program at the destination.

```sh
smith shim install glab --dir "$HOME/.local/lib/smith-shims" --force
PATH="$HOME/.local/lib/smith-shims:$PATH" glab mr list
smith shim uninstall glab --dir "$HOME/.local/lib/smith-shims"
```

Use `smith completion bash` for the nested command and `smith glab completion
-s bash` for the standalone name. Both also accept `zsh` and `fish`.

## What transfers

The [command inventory](glab-1.141.0.tsv) covers all 277 runnable commands
in the pinned glab 1.141.0 reference. The 107 translated commands list the
flags exposed by help. A dash means no command-specific flags. The remaining
170 give the reason smith declines the command. Use `smith glab mr create
--help` to see short options. Flag values and combinations can have further
restrictions.

| Command family | Forgejo behavior |
| --- | --- |
| `mr` | Pull requests, reviews, general notes and inline review comments. Use `!42` or `42`, a branch, or a pull request URL. |
| `issue` | Issues and comments. Quote `'#42'` in the shell or use `42`. Pull requests sharing the same number space are excluded. |
| `ci` or `pipeline` | Actions runs and jobs. Run IDs serve as pipeline IDs. Use `smith workflow run FILE` to dispatch a named workflow and `smith run download` for artifacts. |
| `repo` | Repositories and collaborators. Creation defaults to private. `repo archive` downloads source. Use `repo update --archive` to archive a repository. |
| `label`, `milestone`, `release` | Repository metadata and release assets. `release create` updates an existing release unless you pass `--no-update`. |
| `variable` | Repository or organization Actions variables. Imports reject masked, hidden, protected, file or environment-specific values. Use `smith secret` for secrets. |
| `packages` | Packages linked to the selected repository. Upload and download use the generic registry. Downloads check SHA-256 by default. |
| `runner`, `user events` | List or create Actions runners and inspect the signed-in user's activity. |
| `deploy-key`, `ssh-key`, `gpg-key` | Repository deploy keys and account public keys. |
| `auth`, `config`, `alias`, `api` | smith logins and preferences, glab-specific aliases and the Forgejo REST API. |

## Details for scripts

- smith uses its own credentials. It leaves glab's configuration and tokens
  alone. Use a Forgejo token and an explicit `--hostname` when logging in.
  A configured `GITLAB_HOST` can select an existing smith host. An unknown
  value is ignored. Prefer `-R host/owner/repo` for an explicit destination.
- `mr create -s fix-nav` expects the branch on the server. `--push` publishes
  it. `--fill` takes the title and description from commits and implies a
  push unless you pass `--push=false`. smith checks that the remote has one
  push destination matching the selected head repository.
- Set `--squash` and `--remove-source-branch` at merge time. `mr merge --sha`
  checks the head and sends its full commit ID to Forgejo. Removing the
  source branch leaves the local branch alone. `mr revoke` dismisses the
  caller's approval and preserves its discussion. Forgejo checks permission
  to dismiss the review.
- Use `-F json` on commands that offer it. Translated output includes fields
  such as `iid`, `web_url`, `source_branch` and `author.username`. Scripts
  relying on GitLab-specific fields or exact text should check the output
  before switching. `smith glab api repos/team/site` gives the original
  Forgejo response. GitLab API v4 paths and GraphQL are unavailable.
- Operations that require GitLab services, including Duo, incidents and
  managed OpenTofu state, exit with an explanation. Unsupported flags fail
  before the command runs.
