"""Router between a LAN client, a guest Wi-Fi client and a fake internet."""
import os, re, subprocess
import common
from common import *

KEY = "/w/key"
SSH = ["ssh", "-F", "none", "-i", KEY, "-o", "UserKnownHostsFile=/w/known", "-o", "StrictHostKeyChecking=yes",
       "-o", "BatchMode=yes", "-o", "ConnectTimeout=15"]


def sh(cmd, ns=None, timeout=40, inp=None):
    if ns:
        cmd = ["ip", "netns", "exec", ns] + (cmd if isinstance(cmd, list) else ["sh", "-c", cmd])
    p = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, timeout=timeout, input=inp)
    return p.returncode, (p.stdout + p.stderr).decode("latin1")


def router(cmd, *opts, inp=None, timeout=60):
    return sh(SSH + list(opts) + ["root@192.168.1.1", cmd], "lan", timeout, inp)


def scan(ns, ip, ports):
    out = ""
    for p in ports:
        rc, _ = sh("nc -z -w 2 %s %d" % (ip, p), ns)
        out += "%d:%s " % (p, "open" if rc == 0 else "closed")
    return out


def lease(ns):
    sh("ip addr flush dev tap-%s" % ns, ns)
    return sh("busybox udhcpc -n -q -t 8 -T 2 -i tap-%s -s /w/dh.sh" % ns, ns)


