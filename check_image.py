#!/usr/bin/env python3
"""Verify a TRX and its Linksys-wrapped .bin, and enforce the flash budget."""
import hashlib
import os
import struct
import sys
import zlib

FLASH = 2 * 1024 * 1024
CFE = 256 * 1024
NVRAM = 64 * 1024
CEILING = FLASH - CFE - NVRAM          # 1769472: derived from the partition map
BLOCK = 64 * 1024
# Leave at least one erase block for saved settings (sbin/cfg uses two if it
# can, so that a power cut while saving cannot lose both copies). This is also
# below 1757184, the size of a DD-WRT image published for this router.
DEFAULT_MAX = CEILING - BLOCK


def fail(msg):
    print("\n!!! IMAGE CHECK FAILED: %s !!!\n" % msg, file=sys.stderr)
    sys.exit(1)


def main(trx_path, bin_path):
    limit = int(os.environ.get("MAX_TRX_BYTES", DEFAULT_MAX))
    if limit > CEILING:
        fail("MAX_TRX_BYTES=%d exceeds the partition ceiling %d" % (limit, CEILING))

    with open(trx_path, "rb") as f:
        trx = f.read()
    with open(bin_path, "rb") as f:
        lin = f.read()

    if len(trx) < 28 or trx[:4] != b"HDR0":
        fail("%s has no TRX magic" % trx_path)
    length, crc = struct.unpack("<II", trx[4:12])
    if length != len(trx):
        fail("TRX header says %d bytes, file is %d" % (length, len(trx)))
    if (zlib.crc32(trx[12:]) ^ 0xFFFFFFFF) & 0xFFFFFFFF != crc:
        fail("TRX CRC mismatch")
    offsets = struct.unpack("<III", trx[16:28])
    # The kernel rounds the rootfs up to the 64 KiB erase block and rewrites
    # the TRX header at boot if the length disagrees. Require agreement.
    root = offsets[2]
    if trx[root:root + 4] != b"hsqs":
        fail("no squashfs at offset 0x%x" % root)
    used = struct.unpack("<q", trx[root + 63:root + 71])[0]
    want = (root + used + 0xFFFF) & ~0xFFFF
    if length != want:
        fail("TRX length %d, expected %d (squashfs end rounded to 64 KiB)" % (length, want))
    if lin[:4] != b"W54G" or lin[32:] != trx:
        fail("%s is not a W54G header followed by the TRX" % bin_path)

    print("TRX partition offsets : %s" % ", ".join("0x%x" % o for o in offsets))
    print("Kernel + loader       : %d bytes" % offsets[2])
    print("Root filesystem       : %d bytes (%d used)" % (length - root, used))
    for path, data in ((trx_path, trx), (bin_path, lin)):
        print("%-22s: %d bytes  sha256=%s"
              % (os.path.basename(path)[-22:], len(data), hashlib.sha256(data).hexdigest()))
    print("Size limit            : %d" % limit)
    print("Headroom to limit     : %d bytes" % (limit - length))
    print("Headroom to partition : %d bytes (ceiling %d)" % (CEILING - length, CEILING))
    print("Blocks for settings   : %d" % ((CEILING - length) // BLOCK))
    if length > limit:
        fail("TRX is %d bytes, %d over the limit" % (length, length - limit))
    print("OK: image fits")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("usage: check_image.py IMAGE.trx IMAGE.bin")
    main(sys.argv[1], sys.argv[2])
