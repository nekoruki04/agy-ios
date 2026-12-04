#!/usr/bin/env bash
# Package an unsigned Xcode archive into:
#   AGY.ipa   – ad-hoc signed, for SideStore / AltStore / Sideloadly (they re-sign with your Apple ID)
#   AGY.tipa  – ad-hoc signed with TrollStore entitlements (no-sandbox, platform-application, …)
#   AGY-jailbreak-app.tar.gz – the TrollStore-signed .app, input for packaging/make-deb.sh
# Runs on macOS (uses /usr/bin/codesign). Usage: scripts/package-ios.sh <xcarchive> <outdir>
set -euo pipefail

ARCHIVE=$1
OUT=$(mkdir -p "$2" && cd "$2" && pwd)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=$(find "$ARCHIVE/Products/Applications" -maxdepth 1 -name '*.app' -print -quit)
[ -n "$APP" ] || { echo "no .app in $ARCHIVE" >&2; exit 1; }
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

sign() {
  local app=$1 entitlements=$2
  if [ -d "$app/Frameworks" ]; then
    find "$app/Frameworks" -maxdepth 1 \( -name '*.dylib' -o -name '*.framework' \) -print0 |
      while IFS= read -r -d '' item; do
        codesign --force --sign - --timestamp=none "$item"
      done
  fi
  codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$app"
  codesign -d --entitlements - "$app" >/dev/null 2>&1 || true
}

pack() {
  local app=$1 dest=$2 dir
  dir=$(mktemp -d)
  mkdir -p "$dir/Payload"
  cp -R "$app" "$dir/Payload/"
  (cd "$dir" && zip -qry "$dest" Payload)
  rm -rf "$dir"
}

mkdir -p "$STAGE/sideload" "$STAGE/jailbreak"
cp -R "$APP" "$STAGE/sideload/AGY.app"
sign "$STAGE/sideload/AGY.app" "$ROOT/App/Entitlements/App.entitlements"
rm -f "$OUT/AGY.ipa"
pack "$STAGE/sideload/AGY.app" "$OUT/AGY.ipa"

cp -R "$APP" "$STAGE/jailbreak/AGY.app"
sign "$STAGE/jailbreak/AGY.app" "$ROOT/App/Entitlements/TrollStore.entitlements"
rm -f "$OUT/AGY.tipa"
pack "$STAGE/jailbreak/AGY.app" "$OUT/AGY.tipa"
tar -C "$STAGE/jailbreak" -czf "$OUT/AGY-jailbreak-app.tar.gz" AGY.app

/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist" > "$OUT/version.txt"
ls -lh "$OUT"