def body():
    for i, ns in enumerate(("lan", "wan", "guest")):
        for c in ("ip netns add " + ns, "ip tuntap add tap-%s mode tap" % ns, "ip link set tap-%s up" % ns):
            rc, o = sh(c)
            assert rc == 0, (c, o)
    vm = VM(KERNEL, DISK, blank_flash(), nics=["tap,ifname=tap-%s,script=no,downscript=no,mac=52:54:00:00:00:0%d" % (n, i)
                                               for i, n in enumerate(("lan", "wan", "guest"), 1)])
    vm.expect('LINUX started', 30)
    # The emulator has opened the taps by now; move the host ends into their own networks.
    for ns in ("lan", "wan", "guest"):
        sh("ip link set tap-%s netns %s" % (ns, ns))
        sh("ip link set lo up; ip link set tap-%s up" % ns, ns)
    open("/w/dh.sh", "w").write('#!/bin/sh\n[ "$1" = bound ] || exit 0\nip addr add $ip/${mask:-24} dev $interface\n'
                                'ip route add default via $router\necho "ip=$ip router=$router dns=$dns" \n')
    os.chmod("/w/dh.sh", 0o755)
    # Fake internet: DHCP server, DNS, a web server; 10.9.9.9 is a private host upstream.
    sh("ip addr add 203.0.113.1/24 dev tap-wan; ip addr add 9.9.9.77/32 dev lo; ip addr add 10.9.9.9/32 dev lo", "wan")
    open("/w/wan.conf", "w").write("no-resolv\nno-hosts\ninterface=tap-wan\nbind-interfaces\ndhcp-range=203.0.113.50,203.0.113.60,1h\n"
                                   "address=/www.example.test/9.9.9.77\naddress=/rebind.example.test/192.168.1.5\ndhcp-leasefile=/w/wl\n")
    subprocess.Popen("ip netns exec wan dnsmasq -k -u root -C /w/wan.conf >/w/wan.log 2>&1", shell=True)
    subprocess.Popen("cd /w/www && ip netns exec wan python3 -m http.server 80 >/w/www.log 2>&1", shell=True)
    subprocess.Popen("cd /w/www && ip netns exec lan python3 -m http.server 8080 >/dev/null 2>&1", shell=True)

    vm.login()
    rc, o = lease("lan")
    ok("LAN client gets an address, router and DNS", "ip=192.168.1.1" in o and "router=192.168.1.1" in o and "dns=192.168.1.1" in o, o)

    rc, o = router("id 2>/dev/null; cat /proc/version; echo SHELL-OK", "-v")
    ok("SSH login with the Ed25519 key", rc == 0 and "SHELL-OK" in o, o)
    ok("post-quantum key exchange (ML-KEM-768 + X25519)", "kex: algorithm: mlkem768x25519-sha256" in o, o)
    ok("ChaCha20-Poly1305 or AES256-CTR", re.search(r"cipher: (chacha20-poly1305|aes256-ctr)", o), o)
    rc, o = sh(SSH + ["-o", "PubkeyAuthentication=no", "-o", "PreferredAuthentications=password", "root@192.168.1.1", "true"], "lan")
    ok("password login is not offered", rc != 0 and "(publickey)" in o, o)
    rc, o = sh(["ssh", "-F", "none", "-i", "/w/otherkey", "-o", "UserKnownHostsFile=/w/known", "-o", "BatchMode=yes", "root@192.168.1.1", "true"], "lan")
    ok("another key is rejected", rc != 0, o)
    o = scan("lan", "192.168.1.1", (22, 23, 53, 80, 443, 8080))
    ok("LAN side: SSH and DNS only (no telnet, no web)", o.split() == ["22:open", "23:closed", "53:open", "80:closed", "443:closed", "8080:closed"], o)

    vm.expect("", 1)
    for _ in range(20):
        _, wan = vm.run("ifconfig eth1 | sed -n 's/.*addr:\\([0-9.]*\\) .*/\\1/p'")
        if wan.startswith("203."):
            break
        time.sleep(1)
    ok("WAN address by DHCP", wan.startswith("203.0.113."), wan)
    wan = wan.strip()
    rc, o = sh("dig +time=4 +tries=2 +short www.example.test @192.168.1.1", "lan")
    ok("DNS through the router", "9.9.9.77" in o, o)
    rc, o = sh("dig +time=4 +tries=1 +short rebind.example.test @192.168.1.1", "lan")
    ok("DNS rebinding answers are dropped", "192.168.1.5" not in o and "no servers" not in o, o)
    rc, o = sh("dig +time=4 +tries=1 +short wrt54g.lan @192.168.1.1", "lan")
    ok("router's own name resolves", o.strip() == "192.168.1.1", o)
    get = "python3 -c \"import urllib.request as u; print(u.urlopen('http://%s/', timeout=8).read())\""
    rc, o = sh(get % "9.9.9.77", "lan")
    ok("LAN reaches the internet through NAT", "HELLO" in o, o)
    ok("NAT hides the LAN address", wan in open("/w/www.log").read(), open("/w/www.log").read())
    blob = sh("python3 -c \"import urllib.request as u,time; t=time.time(); n=len(u.urlopen('http://9.9.9.77/big', timeout=30).read()); print(n, 'bytes', round(n/(time.time()-t)/1e6,1), 'MB/s')\"", "lan")[1]
    ok("2 MB transfer", "2000000" in blob, blob)

    o = scan("wan", wan, (22, 23, 53, 80, 443))
    ok("WAN side: everything closed", "open" not in o, o)
    rc, o = sh("dig +time=2 +tries=1 +short www.example.test @%s" % wan, "wan")
    ok("no DNS service towards the WAN", "9.9.9.77" not in o.splitlines(), o)
    ok("WAN ping is dropped by default", sh("ping -c1 -W2 " + wan, "wan")[0] != 0)
    sh("ip route add 192.168.1.0/24 via %s" % wan, "wan")
    lanip = re.search(r"inet (192\.168\.1\.\d+)", sh("ip addr show tap-lan", "lan")[1]).group(1)
    ok("WAN cannot route into the LAN", "open" not in scan("wan", lanip, (8080,)))

    # Port forward, applied live over SSH
    router("sed -i 's/^PORT_FORWARDS=.*/PORT_FORWARDS=\"tcp:8443:%s:8080\"/' /tmp/cfg/router.conf; apply" % lanip)
    time.sleep(8)
    rc, o = sh(get % (wan + ":8443"), "wan")
    ok("port forward works after 'apply'", "HELLO" in o, o)
    ok("SSH still works after 'apply'", "UP" in router("echo UP")[1])

    # Guest Wi-Fi zone. No radio in the emulator: a third network card is
    # renamed wl0, and stand-ins record what the Wi-Fi tools were told.
    rc, o = router("cat > /tmp/ifr; chmod 755 /tmp/ifr; /tmp/ifr eth2 wl0; ifconfig wl0", inp=open("/w/ifr", "rb").read())
    assert "wl0" in o, o
    router("printf '#!/bin/sh\\ncat >> /tmp/wlc.log\\n' > /tmp/wlc; printf '#!/bin/sh\\necho \"$*\" >> /tmp/nas.log\\nexec sleep 9999\\n' > /tmp/nas;"
           "chmod 755 /tmp/wlc /tmp/nas; mount -o bind /tmp/wlc /sbin/wlc; mount -o bind /tmp/nas /usr/sbin/nas")
    setc = "for s in %s; do sed -i \"s|^${s%%%%=*}=.*|$s|\" /tmp/cfg/router.conf; done; "
    base = "export WLPROC=/proc/version; "
    router(setc % "WIFI=1 WIFI_SSID=Test WIFI_SECURITY=wep WIFI_KEY=correct-horse-battery" + "> /tmp/wlc.log; " + base + "apply")
    o = router("cat /tmp/wlc.log; cat /tmp/nas.log 2>/dev/null")[1]
    ok("weak Wi-Fi security is refused", "enabled 1" not in o and "-k" not in o, o)
    router(setc % "WIFI_SECURITY=psk2 WIFI_KEY=short" + "> /tmp/wlc.log; " + base + "apply")
    o = router("cat /tmp/wlc.log")[1]
    ok("a short Wi-Fi password is refused", "enabled 1" not in o, o)
    router(setc % "WIFI_KEY=correct-horse-battery" + "> /tmp/wlc.log; rm -f /tmp/nas.log; " + base + "apply")
    time.sleep(7)
    # init starts "wifi auth" without WLPROC, so start it the same way here
    o = router("cat /tmp/wlc.log; cat /tmp/nas.log")[1]
    ok("driver told WPA2-AES only", all(x in o for x in ("wsec 4", "wpa_auth 128", "wsec_restrict 1", "ap_isolate 1", "ssid Test")), o)
    ok("authenticator started for WPA2-AES", "-A -m 128 -w 4 -s Test" in o, o)
    rc, o = lease("guest")
    ok("guest gets its own subnet", "ip=192.168.2.1" in o, o)
    o = sh(get % "9.9.9.77", "guest")[1]
    ok("guest reaches the internet", "HELLO" in o, o)
    ok("guest resolves names", "9.9.9.77" in sh("dig +time=4 +tries=2 +short www.example.test @192.168.2.1", "guest")[1])
    ok("guest cannot reach the LAN", "open" not in scan("guest", lanip, (8080,)))
    ok("guest cannot reach router SSH on either address", "open" not in scan("guest", "192.168.2.1", (22, 23, 80)) + scan("guest", "192.168.1.1", (22, 53)), scan("guest", "192.168.1.1", (22, 53)))
    ok("guest cannot reach private networks upstream", "open" not in scan("guest", "10.9.9.9", (80,)))
    ok("LAN can reach the same upstream host", "open" in scan("lan", "10.9.9.9", (80,)))

    # Switch layout, with a stand-in for the switch driver's files
    router("mkdir -p /tmp/sw/vlan/0 /tmp/sw/vlan/1; for f in reset enable_vlan vlan/0/ports vlan/1/ports; do echo > /tmp/sw/$f; done;"
           "sed -i 's/^WIFI=1/WIFI=0/' /tmp/cfg/router.conf")
    vm.run("export SWITCH=/tmp/sw; apply; unset SWITCH", 60)
    o = vm.run("cat /tmp/sw/vlan/0/ports /tmp/sw/vlan/1/ports; brctl show; ifconfig eth0.1 | head -1")[1]
    ok("switch VLANs: LAN 1-4, WAN 0", "1 2 3 4 5*\n0 5\n" in o and "eth0.0" in o and "eth0.1" in o, o)
    o = vm.run("sleep 4; pidof dnsmasq && pidof udhcpc && pidof dropbear && echo ALL")[1]
    ok("services are back after 'apply'", "ALL" in o, o)

    # Access point mode: one bridge, no NAT, DHCP or DNS
    vm.run("sed -i 's/^MODE=router/MODE=ap/; s/^LAN_IP=.*/LAN_IP=203.0.113.2/' /tmp/cfg/router.conf; apply; sleep 4", 60)
    o = vm.run("brctl show; pidof dnsmasq udhcpc; cat /proc/sys/net/ipv4/ip_forward; iptables -t nat -S 2>/dev/null; netstat -ln")[1]
    ok("AP mode: both networks in one bridge, no DHCP, DNS or routing", re.search(r"br-lan: .*eth0.*eth1|br-lan: .*eth1.*eth0", o) and "\n0\n" in o and ":53" not in o and ":67" not in o, o)
    ok("AP mode: only SSH open", scan("wan", "203.0.113.2", (22, 23, 53, 80)).split() == ["22:open", "23:closed", "53:closed", "80:closed"])
    _, free = vm.run("free | sed -n 1,2p; dmesg | grep -iE 'oops|killed|out of memory'")
    ok("no crashes or memory kills", not re.search(r"(?i)oops|killed", free), free)
    print("      " + free.strip().replace("\n", "\n      "))
    if common.fails:
        print(vm.run('logread | tail -40; cat /tmp/resolv.wan; ps')[1])
    vm.stop()


main(body)
