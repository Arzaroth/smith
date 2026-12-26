# Running gt and fj commands with smith

Use `smith shim run gt -- pr list --json number,title` or
`smith shim run fj -- auth list` to try a command without installing a launcher.

| Pinned CLI | Runnable paths | Handlers | Explicit refusals |
| --- | ---: | ---: | ---: |
| [Gitea CLI 2.3.0](gt-2.3.0.tsv) | 345 | 302 | 43 |
| [forgejo-cli 0.7.0](fj-0.7.0.tsv) | 173 | 173 | 0 |

## Reading the inventories

Each row names one runnable path. The **class** records the work identified
against the original smith tree. The **smith** column gives the current
counterpart or the closest command. The **dispatch** column records whether
smith has a handler. A handler can still reject an option, a combination of
options, or an operation that needs a different server capability.

- `direct` uses an existing operation. `translate` changes the spelling,
  defaults, argument interpretation or output.
- `improve-flags` needed additional options. `improve` needed new behavior.
- `server` has no matching operation on the target Forgejo API. `none`
  manages another program's installation or plugins.
- In the **flags** column, `same` keeps the meaning, an arrow names the
  translation, `new` needed implementation, `layer` belongs to argument
  handling, selection or output, and `server` needs a server capability.
- The **rejected options** column lists flags outside the handler's allowlist.
  The final columns give aliases and inherited flags. A dash means none.
  The complete spellings, short options, argument counts and value kinds
  are in the [gt grammar](../../src/shim/gt.zon) and
  [fj grammar](../../src/shim/fj.zon).

gt also recognizes `--debug`, `--host`, `--interactive`, `--no-input`,
`--sudo` and `--user` globally. fj has `--host`, `--cwd` and `--style`.
Use `--help` for a command's syntax. gt supports `--version` and `version`.
Use `fj version` for fj.

## Compatibility boundaries

- smith uses its own logins and preferences. It never writes fj's
  `keys.json`. For T3 Code, use gt. Installing fj is refused when it would
  activate existing fj credentials. A browser login renews through smith.
- Machine output takes priority. gt prints selected JSON fields and uses
  its exit codes. `gt schema` reports the pinned upstream field definitions,
  including commands unavailable on Forgejo. `gt pr list --local` has a
  separate branch schema. fj targets English output to a pipe. Help,
  completion descriptions, terminal layout and interactive prompts can differ.
- In dry runs, URLs in request bodies are masked. Webhook URLs can contain
  a credential anywhere in the path. This intentionally changes the value of
  `requests[].body.config.url` compared with gt.
- Forgejo lacks the project workflow, merge queue, runner group, workflow source,
  badge, code search and webhook delivery operations in the refused rows.
  Related options on other commands also fail, including project assignment,
  merge queue policy, runner groups and forced run cancellation.
- Some operations depend on the server version. Workflows are discovered
  from repository files. Forgejo 18 adds [project boards](../../brain/features/project.md),
  threaded replies and conversation resolution. Earlier servers accept
  same-line review comments. Smith checks the API before posting and never
  retries a failed threaded reply as a separate comment. Fork synchronization needs a local clone.
  Package version lookup uses the owner's package listing. Bulk package
  deletion depends on server support for deleting the collection.
- gt extensions, skills and self-upgrade are outside smith's installation
  model. gt aliases are stored separately and cannot execute shell operators.
  Login requires verified TLS for HTTPS and uses smith's supported login
  methods. Account selection on a local-only operation can be rejected.

## Reproducing the comparison

`mise run upstream` compares the recorded releases to new releases of gh,
gt and fj. It also checks the Forgejo API against the pinned release.
`mise run upstream-pin <tool> <version>` refreshes a record.
The crawler reads release help in bubblewrap with an isolated home.
The [crawler](../../tools/surface.py) also records gt's typed JSON schema
and accounts for hidden flags and commands confirmed in source.

After building smith, run `python3 tools/compare.py --jobs 2` to compare
[the sequences](../../tools/compare/) on disposable pairs of Forgejo servers.
This needs Podman and bubblewrap. The comparison normalizes server addresses,
generated IDs and times. A line starting with a tilde compares exit codes
only. A handler count measures routing coverage, not behavioral equivalence.

The source references were [Gitea CLI](https://gitea.com/gitea/cli)
(MIT) and [forgejo-cli](https://codeberg.org/forgejo-contrib/forgejo-cli)
(Apache-2.0 or MIT). The inventories contain command metadata. The help
and handlers are written for smith.
