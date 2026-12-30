#!/bin/bash
# Runs inside the build container: root filesystem and flash images.
set -euo pipefail
B=/build/openwrt H=$B/staging_dir/host/bin W=/build/image
T=mipsel-openwrt-linux-uclibc
export STAGING_DIR=$B/staging_dir
TC=$STAGING_DIR/toolchain-mipsel_gcc-3.4.6_uClibc-0.9.30.1
export PATH=$TC/usr/bin:$PATH
KDIR=$B/build_dir/linux-brcm-2.4
K=$(ls -d $KDIR/linux-2.4.37.*)
S=/build/stage R=$W/root
rm -rf $W; mkdir -p $R/{bin,sbin,usr/bin,usr/sbin,lib/modules,etc,proc,dev,tmp,root}

# Programs
install -m 755 $S/busybox $R/bin/busybox
while read l; do mkdir -p $R$(dirname $l); ln -s /bin/busybox $R$l; done < $S/busybox.links
install -m 755 $S/dropbear $S/dnsmasq $S/brctl $S/hpd $R/usr/sbin/
install -m 755 $S/iptables-multi $R/usr/sbin/iptables
ln -s iptables $R/usr/sbin/iptables-restore; ln -s iptables $R/usr/sbin/iptables-save
WL=$(ls -d $KDIR/broadcom-wl-*)
NV=$(ls -d $B/build_dir/target-*/nvram)
install -m 755 $WL/wlc/wlc $R/sbin/wlc
install -m 755 $WL/nas $R/usr/sbin/nas
install -m 755 $NV/nvram $R/usr/sbin/nvram
cp $NV/libnvram.so.* $R/lib/ 
cp $WL/driver/wl.o $KDIR/broadcom-diag/diag.o $KDIR/kmod-switch/switch-core.o $KDIR/kmod-switch/switch-robo.o $R/lib/modules/
for m in diag switch-core switch-robo wl; do
	$T-strip --strip-unneeded -x -R .comment -R .pdr -R .note -R .mdebug.abi32 $R/lib/modules/$m.o
done
find $R/bin $R/sbin $R/usr $R/lib -maxdepth 2 -type f ! -name '*.o' -exec $T-strip {} + 2>/dev/null || true

# Exactly the shared libraries that are needed.
libs() { find $R -type f ! -name '*.o' -exec $T-readelf -d {} + 2>/dev/null | sed -n 's/.*NEEDED.*\[\(.*\)\]/\1/p' | sort -u; }
while :; do
	new=0
	for l in ld-uClibc.so.0 $(libs); do
		[ -e $R/lib/$l ] && continue
		f=$TC/lib/$l; [ -e $f ] || f=$TC/usr/lib/$l
		[ -e $f ] || { echo "missing library $l"; exit 1; }
		cp -L $f $R/lib/$l; $T-strip $R/lib/$l; new=1
	done
	[ $new = 1 ] || break
done

# Scripts and settings
cp -r /build/overlay/. $R/
ln -s /tmp $R/var
ln -s /tmp/inittab $R/etc/inittab; ln -s /tmp/resolv.conf $R/etc/resolv.conf
ln -s /tmp/hosts $R/etc/hosts; ln -s /proc/mounts $R/etc/mtab

LZ="$H/lzma e -si -so -eos -lc1 -lp2 -pb2"
$T-objcopy -O binary -R .reginfo -R .note -R .comment -R .mdebug -S $K/vmlinux $W/vmlinux
$LZ < $W/vmlinux > $W/vmlinux.lzma
make -C $B/target/linux/brcm-2.4/image/lzma-loader TOPDIR=$B BUILD_DIR=$W TARGET=$W clean install >/dev/null
printf '\0' >> $W/loader.gz
$H/mksquashfs-lzma $R $W/root.squashfs -nopad -noappend -root-owned -le >/dev/null
$H/trx -o $W/firmware.trx -f $W/loader.gz -f $W/vmlinux.lzma -a 1024 -f $W/root.squashfs -a 0x10000
$H/addpattern -4 -p W54G -v v4.71.1 -i $W/firmware.trx -o $W/firmware-W54G.bin
echo "kernel $(stat -c %s $W/vmlinux.lzma)  loader $(stat -c %s $W/loader.gz)  rootfs $(stat -c %s $W/root.squashfs)  trx $(stat -c %s $W/firmware.trx)"
