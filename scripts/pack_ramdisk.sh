#!/usr/bin/env bash
# Packs the recovery ramdisk so that the image fits into the partition. Runs from build/make/core/Makefile:
#   pack_ramdisk.sh <ramdisk root> <cpio> <output> <partition size> <dir with Image, dtbo.img and dtb> <mkbootfs command>
# The kernel can unpack only gzip and lz4. libdeflate and zopfli (pigz -11) write ordinary gzip data, about 5% smaller
# than gzip -9. If that is not enough, the least useful parts are left out one by one.
set -euo pipefail
export PATH=/usr/bin:/bin LC_ALL=C
root=$1 cpio=$2 out=$3 partition=$4 prebuilt=$5 mkbootfs=$6
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)

# mkbootimg starts every part on a new 4 KiB page: the header, the kernel, the ramdisk, dtbo and dtb.
# The bootloader marker follows.
limit=$(((partition - 16) / 4096 - 1))
for part in Image dtbo.img dtb; do
  size=$(stat -Lc %s "$prebuilt/$part")
  limit=$((limit - (size + 4095) / 4096))
done
limit=$((limit * 4096))
[ -s "$cpio" ] || { echo "$cpio is empty"; exit 1; }

fits() {  # compressor and its options
  "$@" <"$cpio" >"$out" || exit 1
  size=$(stat -c %s "$out")
  echo "ramdisk: $size B with $1, at most $limit B fit"
  [ "$size" -le "$limit" ]
}

leave_out() {
  case $1 in
    nano) rm -rf "$root"/{sbin,system/bin,system/etc}/nano;;
    camera) (cd "$root/lib/modules" && python3 "$here/drop_module.py" . fimc-is.ko is-*.ko);;  # the flashlight too
  esac
  (cd "$root"
   find . | sed 's/.\///' >ramdisk-files.txt
   find . -type f ! -path ./ramdisk-files.sha256sum ! -name prop.default -print0 | xargs -0 sha256sum >ramdisk-files.sha256sum)
  $mkbootfs "$root" >"$cpio"
}

left_out=
for part in '' nano camera; do
  if [ -n "$part" ]; then
    echo "::warning::The recovery image is too large, packing it without: $part"
    leave_out "$part"; left_out+="$part "
  fi
  if fits libdeflate-gzip -12 -c || fits pigz -11 -c; then
    echo "${left_out:-nothing}" >"$out.left_out"; exit
  fi
done
echo "The ramdisk is too large (even without: $left_out). Its largest files:"
find "$root" -type f -printf '%s %P\n' | sort -nr | head -60
exit 1
