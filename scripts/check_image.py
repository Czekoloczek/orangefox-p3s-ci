#!/usr/bin/env python3
"""Checks the recovery image for what this repository adds, and prints how full the partition is."""
import gzip
import struct
import sys

PARTITION = 64 * 1024 * 1024


def entries(cpio):
    off = 0
    while cpio[off:off + 6] in (b"070701", b"070702"):
        size, name_size = int(cpio[off + 54:off + 62], 16), int(cpio[off + 94:off + 102], 16)
        name = cpio[off + 110:off + 110 + name_size - 1].decode().removeprefix("./")
        start = (off + 110 + name_size + 3) & ~3
        if name == "TRAILER!!!":
            return
        yield name, cpio[start:start + size]
        off = (start + size + 3) & ~3


image = open(sys.argv[1], "rb").read()
kernel, ramdisk, page = (struct.unpack_from("<I", image, o)[0] for o in (8, 16, 36))
start = page + (kernel + page - 1) // page * page
files = dict(entries(gzip.decompress(image[start:start + ramdisk])))

crypto = files.get("system/etc/init/p3s-recovery-crypto.rc", b"")
errors = [text for text, ok in {
    "the crypto service path for LineageOS based ROMs": b"keymaster@4.0-service.samsung\n" in crypto,
    "postscreenblank.sh (double tap to wake)": b"aot_enable" in files.get("system/bin/postscreenblank.sh", b""),
    "USB ConfigFS at init": b"on init" in files.get("init.recovery.exynos2100.rc", b"").split(b"sys.usb.configfs 1")[0]
    and b"on late-init" not in files.get("init.recovery.exynos2100.rc", b"").split(b"sys.usb.configfs 1")[0],
}.items() if not ok]

print(f"image {len(image):,} B, {PARTITION - len(image):,} B free in the partition; ramdisk {ramdisk:,} B, {len(files)} files")
print("largest files in the ramdisk:")
for name, data in sorted(files.items(), key=lambda f: -len(f[1]))[:15]:
    print(f"  {len(data):>11,}  {name}")
if errors:
    sys.exit("missing in the image: " + "; ".join(errors))
