#!/usr/bin/env bash
# Build the hardened WRT54G v8 image.
#
#   SSH_KEY=~/.ssh/key.pub ./build.sh
#
# SSH_KEY (ssh-ed25519 public key) is required: the router has no password
# login, no telnet and no web page, so the key is the only way in over the
# network.  Optional: BUILD_ROOT, JOBS, MAX_TRX_BYTES.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-hardened}"
IMAGE=wrt54g-builder:precise
OUT="$BUILD_ROOT/out"
JOBS="${JOBS:-$(nproc)}"

die() { echo "ERROR: $*" >&2; exit 1; }
case "$BUILD_ROOT" in /mnt/*) die "BUILD_ROOT must be on the Linux filesystem" ;; esac
[ -f "$BUILD_ROOT/openwrt/Makefile" ] || die "no source tree; run ./setup_wsl_env.sh first"
[ -n "${SSH_KEY:-}" ] || die "set SSH_KEY to an ssh-ed25519 public key file; without it nobody could log in"
[ "$(grep -c '^ssh-ed25519 ' "$SSH_KEY")" = 1 ] || die "SSH_KEY must hold one ssh-ed25519 public key"

DOCKER=(docker)
docker info >/dev/null 2>&1 || DOCKER=(sudo docker)
"${DOCKER[@]}" image inspect "$IMAGE" >/dev/null 2>&1 || die "container image missing; run ./setup_wsl_env.sh"

step() { # <log name> <script> <args...>
  local log="$OUT/$1.log"; shift
  "${DOCKER[@]}" run --rm -e JOBS="$JOBS" -v "$BUILD_ROOT:/build" -v "$HERE:/src:ro" "$IMAGE" \
    bash /src/container/"$@" > "$log" 2>&1 || { tail -n 40 "$log" >&2; die "$* failed; see $log"; }
}
both() { local a b r=0; "$1" & a=$!; "$2" & b=$!; wait $a || r=1; wait $b || r=1; [ $r = 0 ] || exit 1; }

tr -d '\r' < "$HERE/openwrt.config" > "$BUILD_ROOT/openwrt/.config"
[ "$(id -u)" -ne 0 ] || chown 1000:1000 "$BUILD_ROOT/openwrt/.config"

echo ">>> Toolchain (first run takes a few minutes)"
step toolchain platform.sh toolchain
echo ">>> Kernel, drivers and programs"
kernel() { step kernel platform.sh kernel; step iptables userland.sh iptables; }
programs() { for p in brctl hpd dropbear dnsmasq busybox; do step $p userland.sh $p; done; }
JOBS=$(( (JOBS + 1) / 2 )) both kernel programs

echo ">>> Image"
# Host key and boot-time random seed: made once, kept in keys/, so the
# router's fingerprint stays the same from build to build.
K="$BUILD_ROOT/keys"
umask 077; mkdir -p "$K"
if [ ! -s "$K/host_key" ]; then
  openssl genpkey -algorithm ed25519 -outform DER -out "$K/host.der"
  python3 -I - "$K/host.der" "$K" <<'EOF'
import base64, struct, subprocess, sys
der, out = sys.argv[1:]
pub = subprocess.run(["openssl", "pkey", "-inform", "DER", "-in", der, "-pubout", "-outform", "DER"],
                     capture_output=True, check=True).stdout[-32:]
seed = open(der, "rb").read()[-32:]
s = lambda b: struct.pack(">I", len(b)) + b
open(out + "/host_key", "wb").write(s(b"ssh-ed25519") + s(seed + pub))
open(out + "/host_key.pub", "w").write("ssh-ed25519 %s wrt54g\n" % base64.b64encode(s(b"ssh-ed25519") + s(pub)).decode())
EOF
  rm -f "$K/host.der"
fi
O="$BUILD_ROOT/overlay"
rm -rf "$O"; cp -r "$HERE/rootfs" "$O"
find "$O" -type f -exec sed -i 's/\r$//' {} +
find "$O" -type d -exec chmod 755 {} +
find "$O" -type f -exec chmod 644 {} +
chmod 755 "$O"/sbin/* "$O/etc/preinit" "$O/usr/share/udhcpc/default.script"
mkdir -p "$O/etc/cfg/ssh"
tr -d '\r' < "$SSH_KEY" > "$O/etc/cfg/ssh/authorized_keys"
cp "$K/host_key" "$O/etc/cfg/ssh/host_key"
head -c 64 /dev/urandom > "$O/etc/cfg/seed"
chmod -R go= "$O/etc/cfg"
[ "$(id -u)" -ne 0 ] || chown -R 1000:1000 "$O"
step image image.sh
tail -n 1 "$OUT/image.log"

# Never leave an earlier good image lying around next to a failed check.
rm -f "$OUT"/*.trx "$OUT"/*.bin "$OUT"/SHA256SUMS
python3 -I "$HERE/check_image.py" "$BUILD_ROOT/image/firmware.trx" "$BUILD_ROOT/image/firmware-W54G.bin"
cp "$BUILD_ROOT/image/firmware.trx" "$OUT/wrt54gv8-hardened.trx"
cp "$BUILD_ROOT/image/firmware-W54G.bin" "$OUT/wrt54gv8-hardened-W54G.bin"
(cd "$OUT" && sha256sum wrt54gv8-hardened.trx wrt54gv8-hardened-W54G.bin > SHA256SUMS)
cp "$K/host_key.pub" "$OUT/"
echo ">>> Images in $OUT; router host key: $(ssh-keygen -lf "$K/host_key.pub" 2>/dev/null || cat "$K/host_key.pub")"
