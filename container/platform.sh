#!/bin/bash
# Runs inside the build container: OpenWrt parts.
#   platform.sh toolchain   host tools, cross compiler, C library
#   platform.sh kernel      kernel, drivers, nvram, wlc, nas
set -euo pipefail
cd /build/openwrt
J=${JOBS:-4}
run() { make -j$J V=99 "$@" || { echo ">>> parallel build failed, retrying serially"; make -j1 V=99 "$@"; }; }
# Rebuild a component when the patches that feed it change.
fresh() { # <stamp> <make target> <files...>
	local s=/build/.$1.sum t=$2; shift 2
	local now=$(cat "$@" | md5sum)
	[ "$(cat $s 2>/dev/null)" = "$now" ] || { make $t/clean V=99 || true; REMEMBER="echo '$now' > $s"; }
}
REMEMBER=:
case "$1" in
toolchain)
	make defconfig
	make tools/download toolchain/download target/download
	run tools/install
	# A changed C library needs a new compiler too: start the cross part over.
	now=$(cat toolchain/uClibc/patches-0.9.30.1/* | md5sum)
	[ "$(cat /build/.toolchain.sum 2>/dev/null)" = "$now" ] || {
		rm -rf build_dir/toolchain-* build_dir/target-* build_dir/linux-* staging_dir/toolchain-* staging_dir/target-*
		REMEMBER="echo '$now' > /build/.toolchain.sum"
	}
	run toolchain/install ;;
kernel)
	fresh kernel target/linux target/linux/brcm-2.4/config-default target/linux/*-2.4/patches/*
	run target/compile
	# "compile" stops at the modules; link the kernel itself here.
	(	export STAGING_DIR=$PWD/staging_dir
		export PATH=$(ls -d $STAGING_DIR/toolchain-*)/usr/bin:$PATH
		make -j$J -C build_dir/linux-brcm-2.4/linux-2.4.37.* ARCH=mips CROSS_COMPILE=mipsel-openwrt-linux-uclibc- vmlinux )
	# One at a time: they share the installed-files area.
	for p in switch broadcom-diag nvram broadcom-wl; do run package/$p/compile; done ;;
esac
eval "$REMEMBER"
