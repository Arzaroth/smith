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

Run `smith config path` to find the active preferences file. Smith starts
with `config.zon`. The first time Smith saves a mode or glab alias, it
writes the full preferences to `config-v2.zon` in the same directory.
Older versions keep using `config.zon`. Changes made by those versions
stay separate, even after `config unset mode`.

Before editing the mode by hand, run `smith config set mode glab` to
migrate your preferences. Check `smith config path`, then edit the
`.mode` field in `config-v2.zon`. Use `.gh` for the original syntax or
`.glab` for glab syntax. Editing `config.zon` directly does not migrate
it, so an older version can erase the new field on its next save.

Smith checks for concurrent changes before saving preferences with
`config edit`, `config set`, `config unset`, or an alias command. If the
file changed since Smith read it, Smith refuses the save. Run the command
again to apply your changes to the current file.

Saving `config-v2.zon` directly in an editor bypasses this check and can
overwrite a change another Smith command just saved. To edit preferences
with this protection, run `smith --mode glab config edit`.

A leading `--mode glab` or `--mode=glab` overrides the file for one
invocation. smith parses subsequent flags in the chosen mode. For example,
`-d` supplies a description for `mr create` and marks a draft for `pr create`.
Use `smith --mode glab help mr create` to inspect command flags.

Aliases are separate for each mode, so the same shortcut can expand to
`pr view` in gh and `mr view` in glab. Generate completions with
`smith completion bash`, `smith completion zsh` or `smith completion fish`.
These scripts use the mode in effect when generated and understand explicit
overrides. `smith completion powershell` uses the mode selected at generation
time. Regenerate and reload completions after changing the default.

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
smith work-items list -R team/site --type issue --state opened -F json
smith issue update 42 -R team/site --spend 30m
smith timelog list -R team/site --user @me -F json
smith todo list --type MergeRequest
smith repo contributors -R team/site -F json
smith ci list -R team/site --ref main
smith ci trace test -R team/site --pipeline-id 7
smith ci delete -R team/site --status failed --older-than 24h --dry-run
smith cr repository list -R team/site --include-tags -F json
smith repo view team/site -F json
smith release view v1.0 -R team/site
```

## What transfers

The [command inventory](glab-1.141.0.tsv) covers all 277 runnable commands
in the pinned glab 1.141.0 reference. The 156 translated commands list the
flags exposed by help. A dash means no command-specific flags. The remaining
121 give the reason smith declines the command. Use `smith --mode glab mr create
--help` to see short options. Flag values and combinations can have further
restrictions.

| Command family | Forgejo behavior |
| --- | --- |
| `stack` | All 14 [native stack commands](stacks.md) share state with gh mode. |
| `mr` | Pull requests, reviews, general notes and inline review comments. Use `!42` or `42`, a branch, or a pull request URL. |
| `issue` | Issues and comments. Quote `'#42'` in the shell or use `42`. Pull requests sharing the same number space are excluded. |
| `work-items` | Create, update, list and delete issues. Lists return `data` and `pagination`. Pass the returned `next_cursor` to `--after` on the next call. |
| `timelog` | Tracked time on issues and pull requests in a repository or organization. Use `--user @me` for your entries. |
| `todo` | Forgejo notifications. Unread means pending. `todo done ID` marks one thread as read. **`todo done --all` marks all notifications on the host as read.** |
| `ci` or `pipeline` | Actions runs and jobs. Run IDs serve as pipeline IDs. Use `ci delete --dry-run` to inspect the exact requests before deleting runs. |
| `job artifact` | Extract unexpired artifacts from the latest successful run on a ref when it has a single job with the requested name. Existing files are preserved. |
| `repo` | Repositories and collaborators. Creation defaults to private. `repo archive` downloads source. Use `repo update --archive` to archive a repository. |
| `label`, `milestone`, `release` | Repository metadata and release assets. `release create` updates an existing release unless you pass `--no-update`. |
| `variable` | Repository or organization Actions variables. Imports reject masked, hidden, protected, file or environment-specific values. Use `smith --mode gh secret` for secrets. |
| `packages` | Packages linked to the selected repository. Upload and download use the generic registry. Downloads check SHA-256 by default. |
| `container-registry` or `cr` | List, view and delete linked container images and tags. Use a named tag for tag deletion. |
| `runner`, `user events` | List or create Actions runners, delete a runner registered to the current checkout and inspect the signed-in user's activity. |
| `deploy-key`, `ssh-key`, `gpg-key` | Repository deploy keys and account public keys. |
| `auth`, `config`, `alias`, `api` | smith logins and preferences, glab-specific aliases and the Forgejo REST API. |

## Review drafts and conversations

```sh
smith mr note draft create 42 -m 'Please add a test.'
smith mr note draft create 42 --file src/menu.zig --line 18 -m 'Check the empty case.'
smith mr note draft list 42 -F json
smith mr note draft update 42 1 -m 'Please add a regression test.'
smith mr note draft delete 42 2 --yes
smith mr note draft publish 42 --yes
```

Drafts are private local files in smith's configuration directory, scoped to
the server, repository, pull request and signed-in account. On Windows,
Smith protects draft contents with the current user's Data Protection API.
Use `--old-line`
for a line on the removed side. If the head changes, delete and recreate
affected inline drafts. Publication combines general notes into the review
body and sends the inline comments in the same request. A rejected review
keeps the drafts for correction. If Smith cannot tell whether Forgejo
accepted a review, it blocks repeat publication. Check Forgejo, list the
local drafts, save any unpublished text and delete the affected drafts.
Recreate only the notes you still need to publish.
`--reviewer-state requested_changes` requests
changes. The default and `reviewed` submit comments without approval.

On Forgejo 18, use an inline note ID from `mr note list 42` with
`mr note create 42 --reply 6 -m 'Fixed'`, `mr note resolve 42 6` or
`mr note reopen 42 6`. Smith checks server support before sending a write.
The [Forgejo 18 API definition](https://codeberg.org/forgejo/forgejo/src/commit/6aced1c324561f2bfb905e6e2e7d89d505939c84/templates/swagger/v1_json.tmpl)
also adds project boards and team invitations. The native `smith --mode gh
project` commands manage Forgejo boards. GitLab projects correspond to
repositories in glab mode.

`mr issues 42` lists same-repository issues with active closing references
to the selected pull request. It reads the issue timelines, which can take
time on large repositories.

## Maintenance and credentials

- `repo prune --dry-run` previews local branches whose exact tips match merged
  pull requests from this repository. `--merged` uses ancestry of the local
  default branch. Smith preserves checked-out branches, the default branch,
  protected branches, stack bases and layers, and `--exclude` patterns.
  Review the preview before running `repo prune --yes`. Avoid concurrent
  checkouts. If Smith detects a checkout during deletion, it tries to
  restore that branch at the original tip and reports the race.
- `schedule list -F json` lists each cron declaration under `on.schedule`
  in Actions workflows on the default branch. Edit the workflow to change it.
- `changelog generate --from v1.0.0 --to HEAD --version 1.1.0` prints
  Markdown from local commits with a `Changelog:` trailer. The start is
  exclusive. Use `--trailer` for another key or `--date` for an ISO timestamp.
  GitLab changelog configuration files are unsupported.
- `token list --user @me` lists personal token metadata. `token revoke
  --user @me NAME` also accepts an ID. Forgejo requires the account password
  for deletion. Smith prompts on a terminal or reads it from standard input.
  Never put it in a command argument. Group and project tokens are unavailable.
- `auth configure-docker` registers `docker-credential-smith` for the selected
  Forgejo registry in Docker's configuration. Put `~/.local/bin` on PATH.
  Docker runs `auth docker-helper get` with the registry on standard input.
  The helper returns the login and token for an exact configured host and
  port. Avoid logging its output. Smith preserves unrelated Docker settings
  and refuses to replace another helper for the same host.

## Where the Forgejo model differs

- `ci run -b main` dispatches the one workflow with a `workflow_dispatch`
  trigger on that ref. Set declared inputs with `--input name:value`. If
  several workflows qualify, choose one with `smith --mode gh workflow run FILE`.
  Forgejo associates artifacts with runs. For multi-job runs, use
  `smith --mode gh run download ID` to download by run.
- `issue create --linked-issues 1,2` adds references to the description.
  `--link-type blocks` and `--link-type is_blocked_by` create dependencies.
  `--template` accepts a file path or a name in the checkout's
  `.gitlab/issue_templates` or `.gitlab/merge_request_templates` folder.
  With `-R`, named templates come from the selected project's default branch.
  `--attach` takes local files and uses Forgejo attachments. Creating a
  ticket and uploading its files are separate requests.
- `mr update --fill` reads commits from the selected pull request.
  `mr todo` can reopen an existing notification for that pull request.
  Forgejo cannot create a notification on demand.
- `repo contributors` groups commit authors by email on the default branch.
  It reads the commit history before sorting and paging, so a large repository
  may take a while. The report omits GitLab's addition and deletion counts.
  `repo mirror --direction push` configures an outbound mirror for an existing
  repository. Use an HTTPS or SSH URL without embedded passwords.
- The ID shown by `cr repository list` is the oldest linked package version
  ID for that image. List again if you remove that version. Repository
  deletion removes all its linked tags. smith checks their IDs and project
  links before sending the first delete request.
- `config edit` opens smith's shared preferences and checks the edited ZON
  before saving. `alias set --shell` stores a shell command for glab mode.
  The Git credential helper works in both modes.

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
