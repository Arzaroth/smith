# Stack

- **Language**: Zig 0.17.1, pinned in `.mise.toml`. The entry point takes
  `std.process.Init` (arena, `Io`, args) and writes through buffered
  `Io.File.Writer`s that must be flushed.
- **Dependencies**: the Zig standard library only. HTTP and TLS come from
  `std.http.Client`, JSON from `std.json`. Git work shells out to `git`.
- **Version**: `build.zig.zon` `.version`, passed to the binary as the
  `build_options.version` module by `build.zig`; `-Dversion=` overrides it
  (`install.sh --dev` builds `<version>-dev+<commit>`).
- **Tasks** (`mise run <task>`): `build`, `run`, `test` (`zig build test
  -Dtest-filter=<text>` for a subset), `fmt`, `check` (the
  gate: `zig fmt --check`, `shellcheck mise-tasks/*`,
  `mise-tasks/installer-check` (shellcheck of `install.sh`, its Zig
  version against `.mise.toml`'s, and an offline run of it),
  `mise-tasks/packaging-check` (shellcheck of the Mac signing scripts and PKGBUILD templates,
  `smith-cli`'s `zig` bounds against the version `.mise.toml` pins,
  and a package changelog entry for every release in `CHANGELOG.md`),
  tests,
  safe build), `release <x.y.z>` (`mise-tasks/release`), `dist`
  (`mise-tasks/dist`: stripped safe archives for x86_64 and aarch64
  Linux (static musl, PIE) and macOS, `smith-cli_<version>_{amd64,arm64}.deb`
  and `smith-cli-<version>-1.{x86_64,aarch64}.rpm` built by nfpm from
  `packaging/nfpm.yaml` with completions, the man page (`smith help man`)
  and a changelog made from `CHANGELOG.md` by `packaging/changelog.awk`, the source
  tarball `smith-<version>.tar.gz` (`git archive` of HEAD, without what
  `.gitattributes` marks `export-ignore`), and `SHA256SUMS` over
  all of them; the archives carry `smith.1` and `completions/`, and
  `smith-<version>-x86_64-windows.zip` holds `smith.exe`; given
  targets it builds only theirs, and the source tarball with `--source`),
  `arch` (`mise-tasks/arch`, on Arch as a regular user after `dist`:
  `smith-cli-bin` for x86_64 and aarch64 from the musl archives, `smith-cli`
  from source when pacman's Zig and the compiler on PATH meet the
  PKGBUILD bounds, and
  `smith-<version>-pkgbuild.tar.gz` with both rendered PKGBUILDs),
  `aur <x.y.z>` (`mise-tasks/aur`: renders
  `packaging/arch/{smith-cli,smith-cli-bin}/PKGBUILD.in` and their
  `.SRCINFO` into `dist/aur` with the published release's checksums, or a
  local `SHA256SUMS` with `--sums`), `coverage` (`mise-tasks/coverage`:
  `zig build coverage` runs the tests under kcov, which must be installed,
  and it prints the files below 100% and the total; the HTML report lands in
  `zig-out/coverage` or `<prefix>/coverage` with `-p` or `--prefix`).
- **CI**: `.github/workflows/ci.yml` runs the gate on Forgejo Actions and,
  through the mirror, on GitHub Actions, where it also runs the tests on
  arm64 Linux, Apple silicon and Intel macOS, and x64 and arm64 Windows
  (Zig from `mlugg/setup-zig`, which reads `minimum_zig_version`; Zig
  0.16.0 crashed when it compiled on arm64 Windows, so that runner runs a
  test binary x86_64 Linux cross-compiled with `zig build test-exe`). The
  arm64 runner also starts an optimized native build 20 times to catch
  intermittent crashes before we ship an arm64 archive. The
  GitHub-only jobs give mise the job's token against the API rate limit.
  CI can be started by hand on any branch. `.github/workflows/release.yml`
  runs on GitHub only ([decision](decisions.md#releases-on-github-only-2026-10-16)),
  for a `v*` tag, `workflow_dispatch` with a tag, or, without publishing, a
  branch push touching the packaging:
  - **build**, one runner per target: the gate on x86_64 Linux, the tests
    elsewhere, `mise run dist <target>` (x86_64 Linux adds the source
    tarball), and the binary's `--version` against `build.zig.zon` (and the
    tag, when publishing).
  - **macos** runs on a separate Mac after the builds. The two Mac inputs
    use `unsigned-*` artifact names so only the repackaged `dist-macos`
    reaches **checksums**. `packaging/macos/sign.sh` signs both executables
    with the hardened runtime and identifier `com.arzaroth.smith`. A branch
    dry run uses ad hoc signatures in the empty `macos-dry-run` environment.
    On a release the `macos-signing` environment only allows `v*` tags.
    A temporary keychain holds the Developer ID Application identity.
    One ZIP goes to Apple for both architectures. Only an accepted submission
    allows the original archive layout to be rebuilt. The ZIP stays private.
    `bash packaging/macos/test.sh` runs offline with stub Apple tools on the
    Linux release runner, covering rejection, missing credentials and cleanup.
  - **windows**: the tests, then a per-user x64 MSI
    (`packaging/windows/smith.wxs`, WiX 5) from the zip x86_64 Linux
    cross-built, installing into `%LOCALAPPDATA%\Programs\smith` and
    adding it to the user `PATH`.
  - **arch** runs `mise run arch` in an `archlinux` container and keeps
    `smith-cli-bin` and the PKGBUILD tarball. The source package declares
    jq in `checkdepends` for the CLI tests. The workflow installs it
    before running makepkg. Both packages list jq as optional for `--jq`.
  - **checksums**: with the `SMITH_GPG_KEY` and `SMITH_GPG_PASSPHRASE`
    secrets and `packaging/smith.asc` committed, `rpmsign` signs the rpms,
    the Arch packages get detached `.sig`s and the public key goes along as
    `smith-release-key.asc`; then `SHA256SUMS` over everything and
    `SHA256SUMS.asc`. Only tag releases get the key: branch dry runs stay
    unsigned, and a release refuses to go out unsigned once
    `packaging/smith.asc` is committed. Ubuntu's rpm
    wants `/usr/bin/gpg2`, so `__gpg` points at `gpg`. The key's own home,
    as for wyrmyon, is the maintainer's `~/.config/smith`: a `gnupg/`
    keyring and `release-signing.{fingerprint,passphrase,public.asc,
    secret.asc,revoke.asc}`, the last to publish if the key ever leaks.
  - **verify-linux** (x86_64, arm64): `SHA256SUMS`, the signatures when
    there are some (`gpg --verify`, `rpm -K` on Fedora, `pacman-key
    --verify`), the `.deb` on Debian 12, the `.rpm` on Fedora (`rpm -V`),
    the Arch package (`pacman -Qkk`), and `install.sh` against the files as
    a `file://` release. **verify-macos** (both): `install.sh` the same
    way, then verify the Developer ID signature and online ticket on releases.
    **verify-windows** (x64, arm64): `install.ps1`
    against the files, and the MSI installed, its version and `PATH` entry
    checked, and uninstalled. Both
    install the x64 build: Zig 0.16.0's optimized aarch64 Windows builds
    crash (`0xC0000005`), so arm64 Windows runs x64 under emulation.
  - **release**: notes from `CHANGELOG.md`; a GitHub draft with every file
    (`--verify-tag`, replacing a draft a failed run left), then published,
    as latest only when no published release has a higher version. A
    dispatch requires the workflow ref and input to name the same release tag.
    A branch dry run checks out the commit that started
    it in every job, so a push during the run cannot mix two versions. Nothing is published on Forgejo
    ([decision](decisions.md#releases-on-github-only-2026-10-16)).
  `actions/checkout` is pinned to a commit that GitHub and Forgejo's action
  mirrors share.
- **Windows installer**: `install.ps1` (PowerShell, https only) installs
  `SMITH_VERSION` or the latest release's zip, checked against its
  `SHA256SUMS`, into the MSI's directory and the user `PATH`;
  `SMITH_INSTALL_DIR`, and `SMITH_INSTALL_URL` for the release checks: a
  local directory, where `install.sh` takes a `file://` URL.
- **Installer**: `install.sh` (POSIX sh, curl or wget, https only) installs
  the latest release, or `--version`, for the machine's OS and architecture
  from GitHub, checked against the release's
  `SHA256SUMS` (corruption, not tampering: both come from the same place).
  It runs from `main` on its last line, so a cut download runs nothing, and
  stages the binary under a random name before renaming it into place.
  `--dev` builds master's tip from its source tarball (trusted to TLS) with
  Zig from `PATH`, mise, or a ziglang.org download checked against checksums
  pinned in the script. A Zig bump updates `zig_version` and those
  checksums (from ziglang.org's `download/index.json`); the gate catches a
  stale `zig_version`, not stale checksums. `mise-tasks/installer-check`
  runs the script offline against a `file://` fixture release
  (`SMITH_INSTALL_URL`): an install, the up-to-date path, a checksum
  mismatch, a missing release, no `HOME`, a truncated script.

## Sources

- `.mise.toml`
- `install.sh`, `install.ps1`, `mise-tasks/installer-check`
- `packaging/windows/smith.wxs`
- `build.zig`, `build.zig.zon`
- `src/main.zig`
- `mise-tasks/release`
- `.github/workflows/ci.yml`, `.github/workflows/release.yml`
- `mise-tasks/dist`
- `mise-tasks/coverage`
- `mise-tasks/aur`, `mise-tasks/arch`, `mise-tasks/packaging-check`, `packaging/`
