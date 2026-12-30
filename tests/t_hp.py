"""Honeypot mode: a trap network that captures probes and reaches nothing else.

Two cards: eth0 is the management LAN (br-lan, real SSH), eth1 is the trap
(br-trap, 10.66.6.1). The box boots in router mode, then is switched to
MODE=honeypot the same way an admin would over SSH.
"""
import os, re, subprocess
import common
from common import *

PROBE = r"""
import socket, sys, time
ip, port, payload = sys.argv[1], int(sys.argv[2]), sys.argv[3]
s = socket.socket(); s.settimeout(6)
try:
    s.connect((ip, port))
except Exception as e:
    print("CONNFAIL", e); sys.exit(0)
data = b""
try:
    time.sleep(0.4)
    if payload:
        s.sendall(payload.encode())
    s.settimeout(3)
    while len(data) < 8192:
        try:
            b = s.recv(1024)
        except socket.timeout:
            break
        if not b:
            break
        data += b
except Exception:
    pass
print("OK", repr(data))
"""


def sh(cmd, ns=None, timeout=40):
    if ns:
        cmd = ["ip", "netns", "exec", ns] + (cmd if isinstance(cmd, list) else ["sh", "-c", cmd])
    p = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, timeout=timeout)
    return p.returncode, (p.stdout + p.stderr).decode("latin1")


def openp(ns, ip, port):
    return sh("nc -z -w 3 %s %d" % (ip, port), ns)[0] == 0


def probe(ns, ip, port, payload=""):
    return sh(["ip", "netns", "exec", ns, "python3", "/w/probe.py", ip, str(port), payload])[1]


def body():
    open("/w/probe.py", "w").write(PROBE)
    for ns, tap in (("mgmt", "tap-m"), ("trap", "tap-t")):
        for c in ("ip netns add " + ns, "ip tuntap add %s mode tap" % tap, "ip link set %s up" % tap):
            sh(c)
    vm = VM(KERNEL, DISK, blank_flash(),
            nics=["tap,ifname=tap-m,script=no,downscript=no,mac=52:54:00:00:00:01",
                  "tap,ifname=tap-t,script=no,downscript=no,mac=52:54:00:00:00:02"])
    vm.expect("LINUX started", 30)
    for ns, tap in (("mgmt", "tap-m"), ("trap", "tap-t")):
        sh("ip link set %s netns %s" % (tap, ns))
        sh("ip link set lo up; ip link set %s up" % tap, ns)
    sh("ip addr add 192.168.1.10/24 dev tap-m", "mgmt")        # static admin host
    open("/w/dh.sh", "w").write('#!/bin/sh\n[ "$1" = bound ] || exit 0\nip addr add $ip/${mask:-24} dev $interface\n'
                                '[ -n "$router" ] && ip route add default via $router\necho "ip=$ip router=$router dns=$dns"\n')
    os.chmod("/w/dh.sh", 0o755)

    vm.login()
    vm.run("sed -i 's/^MODE=router/MODE=honeypot/' /tmp/cfg/router.conf; apply; sleep 4", 60)

    # --- the trap works ---
    rc, o = sh("busybox udhcpc -n -q -t 8 -T 2 -i tap-t -s /w/dh.sh", "trap")
    ok("trap hands the attacker an address", "ip=10.66.6." in o and "router=10.66.6.1" in o, o)
    o = sh("dig +time=4 +tries=2 +short anything.example.test @10.66.6.1", "trap")[1]
    ok("trap DNS sinkholes every name to itself", o.strip() == "10.66.6.1", o)

    decoy = {p: openp("trap", "10.66.6.1", p) for p in (21, 23, 80, 2222, 2323, 8080)}
    ok("every decoy port answers on the trap", all(decoy.values()), decoy)
    ok("a non-decoy port stays closed", not openp("trap", "10.66.6.1", 3389))
    ok("real SSH (22) is NOT exposed on the trap", not openp("trap", "10.66.6.1", 22))

    # --- it captures what the attacker sends ---
    banner = probe("trap", "10.66.6.1", 23, "root\r\nhunter2secret\r\n")
    ok("telnet trap shows a login prompt then closes", "login:" in banner and "incorrect" in banner.lower(), banner)
    probe("trap", "10.66.6.1", 80, "GET /admin HTTP/1.0\r\nHost: evil.test\r\n\r\n")
    log = vm.run("cat /tmp/honeypot/events.log")[1]
    ok("telnet credentials captured", 'dport=23' in log and "root" in log and "hunter2secret" in log, log)
    ok("the captured source address is recorded", re.search(r"src=10\.66\.6\.\d+:", log), log)
    ok("HTTP request captured on port 80", 'dport=80' in log and "GET /admin" in log, log)
    stats = vm.run("hp stats")[1]
    ok("hp stats breaks hits down by decoy port", re.search(r"\b23\b", stats) and re.search(r"\b80\b", stats), stats)

    # --- the fake SSH is bait on 2222, distinct from the real service ---
    fake = probe("trap", "10.66.6.1", 2222)
    ok("the SSH decoy (2222) is a fake banner", "OpenSSH_5.1" in fake, fake)

    # --- isolation: the trap reaches nothing but the honeypot ---
    ok("router never forwards packets", vm.run("cat /proc/sys/net/ipv4/ip_forward")[1].strip() == "0")
    ok("router has no default route", "0.0.0.0" not in vm.run("route -n | awk '$1==\"0.0.0.0\"{print}'")[1])
    ok("trap cannot reach the management SSH", not openp("trap", "192.168.1.1", 22))
    ok("trap cannot reach the management DNS/DHCP service address", not openp("trap", "192.168.1.1", 53))
    ok("trap cannot reach the admin host behind the router", not openp("trap", "192.168.1.10", 22) and
       sh("ping -c1 -W2 192.168.1.10", "trap")[0] != 0)

    # --- management side still works and is separate ---
    ok("management SSH is open on the LAN", openp("mgmt", "192.168.1.1", 22))
    real = probe("mgmt", "192.168.1.1", 22)
    ok("management port 22 is the real Dropbear", "dropbear" in real.lower() or "SSH-2.0" in real and "OpenSSH_5.1" not in real, real)
    ok("the trap listener is not exposed on management", not openp("mgmt", "192.168.1.1", 23))

    _, free = vm.run("free | sed -n 1,2p; dmesg | grep -iE 'oops|killed|out of memory'")
    ok("no crashes or memory kills", not re.search(r"(?i)oops|killed", free), free)
    print("      " + free.strip().replace("\n", "\n      "))
    if common.fails:
        print(vm.run("logread | tail -30; echo ---; cat /tmp/dnsmasq.conf; echo ---; cat /tmp/inittab")[1])
    vm.stop()


main(body)
