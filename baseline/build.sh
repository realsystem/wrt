#!/usr/bin/env bash
# Build the WRT54G v8 image inside the container made by setup_wsl_env.sh.
#
#   ./build.sh                 incremental build
#   ./build.sh clean           'make clean' first (keeps toolchain and downloads)
#
# Optional environment:
#   SSH_KEY=path.pub           RSA public key baked in for root (Dropbear 0.53
#                              has no ed25519/ecdsa support)
#   ROOT_PASSWORD_HASH='$1$..' output of: openssl passwd -1
#   MAX_TRX_BYTES=n            override the size limit (hard ceiling 1769472)
set -euo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-build}"
IMAGE=wrt54g-builder:precise
SRC="$BUILD_ROOT/openwrt"
OUT="$BUILD_ROOT/out"
JOBS="${JOBS:-$(nproc)}"

die() { echo "ERROR: $*" >&2; exit 1; }

case "$BUILD_ROOT" in /mnt/*) die "BUILD_ROOT must be on the Linux filesystem" ;; esac
[ -f "$SRC/Makefile" ] || die "no source tree; run ./setup_wsl_env.sh first"

DOCKER=(docker)
docker info >/dev/null 2>&1 || DOCKER=(sudo docker)
"${DOCKER[@]}" image inspect "$IMAGE" >/dev/null 2>&1 || die "container image missing; run ./setup_wsl_env.sh"

# Assemble the rootfs overlay from scratch so removed files do not linger.
rm -rf "$SRC/files"
cp -r "$HERE/files" "$SRC/files"
find "$SRC/files" -type f -exec sed -i 's/\r$//' {} +
chmod 755 "$SRC/files/etc/uci-defaults/"* "$SRC/files/etc/init.d/"*

if [ -n "${SSH_KEY:-}" ]; then
  grep -q '^ssh-rsa ' "$SSH_KEY" || die "SSH_KEY must be an ssh-rsa public key"
  mkdir -p "$SRC/files/etc/dropbear"
  install -m 600 "$SSH_KEY" "$SRC/files/etc/dropbear/authorized_keys"
fi
# This release keeps passwordless telnet open until root has a password, even
# with a key installed. "*" closes telnet while matching no password.
[ -z "${SSH_KEY:-}" ] || ROOT_PASSWORD_HASH="${ROOT_PASSWORD_HASH:-*}"
if [ -n "${ROOT_PASSWORD_HASH:-}" ]; then
  sed "s|^root:[^:]*:|root:$ROOT_PASSWORD_HASH:|" \
    "$SRC/package/base-files/files/etc/passwd" > "$SRC/files/etc/passwd"
fi

tr -d '\r' < "$HERE/diffconfig" > "$SRC/.config"
[ "$(id -u)" -ne 0 ] || chown -R 1000:1000 "$SRC/files" "$SRC/.config"

in_container() {
  "${DOCKER[@]}" run --rm -v "$BUILD_ROOT:/build" -w /build/openwrt "$IMAGE" bash -euc "$1"
}

echo ">>> Configuring"
in_container 'make defconfig >/dev/null'

# defconfig silently drops unknown or unsatisfiable symbols: verify both ways.
while IFS= read -r line; do
  case "$line" in
    CONFIG_PACKAGE_*=y|CONFIG_TARGET_*=y)
      grep -qxF "$line" "$SRC/.config" || die "defconfig dropped: $line" ;;
    "# CONFIG_"*" is not set")
      sym=${line#\# }; sym=${sym% is not set}
      ! grep -q "^$sym=[ym]" "$SRC/.config" || die "defconfig re-enabled: $sym" ;;
  esac
done < <(tr -d '\r' < "$HERE/diffconfig")

[ "${1:-}" != clean ] || in_container 'make clean'

echo ">>> Downloading sources"
in_container 'make download -j4 >/build/out/download.log 2>&1' \
  || die "download failed; see $OUT/download.log (drop tarballs into $BUILD_ROOT/dl by hand)"

echo ">>> Compiling (first run builds the toolchain; log: $OUT/build.log)"
if ! in_container "make -j$JOBS V=99 >/build/out/build.log 2>&1"; then
  echo ">>> Parallel build failed, retrying serially"
  in_container 'make -j1 V=99 >/build/out/build.log 2>&1' \
    || { tail -n 60 "$OUT/build.log"; die "build failed; see $OUT/build.log"; }
fi

BIN="$SRC/bin/brcm-2.4"
TRX="$BIN/openwrt-brcm-2.4-squashfs.trx"
LINBIN="$BIN/openwrt-wrt54g-squashfs.bin"
[ -f "$TRX" ] && [ -f "$LINBIN" ] || { ls -l "$BIN" >&2 || true; die "expected images not produced"; }

# Never leave an earlier good image lying around next to a failed check.
rm -f "$OUT"/*.trx "$OUT"/*.bin "$OUT"/SHA256SUMS
python3 -I "$HERE/check_image.py" "$TRX" "$LINBIN"

cp "$TRX" "$OUT/wrt54gv8-openwrt.trx"
cp "$LINBIN" "$OUT/wrt54gv8-openwrt-W54G.bin"
(cd "$OUT" && sha256sum wrt54gv8-openwrt.trx wrt54gv8-openwrt-W54G.bin > SHA256SUMS)
echo ">>> Images in $OUT"
