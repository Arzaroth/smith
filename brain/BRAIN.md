# The brain

How smith works, written so it can be understood without reading the source.
Start here, drill through the two indexes, land on a leaf doc. The code is the
source of truth: when a doc disagrees with it, fix the doc.

| Topic | Where |
|---|---|
| Stack, toolchain, tasks | [stack.md](stack.md) |
| How the pieces fit | [architecture/index.md](architecture/index.md) |
| What each command does | [features/index.md](features/index.md) |
| Why it is shaped this way | [decisions.md](decisions.md) |
| Vocabulary | [glossary.md](glossary.md) |

## Find by question

| Question | Doc |
|---|---|
| How do I build, test or release? | [stack.md](stack.md) |
| Why Zig? Why no dependencies? | [decisions.md](decisions.md) |
| Where is the token stored, what overrides it? | [architecture/config.md](architecture/config.md) |
| How does smith know which repository I mean? | [architecture/repo-resolution.md](architecture/repo-resolution.md) |
| Why doesn't smith let std follow redirects? | [architecture/api-client.md](architecture/api-client.md) |
| How do I test a command without a server? | [architecture/testing.md](architecture/testing.md) |
| How does `pr checkout` handle forks? | [features/pr.md](features/pr.md) |
| Keyring or file: where does the token live? | [architecture/config.md](architecture/config.md) |
| How is a release built and published? | [stack.md](stack.md) |
| How do I install smith, or master? | [stack.md](stack.md) |
| How do I use glab commands with Forgejo? | [features/settings.md](features/settings.md#glab-mode) |
| How do aliases expand? | [features/settings.md](features/settings.md) |
| How do `--jq` and `--template` work? | [features/tools.md](features/tools.md) |
| What does "host" mean vs "ssh host"? | [glossary.md](glossary.md) |

## Feature catalog

| Group | Commands | Doc |
|---|---|---|
| branch | list, view, create, rename, delete, protection | [features/branch.md](features/branch.md) |
| tag | list, view, create, delete, protect, unprotect, protection | [features/tag.md](features/tag.md) |
| commit | list, view, status, diff, compare, pr | [features/commit.md](features/commit.md) |
| wiki | list, view, create, edit, delete, history, clone | [features/wiki.md](features/wiki.md) |
| project | list, view, create, edit, close, reopen, delete | [features/project.md](features/project.md) |
| package | list, versions, view, upload, delete, link, unlink | [features/package.md](features/package.md) |
| runner | list, view, delete, token | [features/runner.md](features/runner.md) |
| webhook | list, view, create, edit, delete, test | [features/webhook.md](features/webhook.md) |
| user | view, search, activity, starred, following, followers, follow, unfollow, blocked, block, unblock, edit | [features/user.md](features/user.md) |
| org | list, view, create, edit, delete, member, activity, visibility, label | [features/org.md](features/org.md) |
| team | list, view, create, edit, delete, member, repo | [features/team.md](features/team.md) |
| admin | user, org, email, cron | [features/admin.md](features/admin.md) |
| stack | create, save, amend, list, switch, delete, infer, first, last, prev, next, move, reorder, sync | [features/stacks.md](features/stacks.md) |
| shim | install, uninstall, run | [features/shim.md](features/shim.md) |
| auth | login, status, switch, refresh, logout, token, setup-git, git-credential | [features/auth.md](features/auth.md) |
| repo | clone, view, create, fork, edit, sync, archive, unarchive, delete, set-default, list, activity, rename, transfer, migrate, deploy-key, gitignore, license, readme, star, unstar, star-status, watch, unwatch, watch-status | [features/repo.md](features/repo.md) |
| issue | list, view, create, close, reopen, comment, edit, list-comments, edit-comment, delete-comment, attachment, dependency, lock, unlock, pin, unpin, timeline, delete, view-comment, templates | [features/issue.md](features/issue.md) |
| pr | list, view, diff, create, checkout, merge, close, reopen, comment, ready, edit, review, update-branch, status, checks, list-comments, edit-comment, delete-comment, attachment, dependency, lock, unlock, pin, unpin, timeline, delete, clean, backport, view-comment, reviews, commits | [features/pr.md](features/pr.md) |
| run | list, view, watch, cancel, rerun, download, delete, jobs, artifacts | [features/run.md](features/run.md) |
| workflow, secret, variable | list, view, run; list, set, delete; list, get, set, delete | [features/actions-settings.md](features/actions-settings.md) |
| release | list, view, create, edit, upload, download, delete, delete-asset, rename-asset, list-assets | [features/release.md](features/release.md) |
| time | list, create, delete, reset, start, stop, cancel, status | [features/time.md](features/time.md) |
| label, milestone | list, create, edit, delete, clone, import, export; list, view, create, edit, close, reopen, delete, issue | [features/planning.md](features/planning.md) |
| search, status, notification, ssh-key, gpg-key, activity | | [features/account.md](features/account.md) |
| config | get, set, unset, list, path, edit (glab mode) | [features/settings.md](features/settings.md) |
| alias | set, list, delete, import (gh mode) | [features/settings.md](features/settings.md) |
| api, browse, completion, help, doctor | reference, skill; --jq and --template | [features/tools.md](features/tools.md) |
