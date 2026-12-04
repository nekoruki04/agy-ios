#!/usr/bin/env bash
# Build jailbreak .deb packages from the TrollStore-signed app (groundwork, untested on device).
#   rootless (Dopamine 2/3, palera1n rootless): arch iphoneos-arm64,  files under /var/jb/Applications
#   roothide (roothide Bootstrap / Dopamine-roothide): arch iphoneos-arm64e, jbroot-relative /Applications
# Layout follows Swipterm's internal/cmd/ci/package.go (GPLv3).
# Usage: packaging/make-deb.sh <AGY-jailbreak-app.tar.gz> <version> <outdir>   (needs dpkg-deb)
set -euo pipefail

APP_TGZ=$1
VERSION=$2
OUT=$(mkdir -p "$3" && cd "$3" && pwd)
PKG=io.github.nekoruki04.agy

build() {
  local arch=$1 prefix=$2 stage
  stage=$(mktemp -d)
  mkdir -p "$stage$prefix/Applications" "$stage/DEBIAN"
  tar -xzf "$APP_TGZ" -C "$stage$prefix/Applications"
  local size
  size=$(du -sk "$stage$prefix" | cut -f1)
  cat > "$stage/DEBIAN/control" <<CONTROL
Package: $PKG
Name: Antigravity
Version: $VERSION
Architecture: $arch
Maintainer: nekoruki04
Author: nekoruki04
Section: Development
Depends: firmware (>= 15.0)
Installed-Size: $size
Homepage: https://github.com/nekoruki04/agy-ios
Description: Unofficial launcher for the Antigravity CLI hub in an on-device Linux VM (SwiptermKit). Not affiliated with Google.
CONTROL
  local app="$prefix/Applications/AGY.app" uicache="$prefix/usr/bin/uicache"
  cat > "$stage/DEBIAN/postinst" <<POSTINST
#!/bin/sh
if [ "\${1:-}" = configure ]; then
    if command -v uicache >/dev/null 2>&1; then uicache -p $app
    elif [ -x $uicache ]; then $uicache -p $app; fi
fi
exit 0
POSTINST
  cat > "$stage/DEBIAN/prerm" <<PRERM
#!/bin/sh
if [ "\${1:-}" = remove ] || [ "\${1:-}" = deconfigure ]; then
    if command -v uicache >/dev/null 2>&1; then uicache -u $app
    elif [ -x $uicache ]; then $uicache -u $app; fi
fi
exit 0
PRERM
  chmod 0755 "$stage/DEBIAN/postinst" "$stage/DEBIAN/prerm"
  dpkg-deb -Zgzip --root-owner-group -b "$stage" "$OUT/${PKG}_${VERSION}_${arch}.deb"
  rm -rf "$stage"
}

build iphoneos-arm64 /var/jb
build iphoneos-arm64e ""
ls -lh "$OUT"
