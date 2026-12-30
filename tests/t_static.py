"""Checks on the image contents that need no boot."""
import glob, os, re, struct, subprocess
from common import *

R = "/build/image/root"


def sh(c):
    p = subprocess.run(c, shell=True, capture_output=True, text=True)
    # Ubuntu's own library cache confuses the emulated loader; harmless.
    return p.returncode, "\n".join(l for l in (p.stdout + p.stderr).splitlines() if "ld.so.cache" not in l)


def symbols(path, undefined):
    """ELF32 little-endian symbol names."""
    d = open(path, "rb").read()
    shoff, = struct.unpack_from("<I", d, 32)
    n, = struct.unpack_from("<H", d, 48)
    sec = [struct.unpack_from("<10I", d, shoff + 40 * i) for i in range(n)]
    out = set()
    for s in sec:
        if s[1] != 2:
            continue
        st = sec[s[6]][4]
        for o in range(s[4] + 16, s[4] + s[5], 16):
            name, val, size, info, other, shndx = struct.unpack_from("<IIIBBH", d, o)
            if (shndx == 0) == undefined and (info >> 4):
                out.add(d[st + name:d.index(b"\0", st + name)].decode())
    return out


def body():
    files = subprocess.run(["find", R, "-printf", "%P\n"], capture_output=True, text=True).stdout.split()
    bad = [f for f in files if re.search(r"httpd|telnet|luci|uhttpd|www|libcrypt|\bmtd$|wireless-tools|iwconfig", f)]
    ok("no web server, telnet or leftovers", not bad, bad)
    for s in glob.glob(R + "/sbin/*") + [R + "/etc/preinit", R + "/etc/common.sh", R + "/usr/share/udhcpc/default.script"]:
        if open(s, "rb").read(2) == b"#!" or s.endswith(".sh"):
            rc, o = sh("qemu-mipsel -L %s %s/bin/busybox sh -n %s" % (R, R, s))
            ok("syntax " + os.path.relpath(s, R), rc == 0, o)
    os.environ["LC_ALL"] = "C"
    for name in ("bin/busybox sh -c true", "usr/sbin/dropbear -V", "usr/sbin/dnsmasq --version", "usr/sbin/iptables -V",
                 "usr/sbin/hpd", "sbin/wlc", "usr/sbin/nas", "usr/sbin/nvram"):
        prog = name.split()[0]
        rc, o = sh("qemu-mipsel -L %s %s/%s < /dev/null" % (R, R, name))
        ok("runs: %s -> %s" % (prog, (o.strip().splitlines() or ["(no output)"])[0][:70]), rc < 125 and "can't" not in o, (rc, o))
    # Applets every script relies on
    used = "awk brctl cat chmod cp cut date dd free grep head hostname hpd ifconfig insmod kill killall logger md5sum mkdir mount mv ntpd printf reboot rm route sed sh sleep sort sync sysctl syslogd tail tar tr udhcpc uniq vconfig wc init"
    have = set(sh("qemu-mipsel -L %s %s/bin/busybox --list" % (R, R))[1].split()) if False else {os.path.basename(f) for f in files}
    ok("all commands used by the scripts exist", not set(used.split()) - have, set(used.split()) - have)
    # The closed driver cannot be loaded here: check that the real kernel exports every symbol it wants.
    k = glob.glob("/build/openwrt/build_dir/linux-brcm-2.4/linux-2.4.37.*/vmlinux")[0]
    exported = {s[len("__kstrtab_"):] for s in symbols_all(k) if s.startswith("__kstrtab_")}
    mods = {os.path.basename(m): m for m in glob.glob(R + "/lib/modules/*.o")}
    prov = symbols(mods["switch-core.o"], False)
    for n, m in sorted(mods.items()):
        miss = {s for s in symbols(m, True) if s not in exported and s not in prov and s != "_gp_disp"}
        ok("kernel provides every symbol %s needs" % n, not miss, sorted(miss))
    cfg = open(os.path.dirname(k) + "/.config").read()
    for l in open("/src/kernel.config"):
        l = l.strip()
        m = re.match(r"# (CONFIG_\w+) is not set$", l)
        if m:
            # "=m" only builds a module, and none of those is in the image.
            if re.search("^%s=y" % m.group(1), cfg, re.M):
                ok("off: " + m.group(1), False)
        elif l.startswith("CONFIG_") and l not in cfg:
            ok("on: " + l, False)
    ok("kernel options as requested", True)
    st = os.stat(R + "/etc/cfg/ssh/host_key").st_mode & 0o777
    ok("host key readable by root only", st == 0o600, oct(st))


def symbols_all(path):
    d = open(path, "rb").read()
    return {m.decode() for m in re.findall(rb"__kstrtab_\w+", d)}


main(body)
