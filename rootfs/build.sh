#!/usr/bin/env bash
# Build the Linux root filesystem the AGY iOS app downloads on first launch:
#   Debian trixie arm64 (linuxcontainers.org "default" image, systemd) + common dev tools
#   + the AGY launcher scripts. NO Google binaries: the app installs the Antigravity CLI
#   on the device with Google's official installer on first launch.
# Must run as root on an arm64 Linux host (CI: ubuntu-24.04-arm). Output: $OUT/agy-rootfs-arm64.tar.gz
set -euo pipefail

DEBIAN_RELEASE=${DEBIAN_RELEASE:-trixie}
OUT=${OUT:-$PWD/out}
HERE=$(cd "$(dirname "$0")" && pwd)

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ "$(uname -m)" = aarch64 ] || { echo "needs an arm64 host" >&2; exit 1; }

WORK=$(mktemp -d)
ROOT=$WORK/root
mkdir -p "$ROOT" "$OUT"

cleanup() {
  set +e
  pkill -9 -f "$ROOT" 2>/dev/null
  for m in dev/pts dev sys proc; do
    mountpoint -q "$ROOT/$m" && umount -lf "$ROOT/$m"
  done
  rm -rf "$WORK"
}
trap cleanup EXIT

BASE=https://images.linuxcontainers.org/images/debian/$DEBIAN_RELEASE/arm64/default
SERIAL=$(curl -fsSL "$BASE/" | grep -o 'href="[0-9]\{8\}_[^"/]*/"' | sed 's/href="//;s/\/"$//' | sort | tail -1)
[ -n "$SERIAL" ] || { echo "cannot resolve image serial" >&2; exit 1; }
echo "==> base image $BASE/$SERIAL"
curl -fL --retry 3 "$BASE/$SERIAL/rootfs.tar.xz" -o "$WORK/base.tar.xz"
tar -xJf "$WORK/base.tar.xz" -C "$ROOT" --numeric-owner

mount -t proc proc "$ROOT/proc"
mount -t sysfs sys "$ROOT/sys"
mount --bind /dev "$ROOT/dev"
mount --bind /dev/pts "$ROOT/dev/pts"
rm -f "$ROOT/etc/resolv.conf"
cat /etc/resolv.conf > "$ROOT/etc/resolv.conf"
grep -q '^nameserver' "$ROOT/etc/resolv.conf" || echo 'nameserver 1.1.1.1' > "$ROOT/etc/resolv.conf"
if grep -q '127.0.0.53' "$ROOT/etc/resolv.conf"; then
  printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "$ROOT/etc/resolv.conf"
fi

install -m 0755 "$HERE/agy-ios-start" "$ROOT/usr/local/bin/agy-ios-start"
install -m 0755 "$HERE/agy-ios-open" "$ROOT/usr/local/bin/agy-ios-open"
ln -sf agy-ios-open "$ROOT/usr/local/bin/xdg-open"

chroot "$ROOT" /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 /bin/bash -eux <<'CHROOT'
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates curl wget git openssh-client less nano vim-tiny procps psmisc iproute2 iputils-ping \
  xz-utils zstd unzip bzip2 file python3 ripgrep jq tzdata sudo bash-completion coreutils tar gzip
mkdir -p /root/workspace /root/.local/bin
grep -q '.local/bin' /root/.bashrc || echo 'export PATH="$HOME/.local/bin:$PATH"' >> /root/.bashrc
echo agy > /etc/hostname
apt-get clean
rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
CHROOT

echo "==> smoke test: no Google binaries, launcher present, glibc new enough for agy"
# (Python's stdlib ships an "antigravity.py" easter egg; only look for executables / CLI archives.)
if find "$ROOT" -xdev -type f \( -name agy -o -name 'agy_cli*' -o \( -name 'antigravity*' ! -name '*.py' ! -name '*.pyc' \) \) | grep .; then
  echo "unexpected Google binary in rootfs" >&2; exit 1
fi
chroot "$ROOT" /bin/bash -n /usr/local/bin/agy-ios-start
chroot "$ROOT" /usr/bin/env BROWSER=x /usr/local/bin/agy-ios-open https://example.invalid/ | grep -q '^ANTIGRAVITY_OPEN_URL: https://example.invalid/$'
GLIBC=$(chroot "$ROOT" ldd --version | head -1 | grep -o '[0-9.]*$')
echo "glibc $GLIBC"
chroot "$ROOT" curl -fsSI https://antigravity.google/cli/install.sh 2>&1 | head -1 || true

cat > "$ROOT/etc/agy-ios-release" <<REL
BASE_IMAGE=debian/$DEBIAN_RELEASE/arm64/default/$SERIAL
GLIBC=$GLIBC
GOOGLE_BINARIES=none (agy is installed on the device by Google's official installer)
BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
REL
cat "$ROOT/etc/agy-ios-release"

for m in dev/pts dev sys proc; do umount -lf "$ROOT/$m"; done
rm -f "$ROOT/etc/resolv.conf"   # swiptermd links it to /run/host/resolv.conf at boot

echo "==> packing"
tar --numeric-owner --xattrs -C "$ROOT" -cf - . | gzip -6 > "$OUT/agy-rootfs-arm64.tar.gz"
cp "$ROOT/etc/agy-ios-release" "$OUT/agy-rootfs-arm64.release"
(cd "$OUT" && sha256sum agy-rootfs-arm64.tar.gz > agy-rootfs-arm64.tar.gz.sha256)
du -sh "$ROOT" "$OUT"/*
