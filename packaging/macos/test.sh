#!/usr/bin/env bash
set -euo pipefail

root="$PWD"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir bin input tmp
export PATH="$work/bin:$PATH" TMPDIR="$work/tmp"

cat >bin/codesign <<'STUB'
#!/usr/bin/env bash
set -eu
binary="${!#}"
case "$1" in
  --force)
    [[ "$*" == *'--identifier com.arzaroth.smith --options runtime'* ]]
    if [[ "$PUBLISH" == true ]]; then
      [[ "$*" == *'--timestamp '* && "$3" != - ]]
      cmp -s active-keychain first-in-search-list || { echo "no identity found" >&2; exit 1; }
    else
      [[ "$3" == - ]]
    fi
    echo signed >>"$binary"
    ;;
  --verify) grep -qx signed "$binary" ;;
  *) exit 1 ;;
esac
STUB
cat >bin/security <<'STUB'
#!/usr/bin/env bash
set -eu
[[ "$PUBLISH" == true ]]
case "$1" in
  create-keychain)
    touch "${!#}"
    echo "${!#}" >active-keychain
    ;;
  list-keychains)
    if [[ "$#" == 3 ]]; then
      echo '    "/existing keychain"'
    else
      [[ "$4" == -s && "$6" == "/existing keychain" ]]
      echo "$5" >first-in-search-list
    fi
    ;;
  find-identity) printf '1) %040d "Developer ID Application: Example"\n' 1 ;;
  delete-keychain) rm -f first-in-search-list; touch cleaned ;;
esac
STUB
cat >bin/base64 <<'STUB'
#!/usr/bin/env bash
cat
STUB
cat >bin/xcrun <<'STUB'
#!/usr/bin/env bash
set -eu
[[ "$PUBLISH" == true && "$1" == notarytool ]]
case "$2" in
  submit)
    [[ "$(unzip -p "$3" '*/smith' | grep -cx signed)" == 2 ]]
    printf '{"id":"submission","status":"%s"}\n' "$VERDICT"
    ;;
  log) echo '{}' ;;
  *) exit 1 ;;
esac
STUB
chmod +x bin/*
echo '    .version = "1.2.3",' >build.zig.zon
for arch in aarch64 x86_64; do
  name="smith-1.2.3-$arch-macos"
  mkdir "$name"
  echo "$arch" >"$name/smith"
  touch "$name/smith.1"
  tar -czf "input/$name.tar.gz" "$name"
done

sign() {
  bash "$root/packaging/macos/sign.sh" >log 2>&1 || { cat log >&2; return 1; }
}
verify() {
  for arch in aarch64 x86_64; do
    name="smith-1.2.3-$arch-macos"
    [[ "$(tar -xOzf "dist/$name.tar.gz" "$name/smith")" == "$arch"$'\nsigned' ]]
    tar -tzf "dist/$name.tar.gz" "$name/smith.1" >/dev/null
  done
  [[ -z "$(ls -A tmp)" ]]
}

export PUBLISH=false
sign
verify
rm -r dist
export PUBLISH=true SMITH_APPLE_P12="" SMITH_APPLE_P12_PASSWORD=test SMITH_APPLE_API_KEY=test
export SMITH_APPLE_KEY_ID=test SMITH_APPLE_ISSUER_ID=test VERDICT=Accepted
if sign 2>/dev/null; then exit 1; fi
grep -q SMITH_APPLE_P12 log
export SMITH_APPLE_P12=test VERDICT=Invalid
if sign 2>/dev/null; then exit 1; fi
grep -q Invalid log || { cat log >&2; exit 1; }
[[ ! -e dist && -e cleaned && -z "$(ls -A tmp)" ]]
export VERDICT=Accepted
sign
verify
