"""Boot with 8 MB of RAM; settings in flash; daemons; no open services."""
import re, struct
from common import *


def boot(flash):
    vm = VM(KERNEL, DISK, flash, nics=["user,restrict=on", "user,net=10.77.0.0/24,restrict=on"])
    vm.login()
    return vm


def body():
    f = blank_flash()
    # NVRAM as on a converted board: recovery window off, Broadcom's default Wi-Fi address.
    var = b"et0macaddr=00:1C:10:AA:BB:FE\0il0macaddr=00:90:4c:5f:00:2a\0boot_wait=off\0\0\0"
    d = bytearray(open(f, "rb").read())
    d[0x3F8000:0x3F8000 + 20 + len(var)] = b"FLSH" + struct.pack("<IIII", 20 + len(var), 0x0100, 0, 0) + var
    open(f, "wb").write(d)
    vm = boot(f)
    log = vm.log
    ok("first boot finds no saved settings", "No saved settings" in log, log)
    # The router's own drivers cannot load on the emulated board.
    bad = [l for l in log.splitlines() if re.search(r"(?i)not found|syntax|bad number|can't|usage:|invalid|SIOC|failed", l) and "Broadcom" not in l and "PCI" not in l and "PIIX" not in l]
    ok("no script errors during boot", not bad, bad)
    _, ps = vm.run("sleep 8; ps")
    for d in ("dropbear", "syslogd", "dnsmasq", "udhcpc"):
        ok("%s running" % d, d in ps, ps)
    _, ns = vm.run("netstat -ln")
    ports = sorted(set(re.findall(r"(tcp|udp)\s+\d+\s+\d+\s+\S+:(\d+)", ns)))
    ok("only SSH, DNS and DHCP listen", set(ports) <= {("tcp", "22"), ("tcp", "53"), ("udp", "53"), ("udp", "67"), ("udp", "68")}, ns)
    print("      listening:", ports)
    _, free = vm.run("free")
    print("      " + free.replace("\n", "\n      ").rstrip())
    avail = sum(int(x) for x in re.findall(r"Mem:\s+\d+\s+\d+\s+(\d+)\s+\d+\s+(\d+)", free)[0])
    ok("at least 1 MB of RAM free or reclaimable", avail > 1000, free)
    _, u = vm.run("ps | grep '[d]nsmasq'")
    ok("dnsmasq dropped root", "nobody" in u, u)
    _, o = vm.run("nvram get il0macaddr")
    ok("unique Wi-Fi address derived from the Ethernet one", "00:1C:10:AA:BB:00" in o, o)
    rc, o = vm.run("cd /tmp; dd if=/dev/urandom bs=16 count=1 2>/dev/null | md5sum; date; uptime; status")
    ok("status command", rc == 0 and "br-lan 192.168.1.1" in o, o)

    # init restarts daemons
    _, old = vm.run("pidof dropbear dnsmasq")
    vm.run("kill -9 $(pidof dropbear dnsmasq); sleep 4")
    _, new = vm.run("pidof dropbear dnsmasq")
    ok("killed daemons come back", len(new.split()) >= 2 and not set(new.split()) & set(old.split()), (old, new))

    # firewall
    _, r = vm.run("iptables -S 2>/dev/null || iptables -L -n -v")
    ok("firewall default is drop", r.count("DROP") >= 2 and "MASQUERADE" in vm.run("iptables -t nat -L -n")[1], r)

    rc, o = vm.run("cp /tmp/cfg/router.conf /tmp/rc; sed -i 's/^PORT_FORWARDS=.*/PORT_FORWARDS=tcp:bad:x:y/' /tmp/cfg/router.conf; fw open; r=$?; iptables -L -n; cat /proc/sys/net/ipv4/ip_forward; (exit $r)")
    ok("bad firewall rules fail closed, LAN SSH stays", rc != 0 and "policy DROP" in o and "dpt:22" in o and "dpt:53" not in o and "\n0\n" in o, o)
    ok("firewall recovers once the setting is fixed", vm.run("mv /tmp/rc /tmp/cfg/router.conf; fw open")[0] == 0)

    # settings survive a reboot
    vm.run("sed -i 's/^HOSTNAME=.*/HOSTNAME=saved1/' /tmp/cfg/router.conf")
    rc, o = vm.run("cfg save")
    ok("save settings", rc == 0 and "Saved settings #1" in o, o)
    vm.run("sed -i 's/^HOSTNAME=.*/HOSTNAME=saved2/' /tmp/cfg/router.conf")
    rc, o = vm.run("cfg save; cfg status")
    ok("second save goes to the other slot", "Saved settings #2" in o and "slot 0" in o and "slot 1" in o, o)
    rc, o = vm.run("echo 'broken(' >> /tmp/cfg/router.conf; cfg save")
    ok("a config with a syntax error is refused", rc != 0, o)
    vm.send("reboot\n")
    vm.wait_exit()
    ok("reboot works", True)
    d = open(f, "rb").read()[0x3F0000:]
    ok("CFE recovery window switched on in NVRAM", b"boot_wait=on\0" in d, d[0x8000:0x8100])

    vm = boot(f)
    ok("settings load at boot", "Loaded settings #2" in vm.log and "saved2\n" in vm.run("sleep 3; hostname")[1], vm.log)
    vm.stop()

    # damage the newest copy: the older one must be used
    d = bytearray(open(f, "rb").read())
    base = 0x3D0000
    slot = 0 if b"WRTCFG1 2 " in d[base:base + 64] else 1
    d[base + slot * 65536 + 300] ^= 0x55
    open(f, "wb").write(d)
    vm = boot(f)
    ok("a damaged copy falls back to the previous one", "Loaded settings #1" in vm.log and "saved1\n" in vm.run("sleep 3; hostname")[1], vm.log)
    rc, o = vm.run("cfg reset")
    ok("factory reset", rc == 0 and "erased" in o, o)
    # button events as the kernel sends them
    vm.run("cfg save >/dev/null; ACTION=released BUTTON=reset SEEN=1 /sbin/hotplug button")
    ok("a short press does not reset", "settings #" in vm.run("cfg status")[1])
    vm.send("ACTION=released BUTTON=reset SEEN=6 /sbin/hotplug button\n")
    vm.wait_exit()
    vm = boot(f)
    ok("holding the button resets to built-in settings", "No saved settings" in vm.log, vm.log)
    vm.stop()


main(body)
