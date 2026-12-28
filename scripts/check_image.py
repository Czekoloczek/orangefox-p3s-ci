#!/usr/bin/env python3
"""Checks the recovery image for what the phone needs, and prints how full the partition is."""
import gzip
import hashlib
import struct
import sys
import zlib

PARTITION = 64 * 1024 * 1024
MODULES = "lib/modules/"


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


path, kernel_sha256 = sys.argv[1:]
image = open(path, "rb").read()
kernel, ramdisk, page, version = (struct.unpack_from("<I", image, o)[0] for o in (8, 16, 36, 40))
dtbo, dtb = struct.unpack_from("<I", image, 1632)[0], struct.unpack_from("<I", image, 1648)[0]
start = page + (kernel + page - 1) // page * page
files = dict(entries(gzip.decompress(image[start:start + ramdisk])))

keystore = files.get("system/etc/init/keystore2.rc", b"")
usb = files.get("init.recovery.exynos2100.rc", b"").split(b"sys.usb.configfs 1")[0]
load = [line.rsplit("/", 1)[-1] for line in files.get(MODULES + "modules.load.recovery", b"").decode().split()]
needed = ["recovery", "init", "linker64", "adbd", "servicemanager", "hwservicemanager", "keystore2", "vold_prepare_subdirs"]
checks = {
    "a version 2 header": version == 2,
    "the tested kernel": hashlib.sha256(image[page:page + kernel]).hexdigest() == kernel_sha256,
    "dtb and dtbo": dtb > 0 and dtbo > 0,
    "the SEANDROIDENFORCE marker": image.endswith(b"SEANDROIDENFORCE"),
    "room in the partition": len(image) <= PARTITION,
    "kernel modules": len(load) > 200 and all(MODULES + name in files for name in load),
    "the firmware of the autofocus laser (its driver blocks init without it)": "vl53l5.ko" not in load or files.get("vendor/firmware/p3_vl53l5.bin"),
    "the services of the ROM": b"keymaster@4.0-service.samsung\n" in files.get("system/etc/init/p3s-crypto.rc", b""),
    "the vendor manifest": b"IKeymasterDevice" in files.get("system/etc/p3s-vendor-manifest.xml", b""),
    "keystore2 that waits for the keymaster": b"disabled" in keystore and b"start keystore2" not in keystore,
    "our code in recovery": b"p3s-tzdaemon" in files.get("system/bin/recovery", b"") or b"UPX!" in files.get("system/bin/recovery", b""),
    "postscreenblank.sh (double tap to wake)": b"aot_enable" in files.get("system/bin/postscreenblank.sh", b""),
    "the colour fix for Exynos": b"EXYNOS_FBDEV_COLOR_SWAP" in files.get("system/lib64/libminuitwrp.so", b""),
    "USB ConfigFS at init": b"on init" in usb and b"on late-init" not in usb,
    "the terminal types of nano and the terminal": all(f"system/etc/terminfo/{t}" in files for t in ("b/bg1.25", "x/xterm-256color")),
    **{f"system/bin/{name}": files.get(f"system/bin/{name}") for name in needed},
}
errors = [text for text, ok in checks.items() if not ok]

print(f"image {len(image):,} B, {PARTITION - len(image):,} B free in the partition")
print(f"kernel {kernel:,} B, dtbo {dtbo:,} B, ramdisk {ramdisk:,} B with {len(files)} files, {len(load)} kernel modules")
print("largest files in the ramdisk, compressed one by one:")
for size, name in sorted(((len(zlib.compress(data)), name) for name, data in files.items()), reverse=True)[:40]:
    print(f"  {size:>11,}  {name}")
if errors:
    sys.exit("missing in the image: " + "; ".join(errors))
