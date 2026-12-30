#!/usr/bin/env bash
# Idempotent setup: build container (Ubuntu 12.04), test container (QEMU),
# pinned OpenWrt 10.03.1 tree (toolchain, kernel, Broadcom drivers) and pinned
# current sources of Dropbear, dnsmasq and BusyBox.
set -euo pipefail

# Windows entries in PATH contain spaces and parentheses; drop them all.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-hardened}"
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
command -v git >/dev/null     || need+=(git)
command -v curl >/dev/null    || need+=(curl ca-certificates)
command -v openssl >/dev/null || need+=(openssl)
command -v docker >/dev/null  || need+=(docker.io)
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

echo ">>> Container image $IMAGE (uid $BUID)"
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

echo ">>> Test container image wrt54g-qemu"
"${DOCKER[@]}" build -t wrt54g-qemu - <<'EOF'
FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    qemu-system-mips qemu-user openssh-client python3 bind9-dnsutils \
    udhcpc tcpdump netcat-openbsd iproute2 dnsmasq-base nmap iputils-ping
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

mkdir -p "$BUILD_ROOT"/{dl,out,stage,userland,keys}
chmod 700 "$BUILD_ROOT/keys"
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

# Fixes for the kernel and the C library, plus the trimmed kernel options.
put() { cmp -s "$1" "$2" || { tr -d '\r' < "$1" > "$2"; }; }
put "$HERE/patches/kernel-2.4.37.11-fixes.patch"   "$SRC/target/linux/generic-2.4/patches/990-2.4.37.11-fixes.patch"
put "$HERE/patches/kernel-watchdog-default.patch"  "$SRC/target/linux/brcm-2.4/patches/990-watchdog-default.patch"
put "$HERE/patches/kernel-conntrack-size.patch"    "$SRC/target/linux/brcm-2.4/patches/991-conntrack-size.patch"
put "$HERE/patches/uclibc-resolver.patch"          "$SRC/toolchain/uClibc/patches-0.9.30.1/990-resolver.patch"
CFG="$SRC/target/linux/brcm-2.4/config-default"
{ git -C "$SRC" show "HEAD:target/linux/brcm-2.4/config-default"; tr -d '\r' < "$HERE/kernel.config" | grep CONFIG_; } > "$BUILD_ROOT/config.new"
cmp -s "$BUILD_ROOT/config.new" "$CFG" || cp "$BUILD_ROOT/config.new" "$CFG"
rm -f "$BUILD_ROOT/config.new"

# Accepted only if the pinned checksum matches.
fetch() { # <file> <md5|sha256> <sum> <url>
  local dst="$BUILD_ROOT/dl/$1"
  [ -f "$dst" ] && [ "$("$2sum" < "$dst" | cut -d' ' -f1)" = "$3" ] && return 0
  echo ">>> Fetching $1"
  curl -fsSL --retry 3 -m 600 -o "$dst.part" "$4" || die "download failed: $4"
  [ "$("$2sum" < "$dst.part" | cut -d' ' -f1)" = "$3" ] || die "checksum mismatch: $4"
  mv "$dst.part" "$dst"
}
# GNU re-rolled 2.19.1 as "2.19.1a"; sourceware keeps the original.
fetch binutils-2.19.1.tar.bz2 md5 09a8c5821a2dfdbb20665bc0bd680791 \
  https://sourceware.org/pub/binutils/releases/binutils-2.19.1.tar.bz2
fetch dropbear-2026.95.tar.bz2 sha256 931b8ed5e8f5493951af656bf0e52164e7cc49a073f8942fabb580472680ad36 \
  https://matt.ucc.asn.au/dropbear/releases/dropbear-2026.95.tar.bz2
fetch dnsmasq-2.93.tar.gz sha256 cc967771abdafeb43d10db18932d6b59fd4bed2c69c22acf8cb96aff6920d55f \
  https://thekelleys.org.uk/dnsmasq/dnsmasq-2.93.tar.gz
fetch busybox-1.38.0.tar.bz2 sha256 34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2 \
  https://busybox.net/downloads/busybox-1.38.0.tar.bz2
IPT=$(sed -n 's/^PKG_MD5SUM:=//p' "$SRC/package/iptables/Makefile")
fetch iptables-1.4.6.tar.bz2 md5 "$IPT" https://www.netfilter.org/projects/iptables/files/iptables-1.4.6.tar.bz2

if [ "$(id -u)" -eq 0 ]; then
  chown -R "$BUID:$BGID" "$BUILD_ROOT"
fi

echo ">>> Environment ready in $BUILD_ROOT. Next: SSH_KEY=... ./build.sh"
