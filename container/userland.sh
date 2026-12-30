#!/bin/bash
# Runs inside the build container: compiles one userland program.
#   userland.sh busybox|dropbear|dnsmasq|iptables|brctl
set -euo pipefail
T=mipsel-openwrt-linux-uclibc
export STAGING_DIR=/build/openwrt/staging_dir
export PATH=$STAGING_DIR/toolchain-mipsel_gcc-3.4.6_uClibc-0.9.30.1/usr/bin:$PATH
CF="-Os -pipe -mips32 -mtune=mips32 -funit-at-a-time -fhonour-copts -msoft-float"
CFS="$CF -ffunction-sections -fdata-sections -std=gnu99"
J=${JOBS:-4} W=/build/userland OUT=/build/stage
mkdir -p $W $OUT

unpack() { rm -rf "$W/$1"; mkdir -p $W; tar xf "/build/dl/$2" -C $W; cd "$W/$1"; }
finish() { cp "$1" "$OUT/$2.tmp"; $T-strip "$OUT/$2.tmp"; mv "$OUT/$2.tmp" "$OUT/$2"; }

case "$1" in
busybox)
	unpack busybox-1.38.0 busybox-1.38.0.tar.bz2
	patch -p1 < /src/patches/busybox-linux-2.4.patch
	make allnoconfig >/dev/null 2>&1
	want=$(sed 's/#.*//' /src/busybox.config)
	for s in $want; do
		sed -i "/^CONFIG_$s=/d; /^# CONFIG_$s is not set/d" .config
		echo "CONFIG_$s=y" >> .config
	done
	yes "" | make oldconfig >/dev/null 2>&1 || true
	for s in $want; do grep -qx "CONFIG_$s=y" .config || { echo "BusyBox dropped option $s"; exit 1; }; done
	sed -i 's/^CONFIG_FEATURE_IPC_SYSLOG_BUFFER_SIZE=.*/CONFIG_FEATURE_IPC_SYSLOG_BUFFER_SIZE=16/' .config
	make -j$J ARCH=mips CROSS_COMPILE=$T- EXTRA_CFLAGS="$CF -std=gnu99" SKIP_STRIP=y busybox busybox.links
	finish busybox_unstripped busybox
	cp busybox.links $OUT/busybox.links ;;
dropbear)
	unpack dropbear-2026.95 dropbear-2026.95.tar.bz2
	cp /src/src/dropbear-localoptions.h localoptions.h
	./configure --host=$T --disable-zlib --disable-pam --disable-shadow --disable-lastlog \
		--disable-utmp --disable-utmpx --disable-wtmp --disable-wtmpx --disable-loginfunc \
		--disable-pututline --disable-pututxline --enable-bundled-libtom --disable-harden \
		CC=$T-gcc CFLAGS="$CFS" LDFLAGS="-Wl,--gc-sections -Wl,--as-needed"
	make -j$J PROGRAMS=dropbear
	finish dropbear dropbear ;;
dnsmasq)
	unpack dnsmasq-2.93 dnsmasq-2.93.tar.gz
	make -j$J CC=$T-gcc CFLAGS="$CFS -DIFA_F_TEMPORARY=IFA_F_SECONDARY" LDFLAGS="-Wl,--gc-sections -Wl,--as-needed" \
		COPTS="-DNO_TFTP -DNO_DHCP6 -DNO_SCRIPT -DNO_AUTH -DNO_DUMPFILE -DNO_LOOP -DNO_INOTIFY -DNO_IPSET -DNO_ID"
	finish src/dnsmasq dnsmasq ;;
brctl)
	$T-gcc $CFS -Wl,--as-needed -o $W/brctl /src/src/brctl.c
	finish $W/brctl brctl ;;
hpd)
	$T-gcc $CFS -Wl,--gc-sections -Wl,--as-needed -o $W/hpd /src/src/hpd.c
	finish $W/hpd hpd ;;
iptables)
	unpack iptables-1.4.6 iptables-1.4.6.tar.bz2
	for p in /build/openwrt/package/iptables/patches/*.patch; do patch -s -p1 < $p; done
	# Static, with only the matches and targets sbin/fw uses.
	cd extensions
	for f in libxt_*.c libipt_*.c libip6t_*.c; do
		case $f in
			libxt_standard.c|libxt_tcp.c|libxt_udp.c|libxt_state.c|libxt_limit.c|libxt_TCPMSS.c|\
			libipt_icmp.c|libipt_REJECT.c|libipt_MASQUERADE.c|libipt_DNAT.c|libipt_SNAT.c) ;;
			*) rm $f ;;
		esac
	done
	cd ..
	K=$(ls -d /build/openwrt/build_dir/linux-brcm-2.4/linux-2.4.37.*)
	./configure --host=$T --enable-static --disable-shared --disable-ipv6 --disable-devel \
		--with-kernel=$K CC=$T-gcc CFLAGS="$CFS" LDFLAGS="-Wl,--gc-sections -Wl,--as-needed"
	make -j$J V=1
	finish iptables-multi iptables-multi ;;
esac
