"""Drive a QEMU Malta VM running the router's root filesystem on Linux 2.4."""
import os, re, select, subprocess, time

IRQ = (5, 10, 11)


class VM:
    def __init__(self, kernel, disk, flash=None, mem=8, nics=()):
        cmd = ["qemu-system-mipsel", "-M", "malta", "-cpu", "4Kc", "-m", str(mem),
               "-nographic", "-monitor", "none", "-no-reboot", "-vga", "none", "-kernel", kernel, "-append",
               "console=ttyS0,38400 root=/dev/hda rootfstype=squashfs init=/etc/preinit " + " ".join(
                   "ether=%d,%#x,eth%d" % (IRQ[i], 0x300 + 0x20 * i, i) for i in range(len(nics))),
               "-drive", "file=%s,format=raw,if=ide,index=0" % disk]
        if flash:
            cmd += ["-drive", "file=%s,format=raw,if=pflash" % flash]
        for i, n in enumerate(nics):
            n, _, mac = n.partition(",mac=")
            cmd += ["-netdev", n + ",id=n%d" % i, "-device",
                    "ne2k_isa,netdev=n%d,iobase=%#x,irq=%d,mac=%s" % (i, 0x300 + 0x20 * i, IRQ[i], mac or "52:54:00:12:34:%02d" % i)]
        if not nics:
            cmd += ["-nic", "none"]
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT)
        self.log = ""
        self.pos = 0

    def expect(self, pattern, timeout=40):
        """Wait for a regex after the last match; return the text up to it."""
        end = time.time() + timeout
        while True:
            m = re.search(pattern, self.log[self.pos:])
            if m:
                out = self.log[self.pos:self.pos + m.end()]
                self.pos += m.end()
                return out
            left = end - time.time()
            if left <= 0 or not select.select([self.p.stdout], [], [], left)[0]:
                raise TimeoutError("no %r; console tail:\n%s" % (pattern, self.log[-1500:]))
            data = os.read(self.p.stdout.fileno(), 65536)
            if not data:
                raise EOFError("VM exited; console tail:\n%s" % self.log[-1500:])
            self.log += data.decode("latin1").replace("\r", "")

    def send(self, text):
        # The emulated UART has a small FIFO and the 2.4 tty layer is slow.
        for i in range(0, len(text), 16):
            self.p.stdin.write(text[i:i + 16].encode())
            self.p.stdin.flush()
            time.sleep(0.004)

    def login(self, timeout=60):
        self.expect("activate this console", timeout)
        self.send("\n")
        self.expect(r"# $", 20)

    def run(self, cmd, timeout=30):
        """Run a shell command on the console; return (exit status, output)."""
        self.send(cmd + "; echo \"@@\"$?\"@@\"\n")
        out = self.expect(r"@@\d+@@\n", timeout)
        self.expect(r"# ", 10)
        body = out[out.index("\n") + 1:] if "\n" in out else out
        m = re.search(r"@@(\d+)@@\n$", body)
        return int(m.group(1)), body[:m.start()]

    def wait_exit(self, timeout=40):
        """Collect output until the VM ends (it does so when it reboots)."""
        try:
            self.expect("\0never\0", timeout)
        except EOFError:
            self.p.wait()
            return
        raise TimeoutError("VM did not reboot")

    def stop(self):
        self.p.kill()
        self.p.wait()
