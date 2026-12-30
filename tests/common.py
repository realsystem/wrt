"""Shared helpers for the emulator tests."""
import sys, time, traceback
from qemu_vm import VM

KERNEL, DISK = "/build/testkernel/vmlinux", "/w/disk.img"
fails = 0


def ok(name, cond, detail=""):
    global fails
    print("%s  %s%s" % ("ok  " if cond else "FAIL", name, "" if cond else "\n      " + str(detail)[-900:]), flush=True)
    fails += 0 if cond else 1
    return cond


def make_disk():
    data = open("/build/image/root.squashfs", "rb").read()
    open(DISK, "wb").write(data + b"\0" * (4 * 1024 * 1024 - len(data)))


def blank_flash(path="/w/flash.img"):
    open(path, "wb").write(b"\xff" * (4 * 1024 * 1024))
    return path


def main(fn):
    t = time.time()
    try:
        make_disk()
        fn()
    except Exception:
        ok("test ran to the end", False, traceback.format_exc())
    print("%d failure(s), %.0f s" % (fails, time.time() - t))
    sys.exit(1 if fails else 0)
