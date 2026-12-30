# Custom firmware for the Linksys WRT54G v8 (BCM5354, 2 MB flash, 8 MB RAM)

**Status:** the image builds, fits and passes a QEMU userland test.
**It has never been booted on a router.** Kernel, switch, Wi-Fi and RAM
headroom are unverified. Have a 3.3 V serial adapter ready before the first flash.

## Read first: the stock router does not have CFE

A factory v8 runs **VxWorks**. Its web page accepts only VxWorks images and
rejects both files built here. You must install CFE first, using DD-WRT's
"VxWorks killer" (step 2 below). That step rewrites the bootloader, so a power
cut during it can leave a router that only JTAG can recover.

## Technical decisions

| Item | Choice | Why |
|---|---|---|
| Base | OpenWrt Backfire 10.03.1, target `brcm-2.4` (commit `0dd72649`) | Newest OpenWrt line with a 2.4 kernel target for BCM47xx/53xx; builds from source |
| Kernel | 2.4.37.9, gcc 3.4.6, uClibc 0.9.30.1 | Much smaller in flash and RAM than 2.6 |
| Wi-Fi | Proprietary `wl` 4.150.10.5.3, with `nas` for WPA/WPA2 | `b43` needs a 2.6 kernel and has weak support for this radio. Cost: a closed binary that will never be updated |
| Switch | `kmod-switch` (`/proc/switch`) | `swconfig` does not apply to this target; `robocfg` is not needed |
| Login | Telnet until a root password is set, then Dropbear SSH 0.53.1 | |
| Config storage | RAM overlay only; NVRAM persists | See below |

Alternatives rejected: **DD-WRT micro** is what people normally run on this
router, but it is not practical to rebuild from source. OpenWrt's **2.6
`brcm47xx`** target is too large for 2 MB / 8 MB (a judgement, not measured here).
If you just want a working router, flash DD-WRT micro and stop.

### Flash budget

| Region | Size |
|---|---|
| CFE bootloader | 262,144 (assumed, see below) |
| NVRAM | 65,536 |
| Partition ceiling for the image | 1,769,472 |
| Enforced limit (size of DD-WRT v24-SP1 `micro_generic` for v8) | **1,757,184** |
| This image | **1,703,936** (53,248 free) |

The 256 KiB CFE size is consistent with the DD-WRT image but I did not read it
from a device. Check `/proc/mtd` on first boot.

### No writable flash filesystem

Stock OpenWrt appends about 196 KiB of JFFS2 markers for a writable overlay.
JFFS2 needs five free 64 KiB blocks and there are not that many, so this build
drops the markers and always runs a RAM overlay. **Anything you change with
`uci` or `vi` is lost at reboot.** To keep settings, put the files in
`files/etc/config/` (for example `wireless`, `network`, `firewall`) and rebuild.
If you supply your own `network` file, also delete the VLAN loop in
`files/etc/uci-defaults/99-wrt54g-v8`. Do not run `firstboot` or `sysupgrade`.

## Build

In WSL (tested on Ubuntu 24.04 with Docker):

```bash
cd /path/to/wrt54g-v8
./setup_wsl_env.sh     # container, source, mirrors (safe to re-run)
./build.sh             # first run also builds the toolchain
./smoke_test.sh        # runs the image's MIPS binaries under QEMU
```

The build happens in `~/wrt54g-build` on the Linux filesystem. Images land in
`~/wrt54g-build/out`, and a copy of one build is in `out/` next to this file.
The environment and source are pinned; the images are not bit-for-bit identical
between runs.

Set a login at build time (otherwise telnet is open to the LAN with no password):

```bash
ROOT_PASSWORD_HASH="$(openssl passwd -1)" ./build.sh      # SSH with password
SSH_KEY=~/.ssh/id_rsa.pub ./build.sh                      # RSA key only
```

## Which file to flash

| File | Use |
|---|---|
| `wrt54gv8-openwrt.trx` | **CFE TFTP.** Same raw TRX format as DD-WRT's v8 image |
| `wrt54gv8-openwrt-W54G.bin` | Same data with a Linksys `W54G` header. I could not confirm which header ID this CFE expects, so use it only if the `.trx` is refused |

## Flashing checklist

### 0. Before touching the router
- [ ] The label says **WRT54G, version 8.0 or 8.2**. Stop on any other version.
- [ ] `sha256sum -c SHA256SUMS` passes.
- [ ] Download from `https://download1.dd-wrt.com/dd-wrtv2/downloads/others/tornado/Gv8/`
      and check with `md5sum`:
      - `vxworkskillerGv8-v3.bin` `5e0e3f3edf7e23734da0bee83cfec3a3`
      - `vxworksrevert-Gv8-v3.bin` `5d41fc499096f07e4a7b0981f084b09d`
      - `WRT54Gv8_v8.00.0_fw.bin` (stock) `66aac54f324c32af216d9dbe1a9e1b0e`
- [ ] Also download DD-WRT's `dd-wrt.v24_micro_generic.bin` as a known-good image, from
      `https://download1.dd-wrt.com/dd-wrtv2/downloads/v24-sp1/Consumer/Linksys/WRT54G_v8/`
