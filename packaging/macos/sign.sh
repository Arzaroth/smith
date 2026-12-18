#!/usr/bin/env bash
set -euo pipefail

case "${PUBLISH:?}" in
  true)
    : "${SMITH_APPLE_P12:?}" "${SMITH_APPLE_P12_PASSWORD:?}" "${SMITH_APPLE_API_KEY:?}"
    : "${SMITH_APPLE_KEY_ID:?}" "${SMITH_APPLE_ISSUER_ID:?}"
    ;;
  false) ;;
  *) exit 1 ;;
esac

work="$(mktemp -d)"
keychain="$work/signing.keychain-db"
cleanup() {
  if [[ -f "$keychain" ]]; then security delete-keychain "$keychain" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

sign=(--sign - --timestamp=none)
if [[ "$PUBLISH" == true ]]; then
  password="$(openssl rand -hex 32)"
  security create-keychain -p "$password" "$keychain"
  security unlock-keychain -p "$password" "$keychain"
  printf '%s' "$SMITH_APPLE_P12" | base64 -D >"$work/signing.p12"
  security import "$work/signing.p12" -k "$keychain" -P "$SMITH_APPLE_P12_PASSWORD" -T /usr/bin/codesign
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
  identity="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application: / {print $2}')"
  [[ "$identity" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo "Expected one Developer ID Application identity" >&2; exit 1; }
  search=("$keychain")
  while IFS= read -r path; do
    if [[ -n "$path" && "$path" != "$keychain" ]]; then search+=("$path"); fi
  done < <(security list-keychains -d user | sed 's/^[[:space:]]*"//;s/"$//')
  security list-keychains -d user -s "${search[@]}"
  sign=(--sign "$identity" --timestamp)
fi

version="$(sed -n 's/^    \.version = "\([^"]*\)",$/\1/p' build.zig.zon)"
names=("smith-$version-aarch64-macos" "smith-$version-x86_64-macos")
mkdir "$work/stage"
for name in "${names[@]}"; do
  tar -xzf "input/$name.tar.gz" -C "$work/stage"
  binary="$work/stage/$name/smith"
  codesign --force "${sign[@]}" --identifier com.arzaroth.smith --options runtime "$binary"
  codesign --verify --strict -R '=identifier "com.arzaroth.smith"' "$binary"
done
(cd "$work/stage" && zip -q "$work/submit.zip" ./smith-*/smith)

if [[ "$PUBLISH" == true ]]; then
  (umask 077 && printf '%s\n' "$SMITH_APPLE_API_KEY" >"$work/AuthKey.p8")
  auth=(--key "$work/AuthKey.p8" --key-id "$SMITH_APPLE_KEY_ID" --issuer "$SMITH_APPLE_ISSUER_ID")
  status=0
  xcrun notarytool submit "$work/submit.zip" "${auth[@]}" --wait --timeout 30m --output-format json >"$work/result.json" || status=$?
  cat "$work/result.json"
  id="$(jq -er .id "$work/result.json")"
  xcrun notarytool log "$id" "${auth[@]}" | jq '{status, issues}'
  [[ "$status" == 0 ]]
  jq -e '.status == "Accepted"' "$work/result.json" >/dev/null
fi

mkdir dist
for name in "${names[@]}"; do
  COPYFILE_DISABLE=1 tar -czf "dist/$name.tar.gz" -C "$work/stage" "$name"
done
