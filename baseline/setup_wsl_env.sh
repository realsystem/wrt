#!/usr/bin/env bash
# Idempotent setup: Docker build container (Ubuntu 12.04) + pinned OpenWrt
# Backfire 10.03.1 source tree on the native WSL filesystem.
set -euo pipefail

# Windows entries in PATH contain spaces and parentheses; drop them all.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-build}"
IMAGE=wrt54g-builder:precise
SRC_URL=https://git.openwrt.org/openwrt/svn-archive/openwrt.git
SRC_COMMIT=0dd726490db916e150c0957f40b6457be867a4ec   # branch backfire_10.03.1

die() { echo "ERROR: $*" >&2; exit 1; }

mkdir -p "$BUILD_ROOT"
BUILD_ROOT="$(cd "$BUILD_ROOT" && pwd -P)"
case "$BUILD_ROOT" in
  /mnt/*) die "BUILD_ROOT=$BUILD_ROOT is on a Windows drive (case-insensitive, slow). Use a path under \$HOME." ;;
  *" "*)  die "BUILD_ROOT must not contain spaces" ;;
esac

SUDO=""
[ "$(id -u)" -eq 0 ] || SUDO=sudo

need=()
command -v git >/dev/null    || need+=(git)
command -v curl >/dev/null   || need+=(curl ca-certificates)
command -v docker >/dev/null || need+=(docker.io)
if [ ${#need[@]} -gt 0 ]; then
  $SUDO apt-get update
  $SUDO apt-get install -y "${need[@]}"
fi

DOCKER=(docker)
if ! docker info >/dev/null 2>&1; then
  $SUDO service docker start >/dev/null 2>&1 || true
  sleep 3
  if ! docker info >/dev/null 2>&1; then
    $SUDO docker info >/dev/null 2>&1 || die "Docker daemon is not reachable"
    DOCKER=($SUDO docker)
  fi
fi

# The build user inside the container must not be root.
BUID=$(id -u); BGID=$(id -g)
[ "$BUID" -ne 0 ] || { BUID=1000; BGID=1000; }

echo ">>> Building container image $IMAGE (uid $BUID)"
"${DOCKER[@]}" build -t "$IMAGE" --build-arg BUID="$BUID" --build-arg BGID="$BGID" - <<'EOF'
FROM ubuntu:12.04
# Host glibc must be older than 2.16, or m4 1.4.15 and friends fail to build.
RUN sed -i -E 's#http://(archive|security)\.ubuntu\.com#http://old-releases.ubuntu.com#g' /etc/apt/sources.list
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y \
    build-essential libncurses5-dev gawk flex bison git-core wget curl unzip \
    python zlib1g-dev libssl-dev subversion gettext file ca-certificates \
    autoconf automake libtool pkg-config quilt rsync xsltproc
# Expired root that OpenSSL 1.0.1 still trips over (Let's Encrypt chains).
RUN sed -i 's|^mozilla/DST_Root_CA_X3.crt|!&|' /etc/ca-certificates.conf && update-ca-certificates
ARG BUID=1000
ARG BGID=1000
RUN groupadd -o -g $BGID builder && useradd -o -m -u $BUID -g $BGID builder
USER builder
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
EOF

SRC="$BUILD_ROOT/openwrt"
if [ ! -d "$SRC/.git" ]; then
  echo ">>> Cloning OpenWrt into $SRC"
  git clone --no-checkout "$SRC_URL" "$SRC"
fi
git config --global --get-all safe.directory | grep -qxF "$SRC" || git config --global --add safe.directory "$SRC"
if [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" != "$SRC_COMMIT" ] || [ ! -f "$SRC/Makefile" ]; then
  git -C "$SRC" checkout -f --detach "$SRC_COMMIT"
fi

# Persistent download cache, shared across clean rebuilds.
mkdir -p "$BUILD_ROOT/dl" "$BUILD_ROOT/out"
[ -e "$SRC/dl" ] || ln -s ../dl "$SRC/dl"

# downloads.openwrt.org / mirror2 are dead or unreliable: replace with mirrors
# that serve the old tarballs, ending with the Wayback Machine.
PL="$SRC/scripts/download.pl"
if ! grep -q 'sources.openwrt.org' "$PL"; then
  sed -i \
    -e 's|http://downloads.openwrt.org/sources|https://sources.openwrt.org|g' \
    -e 's|http://mirror2.openwrt.org/sources|https://web.archive.org/web/2015id_/http://downloads.openwrt.org/sources|g' \
    "$PL"
fi
grep -q 'sources.openwrt.org' "$PL" || die "could not patch mirrors into $PL (layout changed?)"

# Upstream appends ~196 KiB of JFFS2 markers after the squashfs to set up a
# writable overlay. That needs 5 free 64 KiB blocks, which 2 MB flash cannot
# spare, so pad to the erase block only. Ending exactly on that boundary also
# stops the kernel from rewriting the TRX header in flash on first boot.
MK="$SRC/target/linux/brcm-2.4/image/Makefile"
sed -i '/^define trxalign\/squashfs/,/^endef/ s| -A \$(KDIR)/fs_mark||' "$MK"
! grep -q -- '-A $(KDIR)/fs_mark' "$MK" || die "could not remove the JFFS2 padding from $MK"

# Tarballs whose upstream URL is dead or now serves different bytes. Each is
# fetched here and accepted only if it matches the MD5 pinned by OpenWrt.
prefetch() { # <file> <md5> <url>
  local dst="$BUILD_ROOT/dl/$1"
  [ -f "$dst" ] && [ "$(md5sum < "$dst" | cut -d' ' -f1)" = "$2" ] && return 0
  echo ">>> Fetching $1"
  curl -fsSL --retry 3 -m 600 -o "$dst.part" "$3" || die "download failed: $3"
  [ "$(md5sum < "$dst.part" | cut -d' ' -f1)" = "$2" ] || die "checksum mismatch: $3"
  mv "$dst.part" "$dst"
}
# GNU re-rolled 2.19.1 as "2.19.1a"; sourceware keeps the original.
prefetch binutils-2.19.1.tar.bz2 09a8c5821a2dfdbb20665bc0bd680791 \
  https://sourceware.org/pub/binutils/releases/binutils-2.19.1.tar.bz2

if [ "$(id -u)" -eq 0 ]; then
  chown -R "$BUID:$BGID" "$BUILD_ROOT"
fi

echo ">>> Environment ready in $BUILD_ROOT. Next: ./build.sh"
