# glab mode on Forgejo

smith uses gh syntax by default. Run `smith --mode glab mr list` for one
command, or save the mode with `smith config set mode glab`. The two modes
share smith's Forgejo logins, repository selection and preferences. Neither
requires another CLI on your path.

## Choosing the mode

```sh
smith config set mode glab
smith mr list
smith --mode gh pr list
smith config get mode          # still glab
smith config unset mode        # back to gh
```

You can also edit `config.zon` directly. A minimal file is
`.{ .mode = .glab }`. In an existing file, add the field to the existing
settings. Use `.gh` to select the original syntax.

A leading `--mode glab` or `--mode=glab` overrides the file for one
invocation. smith parses subsequent flags in the chosen mode. For example,
`-d` supplies a description for `mr create` and marks a draft for `pr create`.
Use `smith --mode glab help mr create` to inspect command flags.

Aliases are separate for each mode, so the same shortcut can expand to
`pr view` in gh and `mr view` in glab. Generate completions with
`smith completion bash`, `smith completion zsh` or `smith completion fish`.
The script uses the mode in effect when generated and understands explicit
overrides. Regenerate and reload it after changing the default.

## Examples with glab mode enabled

Use a checkout with a Forgejo remote or select a repository with
`-R owner/repo` where the command accepts it. Run `smith auth status` to
check the login. For a new host, use `smith auth login --hostname forge.example`.

```sh
smith mr list -R team/site --assignee @me -F json
smith mr create -R team/site -s fix-nav -b main -t 'Fix navigation' -d 'Keep the menu open'
smith mr view 42 -R team/site --comments
smith mr note 42 -R team/site -m 'Ready for review' --unique
smith issue list -R team/site --label bug
smith ci list -R team/site --ref main
smith ci trace test -R team/site --pipeline-id 7
smith repo view team/site -F json
smith release view v1.0 -R team/site
```

## What transfers

The [command inventory](glab-1.141.0.tsv) covers all 277 runnable commands
in the pinned glab 1.141.0 reference. The 107 translated commands list the
flags exposed by help. A dash means no command-specific flags. The remaining
170 give the reason smith declines the command. Use `smith --mode glab mr create
--help` to see short options. Flag values and combinations can have further
restrictions.

| Command family | Forgejo behavior |
| --- | --- |
| `mr` | Pull requests, reviews, general notes and inline review comments. Use `!42` or `42`, a branch, or a pull request URL. |
| `issue` | Issues and comments. Quote `'#42'` in the shell or use `42`. Pull requests sharing the same number space are excluded. |
| `ci` or `pipeline` | Actions runs and jobs. Run IDs serve as pipeline IDs. Use `smith --mode gh workflow run FILE` to dispatch a named workflow and `smith --mode gh run download` for artifacts. |
| `repo` | Repositories and collaborators. Creation defaults to private. `repo archive` downloads source. Use `repo update --archive` to archive a repository. |
| `label`, `milestone`, `release` | Repository metadata and release assets. `release create` updates an existing release unless you pass `--no-update`. |
| `variable` | Repository or organization Actions variables. Imports reject masked, hidden, protected, file or environment-specific values. Use `smith --mode gh secret` for secrets. |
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
  before switching. `smith --mode glab api repos/team/site` gives the original
  Forgejo response. GitLab API v4 paths and GraphQL are unavailable.
- Operations that require GitLab services, including Duo, incidents and
  managed OpenTofu state, exit with an explanation. Unsupported flags fail
  before the command runs.
