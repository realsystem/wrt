# Hardened firmware for the Linksys WRT54G v8 (BCM5354, 2 MB flash, 8 MB RAM)

No web page, no telnet, no passwords: SSH with one Ed25519 key is the only
remote access. The first, plain OpenWrt version is kept in `baseline/`.

**Status:** boots and passes every test on an emulated board with 8 MB of RAM
and the same patched Linux 2.4 kernel source. **It has never run on a real
router.** The Broadcom parts (Wi-Fi, switch, Ethernet, LEDs, buttons, watchdog)
cannot be emulated and are untested. Have a 3.3 V serial adapter ready.

**The stock router has no CFE bootloader.** Step 2 below installs one. A power
cut during that step can leave a router that only JTAG can recover.

## What is in it

| Part | Version | Notes |
|---|---|---|
| Kernel | Linux 2.4.37.9 | plus the 2.4.37.11 fixes that touch code used here; firewall built in; unused parts removed |
| SSH | Dropbear 2026.95 | Ed25519 only; ML-KEM-768 + X25519 (post-quantum) or X25519; ChaCha20-Poly1305 or AES-256 |
| DNS and DHCP | dnsmasq 2.93 | runs as `nobody`; blocks DNS rebinding |
| Tools | BusyBox 1.38.0 | patched for Linux 2.4; telnet and web server are not compiled in |
| Firewall | iptables 1.4.6 | default drop, loaded in one step; if loading fails, only LAN SSH stays open |
| C library | uClibc 0.9.30.1 | resolver fixes for CVE-2016-2224, CVE-2016-2225 and CVE-2022-30295 |
| Wi-Fi | Broadcom `wl` 4.150.10.5.3 and `nas` | **closed binaries, cannot be updated**; loaded only when Wi-Fi is on |

Hardware features now used: the watchdog (resets a hung kernel after 10 s), the
spare flash blocks (saved settings, two copies), the reset button, the front
button (optional), and the LEDs.

## What cannot be fixed

- **No WPA3 and no protected management frames.** The closed Wi-Fi driver lacks
  them, so WPA2-AES is the limit. Deauthentication attacks work, and driver
  flaws such as FragAttacks must be assumed present.
- **Linux 2.4 gets no more fixes.** Do not use this as the router facing the
  internet. Good uses: an isolated guest or lab network, or `MODE=ap` on its own
  VLAN behind a maintained firewall.
- No IPv6. 802.11g speeds only.

## Build

```bash
cd /path/to/wrt54g-v8
./setup_wsl_env.sh                              # containers, pinned sources (safe to re-run)
SSH_KEY=~/.ssh/your_key.pub ./build.sh          # ssh-ed25519 public key, required
SSH_KEY=~/.ssh/your_key.pub ./tests/run.sh      # needs the private key next to it
```

The build lives in `~/wrt54g-hardened`; images land in its `out/` directory.
The router's SSH host key is made once in `~/wrt54g-hardened/keys` and is inside
the image, so **do not share the image files**.

`build.sh` fails if the image leaves no flash block for saved settings (limit
1,703,936 bytes; the partition ends at 1,769,472).

| File | Use |
|---|---|
| `wrt54gv8-hardened.trx` | **CFE TFTP** |
| `wrt54gv8-hardened-W54G.bin` | Same data with a Linksys header; only if the `.trx` is refused |

## Using it

```
ssh -i ~/.ssh/wrt54g_ed25519 root@192.168.1.1
vi /tmp/cfg/router.conf     # all settings, with comments
apply                       # use them now
cfg save                    # keep them across reboots
status                      # overview
```

Until you run `cfg save`, a power cycle undoes a bad change.

| Setting | Meaning |
|---|---|
| `MODE=router` / `ap` / `honeypot` | NAT router; access point with all ports bridged; or isolated research trap (below) |
| `WIFI=1`, `WIFI_SSID`, `WIFI_KEY` | Wi-Fi is off by default. WPA2-AES only, key of 12 characters or more |
| `WIFI_SECURITY=eap` | WPA2-Enterprise with your RADIUS server |
| `WIFI_ZONE=guest` / `lan` | Guests reach only the internet (default), or Wi-Fi joins the LAN |
| `PORT_FORWARDS`, `WAN_PING`, `DNS_SERVERS`, `NTP_SERVER` | See the comments in the file |

- SSH is reachable from the LAN bridge only. With `WIFI_ZONE=lan`, or in `ap`
  mode, that includes Wi-Fi clients and, in `ap` mode, the WAN port.
- If this router sits behind another one, private addresses in DNS answers are
  blocked. Allow a domain with `rebind-domain-ok=/your.domain/` in
  `/tmp/cfg/dnsmasq.extra`.
- Guests cannot reach any private address upstream, so a guest network cannot
  use a server on your main LAN.
- **Forgot the settings?** Press reset during the 3 seconds after the power LED
  starts blinking to boot once with the built-in settings, or hold it for 5
  seconds while running to erase the saved ones.

## Honeypot mode (research, isolated)

