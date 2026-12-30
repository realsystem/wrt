#!/usr/bin/env bash
# Boot the built image in an emulator and test it. SSH_KEY is the public key
# used for the build; the matching private key must be next to it.
set -euo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_ROOT="${BUILD_ROOT:-$HOME/wrt54g-hardened}"
DOCKER=(docker); docker info >/dev/null 2>&1 || DOCKER=(sudo docker)
stamp=$(cat "$BUILD_ROOT/.kernel.sum" "$HERE/container/testkernel.sh" | md5sum)
if [ "$(cat "$BUILD_ROOT/.testkernel.sum" 2>/dev/null)" != "$stamp" ]; then
  echo ">>> Building the emulator kernel"
  "${DOCKER[@]}" run --rm -e JOBS="$(nproc)" -v "$BUILD_ROOT:/build" -v "$HERE:/src:ro" wrt54g-builder:precise \
    bash /src/container/testkernel.sh > "$BUILD_ROOT/out/testkernel.log" 2>&1 || { grep -nE "rror" "$BUILD_ROOT/out/testkernel.log" | cut -c1-200 | head -20; exit 1; }
  echo "$stamp" > "$BUILD_ROOT/.testkernel.sum"
fi
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
tests="${*:-t_static t_boot t_net t_hp}"
pids=(); r=0
for t in $tests; do
  mkdir -p "$W/$t/www"
  [ -z "${SSH_KEY:-}" ] || install -m 600 "${SSH_KEY%.pub}" "$W/$t/key"
  ssh-keygen -q -t ed25519 -N '' -f "$W/$t/otherkey"
  echo "192.168.1.1 $(cat "$BUILD_ROOT/keys/host_key.pub")" > "$W/$t/known"
  echo HELLO > "$W/$t/www/index.html"; head -c 2000000 /dev/urandom > "$W/$t/www/big"
  "${DOCKER[@]}" run --rm -u 0 -v "$W/$t:/w" -v "$BUILD_ROOT:/build:ro" -v "$HERE:/src:ro" wrt54g-builder:precise bash -c \
    'export STAGING_DIR=/build/openwrt/staging_dir; $STAGING_DIR/toolchain-mipsel_gcc-3.4.6_uClibc-0.9.30.1/usr/bin/mipsel-openwrt-linux-uclibc-gcc -Os -static -s -o /w/ifr /src/tests/ifr.c'
  # No outside network; extra rights only for the virtual networks inside.
  "${DOCKER[@]}" run --rm --network none --cap-add NET_ADMIN --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
    --device /dev/net/tun -e PYTHONDONTWRITEBYTECODE=1 -v "$W/$t:/w" -v "$BUILD_ROOT:/build:ro" -v "$HERE:/src:ro" \
    wrt54g-qemu timeout 280 python3 "/src/tests/$t.py" > "$BUILD_ROOT/out/$t.log" 2>&1 &
  pids+=($!)
done
for p in "${pids[@]}"; do wait "$p" || r=1; done
for t in $tests; do echo "== $t"; cat "$BUILD_ROOT/out/$t.log"; done
[ $r = 0 ] && echo "ALL TESTS PASSED" || echo "TESTS FAILED"
exit $r
