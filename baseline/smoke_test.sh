#!/usr/bin/env bash
# Unpack the rootfs from the finished image and run its MIPS binaries under
# qemu-user. This checks userland only: it cannot boot the kernel, the wl
# driver or the switch.
set -euo pipefail
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-build}"
TRX="$BUILD_ROOT/out/wrt54gv8-openwrt.trx"
[ -f "$TRX" ] || { echo "no image; run ./build.sh first" >&2; exit 1; }
WORK="$BUILD_ROOT/smoke"
rm -rf "$WORK"; mkdir -p "$WORK"

python3 -I - "$TRX" "$WORK/root.squashfs" <<'EOF'
import struct, sys
b = open(sys.argv[1], 'rb').read()
off = struct.unpack('<III', b[16:28])[2]
open(sys.argv[2], 'wb').write(b[off:])
EOF

# unsquashfs with the matching LZMA variant comes from the build tree.
docker run --rm -u 0 -v "$BUILD_ROOT:/build" wrt54g-builder:precise bash -euc '
  U=$(find /build/openwrt/build_dir/host -name unsquashfs-lzma -type f | head -1)
  [ -n "$U" ]
  "$U" -dest /build/smoke/root /build/smoke/root.squashfs >/dev/null || true  # exits 16 on success
  [ -x /build/smoke/root/bin/busybox ]'

docker run --rm -v "$WORK:/w:ro" ubuntu:24.04 bash -c '
  apt-get update -qq && apt-get install -qq -y qemu-user-static >/dev/null
  R=/w/root; rc=0
  q() { qemu-mipsel-static -L $R "$R$1" "${@:2}" 2>&1; }
  t() { # <label> <expected text> <binary> [args]
    local label=$1 want=$2; shift 2
    if q "$@" </dev/null | grep -q -- "$want"; then echo "ok   $label"; else echo "FAIL $label"; q "$@" </dev/null | head -5; rc=1; fi
  }
  t busybox   "BusyBox v"      /bin/busybox
  t dropbear  "Dropbear"       /usr/sbin/dropbear -h
  t dnsmasq   "version 2.55"   /usr/sbin/dnsmasq -v
  t iptables  "iptables v1.4"  /usr/sbin/iptables -V
  t uci       "Usage"          /sbin/uci
  t awk       "^42$"           /bin/busybox awk "BEGIN{print 6*7}"
  for s in etc/uci-defaults/99-wrt54g-v8 etc/init.d/done etc/init.d/netconfig lib/preinit/40_mount_jffs2; do
    if q /bin/busybox ash -n "$R/$s"; then echo "ok   syntax $s"; else echo "FAIL syntax $s"; rc=1; fi
  done
  for f in bin/ash usr/sbin/nas sbin/wlc usr/sbin/nvram sbin/mtd usr/sbin/brctl sbin/udhcpc; do
    if [ -e $R/$f ] || [ -L $R/$f ]; then echo "ok   present $f"; else echo "FAIL missing $f"; rc=1; fi
  done
  # Run the real preinit mount hooks with the hardware calls stubbed. Whether
  # the spare partition reads erased or marked, boot must end on a RAM overlay.
  for magic in ffffffff deadc0de 00000000; do
    cat > /tmp/hooks.sh <<H
. $R/lib/functions/boot.sh
boot_hook_init preinit_mount_root
for f in $R/lib/preinit/*; do case \$f in *mount*|*jffs2*|*check_for_mtd) . \$f ;; esac; done
grep() { return 0; }
find_mtd_part() { echo /dev/null; }
hexdump() { echo $magic; }
mount() { echo "CALL mount \$*"; }
mtd() { echo "CALL mtd \$*"; }
fopivot() { echo "CALL fopivot \$*"; }
ramoverlay() { echo "CALL ramoverlay"; }
boot_run_hook preinit_mount_root
H
    got=$(qemu-mipsel-static -L $R $R/bin/busybox ash /tmp/hooks.sh 2>&1 | grep -v ld.so.cache | grep "CALL\|not found")
    if [ "$got" = "CALL ramoverlay" ]; then echo "ok   RAM overlay (partition reads $magic)"
    else echo "FAIL overlay ($magic): $got"; rc=1; fi
  done
  ls $R/lib/modules/*/ | tr "\n" " "; echo
  ls $R/lib/modules/*/wl.o >/dev/null || rc=1
  exit $rc'