`MODE=honeypot` turns the box into a deliberately weak, **air-gapped** trap for
studying what attackers do on a network **you own and control**. It records who
connects and what they send; it grants no access, runs no input, and has no
route to your management LAN or the internet. Only connections an attacker
makes to the trap are logged — no third party's traffic is intercepted. It is
for an isolated lab or research network, not for luring the public.

- **Two separated sides.** The four switch LAN ports are the **management** side
  (`br-lan`, where real SSH lives). The **WAN jack**, and optionally an open
  Wi-Fi SSID (`HP_WIFI=1`), are the **trap** (`br-trap`, default `10.66.6.1`).
- **Isolation is enforced two ways:** the firewall never forwards a packet
  (`ip_forward=0`, no NAT, no default route), and the listener binds only to the
  trap address. An attacker on the trap can reach neither your admin host nor
  the internet. Real SSH (port 22) is never exposed on the trap.
- **What it fakes:** the trap hands out a DHCP lease, resolves every name to
  itself, and answers decoy ports (`HP_PORTS`, default telnet 23/2323, ftp 21,
  http 80/8080, a fake SSH on 2222) with convincing banners and login prompts.
  Up to 1 KB of what each client sends — the usernames and passwords they try,
  the HTTP requests they make — is logged.
- **Read the capture** from the management side over SSH:
  ```
  hp              # summary: ports, sources, last events
  hp log [N]      # last N events
  hp stats        # counts by decoy port and by source
  hp watch        # follow live
  hp clear        # erase
  ```
  The log lives in RAM (`/tmp/honeypot/`), capped at `HP_MAXLOG` bytes with one
  backup, so it survives neither a reboot nor power loss — pull it over SSH to
  keep it.

Set it up (then `cfg save`):
```
MODE=honeypot
HP_WIFI=1                 # optional: also expose an open "Free WiFi" SSID
HP_WIFI_SSID="Free WiFi"
```
Plug your admin PC into a LAN port; attach the trap network (and nothing you
care about) to the WAN jack. The open Wi-Fi trap is **untested on hardware** —
the emulator has no radio — so verify the wired trap first.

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
tftp -i 192.168.1.1 PUT wrt54gv8-hardened.trx            # Windows
tftp 192.168.1.1   # then: binary, rexmt 1, timeout 60, put wrt54gv8-hardened.trx   (Linux)
```
- [ ] Unplug the router, start the `put`, plug it in. Retry if it times out.
      CFE listens for only a few seconds. With serial, the sure way is step 6.
- [ ] Wait 3 minutes. Do not cut power.

### 5. Verify on the router (SSH, or serial if SSH fails)
- [ ] The host key matches `host_key.pub` from the build.
- [ ] `cat /proc/mtd`: `cfe` is `00040000`, `rootfs_data` is `00040000`, `nvram` is last.
- [ ] `status`, then `dmesg`: no oops or out-of-memory messages.
- [ ] Each LAN port gets an address; the WAN port gets a lease.
- [ ] `cfg save`, `cfg status`, reboot, `cfg status` again.
- [ ] `nvram get boot_wait` prints `on`.
- [ ] The boot log says "No saved settings" or "Loaded settings", not "Using
      built-in settings". If it does without a button press, the reset button's
      wiring differs from what the driver assumes.
- [ ] Turn Wi-Fi on, connect a client, then check `free`. **RAM with the Wi-Fi
      driver loaded is the biggest open question.**

To update later, repeat step 4. Saved settings are not in the part of flash
that the image occupies, so they should survive.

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
4. From the PC: `tftp -i 192.168.1.1 PUT wrt54gv8-hardened.trx` (or the DD-WRT image)
5. Wait 5 minutes, then power-cycle.

**Without serial:** repeat step 4. This relies on CFE being intact and
`boot_wait=on` in NVRAM. This image switches it on at its first boot, so
step 3 (boot DD-WRT first) and a serial adapter are your real safety net.

**JTAG** (12-pin header) is the last resort if CFE itself is damaged.

**Back to Linksys firmware** (from DD-WRT's web page): flash
`vxworksrevert-Gv8-v3.bin`, power-cycle, then upload `WRT54Gv8_v8.00.0_fw.bin`.

## Files

| Path | Purpose |
|---|---|
| `setup_wsl_env.sh`, `build.sh`, `container/` | Environment, build steps, image assembly |
| `openwrt.config`, `kernel.config`, `busybox.config` | What gets compiled |
| `patches/`, `src/` | Fixes for the kernel, C library and BusyBox; SSH options; the bridge tool and the honeypot listener (`hpd.c`) |
| `rootfs/` | Boot script, settings, firewall, Wi-Fi, honeypot (`sbin/hp`) and settings-storage scripts |
| `check_image.py` | Format and size checks; fails the build |
| `tests/` | Image checks, boot test, network test, honeypot test |
| `baseline/` | The first version, unchanged |

## Sources

- [DeviWiki: WRT54G v8.0](https://deviwiki.com/wiki/Linksys_WRT54G_v8.0): hardware, serial pinout, flashing and recovery steps
- [DD-WRT Gv8 downloads](https://download1.dd-wrt.com/dd-wrtv2/downloads/others/tornado/Gv8/): killer, revert and stock images
- [OpenWrt source archive](https://git.openwrt.org/openwrt/svn-archive/openwrt.git): partition map and image rules
