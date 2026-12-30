#!/bin/bash
# Runs inside the build container: the same patched 2.4 kernel, configured for
# QEMU's "Malta" board so the finished root filesystem can be booted.
set -euo pipefail
T=mipsel-openwrt-linux-uclibc- STAGING_DIR=/build/openwrt/staging_dir
export STAGING_DIR; export PATH=/build/openwrt/staging_dir/toolchain-mipsel_gcc-3.4.6_uClibc-0.9.30.1/usr/bin:$PATH
S=$(ls -d /build/openwrt/build_dir/linux-brcm-2.4/linux-2.4.37.*) M=/build/testkernel
MK="make ARCH=mips CROSS_COMPILE=$T"
rm -rf $M; cp -a $S $M; cd $M
$MK mrproper >/dev/null 2>&1 || true
# The Broadcom patches break Malta's serial console; it also gets the router's flash partitions: test tree only.
python - <<'P'
import re
p='include/asm-mips/serial.h'; s=open(p).read(); i=s.index('#define SERIAL_PORT_DFNS'); h,t=s[:i],s[i:]
t=re.sub(r'\n\s*STD_SERIAL_PORT_DEFNS[ \t]*\\','',t,1)
t=re.sub(r'(#define SERIAL_PORT_DFNS\s*\\\n)',r'\1	STD_SERIAL_PORT_DEFNS \\\n',t,1)
open(p,'w').write(h+t)
p='drivers/char/serial.c'; s=open(p).read()
assert 'if (state->iomem_base == NULL) {' in s
open(p,'w').write(s.replace('if (state->iomem_base == NULL) {','if (0) {'))
# QEMU's flash is one 32-bit chip.
p='drivers/mtd/chips/gen_probe.c'; s=open(p).read()
open(p,'w').write('#define SOMEONE_ACTUALLY_MAKES_THESE\n'+s)
# ... whose buffered writes this old driver cannot use.
p='drivers/mtd/chips/cfi_cmdset_0001.c'; s=open(p).read(); assert 'FORCE_WORD_WRITE' in s
open(p,'w').write('#define FORCE_WORD_WRITE 1\n'+s)
p='drivers/mtd/maps/physmap.c'; s=open(p).read()
i=s.index('/* Put your own partition definitions here */'); j=s.index('};',i)
s=s[:i]+"""{ name: "rest", size: 0x3d0000, offset: 0 },
	{ name: "rootfs_data", size: 0x20000, offset: 0x3d0000 },
	{ name: "nvram", size: 0x10000, offset: 0x3f0000 },
"""+s[j:]
open(p,'w').write(s)
P
cp arch/mips/defconfig-malta .config
opt() { sed -i "/^CONFIG_$1=/d;/^# CONFIG_$1 is not set/d" .config; [ $2 = n ] && echo "# CONFIG_$1 is not set" >> .config || echo "CONFIG_$1=$2" >> .config; }
for y in CPU_LITTLE_ENDIAN EXPERIMENTAL HOTPLUG PACKET NETFILTER BRIDGE VLAN_8021Q TMPFS SQUASHFS SERIAL SERIAL_CONSOLE \
	NET_ETHERNET ISA NET_ISA NE2000 IDE BLK_DEV_IDE BLK_DEV_IDEDISK BLK_DEV_IDEPCI IDEPCI_SHARE_IRQ BLK_DEV_PIIX PIIX_TUNING \
	IP_ADVANCED_ROUTER IP_MULTIPLE_TABLES SYN_COOKIES DEVFS_FS DEVFS_MOUNT PROC_FS UNIX98_PTYS CROSSCOMPILE \
	MTD MTD_PARTITIONS MTD_BLOCK MTD_CFI MTD_GEN_PROBE MTD_CFI_INTELEXT MTD_PHYSMAP \
	$(sed -n 's/^CONFIG_\(IP_NF_.*\)=y/\1/p' /src/kernel.config); do opt $y y; done
opt MTD_PHYSMAP_START 1e000000; opt MTD_PHYSMAP_LEN 400000; opt MTD_PHYSMAP_BUSWIDTH 4
for n in CPU_BIG_ENDIAN MODVERSIONS SCSI NFS_FS ROOT_NFS IP_PNP SOUND USB DEBUG_INFO KMOD PCNET32 EXT2_FS EXT3_FS MTD_CMDLINE_PARTS MINI_FO JFFS2_FS; do opt $n n; done
yes "" | $MK oldconfig >/dev/null 2>&1 || true
$MK dep >/dev/null 2>&1 || true
$MK -j${JOBS:-4} vmlinux