- [ ] PC on a cable to **LAN port 1**, static `192.168.1.10/24`, Wi-Fi off.
- [ ] TFTP client ready (Windows: enable the "TFTP Client" optional feature).
- [ ] Serial adapter wired and showing output (see below).

### 1. Reset the stock firmware
- [ ] Restore factory defaults from its web page.

### 2. Install CFE (once)
- [ ] Upload `vxworkskillerGv8-v3.bin` on the stock firmware-upgrade page.
      If a "Management Mode" page appears, close the browser and retry.
- [ ] Wait at least 2 minutes. Do not cut power early.
- [ ] `ping 192.168.1.1` answers.

### 3. Prove the recovery path (recommended)
- [ ] TFTP `dd-wrt.v24_micro_generic.bin` as in step 4 and confirm it boots.
      If it does not, the problem is the bootloader or your setup, not this build.

### 4. Flash over TFTP
```
ping -t 192.168.1.1                                     # CFE answers with TTL=100
tftp -i 192.168.1.1 PUT wrt54gv8-openwrt.trx            # Windows
tftp 192.168.1.1   # then: binary, rexmt 1, timeout 60, put wrt54gv8-openwrt.trx   (Linux)
```
- [ ] Unplug the router, start the `put`, plug it in. Retry if it times out.
      CFE listens for only a few seconds. With serial, the sure way is step 6.
- [ ] Wait 3 minutes. Do not cut power.

### 5. Verify on the router (`telnet 192.168.1.1`, or SSH)
- [ ] `cat /proc/mtd`: `cfe` is `00040000` and `nvram` is the last block.
- [ ] `free`: note how much is left. **This is the biggest open risk.**
- [ ] `dmesg`: no oops or out-of-memory messages; `wl` loaded.
- [ ] `nvram get boot_wait` prints `on`.
- [ ] `cat /proc/switch/eth0/vlan/*/ports`, then check that each LAN port passes
      traffic and the WAN port gets a DHCP lease.
- [ ] Enable Wi-Fi (off by default):
      ```
      uci set wireless.wl0.disabled=0
      uci set wireless.@wifi-iface[0].encryption=psk2
      uci set wireless.@wifi-iface[0].key='choose-a-long-passphrase'
      uci commit wireless; wifi
      ```
- [ ] Reboot once and confirm it comes back.

Modern OpenSSH needs the old algorithms switched on:
```
ssh -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa \
    -o KexAlgorithms=+diffie-hellman-group14-sha1,diffie-hellman-group1-sha1 root@192.168.1.1
```
Host keys are regenerated at every boot, so the client will warn about a changed key.

### 6. Recovery

**Serial console** (3.3 V TTL, 115200 8N1, never an RS-232 port). On v8.0,
header `JP1`, five pads:

| Pad | 1 | 2 | 3 | 4 | 5 |
|---|---|---|---|---|---|
| Signal | 3.3 V | TX | RX | not used | GND |

Connect adapter RX to pad 2, adapter TX to pad 3, and GND to pad 5. **Leave pad 1
unconnected.** The pinout is from a community wiki; confirm GND and 3.3 V with a
meter first. It may differ on v8.2.

1. Power on while pressing Ctrl-C repeatedly until the `CFE>` prompt appears.
2. `nvram erase` (only if settings look corrupted)
3. `flash -noheader : flash1.trx` (CFE now waits for a TFTP upload)
4. From the PC: `tftp -i 192.168.1.1 PUT wrt54gv8-openwrt.trx` (or the DD-WRT image)
5. Wait 5 minutes, then power-cycle.

**Without serial:** repeat step 4. This relies on CFE being intact and
`boot_wait=on` in NVRAM. This image sets it only after it has booted once, so
step 3 (boot DD-WRT first) and a serial adapter are your real safety net.

**JTAG** (12-pin header) is the last resort if CFE itself is damaged.

**Back to Linksys firmware** (from DD-WRT's web page): flash
`vxworksrevert-Gv8-v3.bin`, power-cycle, then upload `WRT54Gv8_v8.00.0_fw.bin`.

## Security

This is software from 2011 (kernel 2.4, dnsmasq 2.55, Dropbear 0.53.1) with
known, unfixed vulnerabilities. Use it as a lab or isolated device, not as the
router facing the internet.

## Files

| File | Purpose |
|---|---|
| `setup_wsl_env.sh` | Build container, pinned source, mirrors, checksum-verified tarball fix |
| `build.sh` | Configure, download, compile, check, export |
| `diffconfig` | Package and BusyBox selection |
| `check_image.py` | TRX/CRC/header checks and the size limit; fails the build |
| `smoke_test.sh` | QEMU userland and boot-hook test |
| `files/` | Overlay: first-boot settings and the no-JFFS2 overrides |

## Sources

- [DeviWiki: WRT54G v8.0](https://deviwiki.com/wiki/Linksys_WRT54G_v8.0): hardware, serial pinout, flashing and recovery steps
- [DD-WRT Gv8 downloads](https://download1.dd-wrt.com/dd-wrtv2/downloads/others/tornado/Gv8/): killer, revert and stock images
- [OpenWrt source archive](https://git.openwrt.org/openwrt/svn-archive/openwrt.git): partition map and image rules
