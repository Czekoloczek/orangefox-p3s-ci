# OrangeFox for the Galaxy S21 Ultra (Exynos), built by GitHub Actions

Unofficial builds of [OrangeFox Recovery](https://orangefox.download) R12, branch `fox_16.0` (Android 16 platform), for the **SM-G998B/N** (`p3s`, Exynos 2100). They do not work on the Snapdragon models (SM-G998U, U1, W, 0).

This repository holds only the build recipe. Every source is downloaded from its author at a pinned commit, listed in [`sources.env`](sources.env) and [`manifests/pins.xml`](manifests/pins.xml).

This branch works on the phone it was tested on, but it is new, see [Status](#status). The version with more testing is on the [`main`](../../tree/main) branch (`fox_12.1`).

## What is in the build

- Current OrangeFox `fox_16.0`. It already reads the password format introduced with Android 17 QPR2, so the vold patches of the 12.1 build are not needed.
- The Samsung TEE services needed to decrypt `/data`, taken from the installed ROM. The recipe starts `android.hardware.keymaster@4.0-service.samsung`, the name used by ROMs built from LineageOS sources, so it does not decrypt ROMs based on stock One UI, which name this service differently. On most custom ROMs decryption also needs a small change to `vbmeta`, see [Decryption](#decryption).
- Correct colours on Exynos, double tap to wake, the navigation bar and the dark theme by default, and ADB from the start.
- No drivers for Wi-Fi, sensors, the S Pen, the video codec, the AI processors and USB network adapters, to make room. Recovery does not use them.

## Status

The image is checked automatically for its size, kernel and decryption components. That does not prove that it boots or decrypts your phone. Before you flash it:

1. Keep a copy of the recovery you use now, on the computer. You can flash it back from Download mode.
2. Back up your data while Android is running. Do not count on reading `/data` from recovery.

Tested on 2026-12-28 on an SM-G998B with an Android 17 ROM based on LineageOS and the `vbmeta` described below: recovery starts, touch and ADB work, `/data` is decrypted with the PIN, and `/vendor` is released for the installer. The last one was tested with a zip that writes nothing; a full ROM has not been installed with this branch yet. Build 16.0-20261228-7 restarts in a loop, do not use it.

## Decryption

Two things stop a recovery with this platform from decrypting `/data` of an Android 17 ROM.

**The VINTF manifest.** A platform cannot parse a manifest that is newer than itself. With the version 9.0 manifest of these ROMs, `keystore2` of the 12.1 platform crashed. The build covers it with a small one of its own ([`files/vendor-manifest.xml`](files/vendor-manifest.xml)). Nothing is written to `/vendor`.

**The OS version in the TEE.** Without the change below, the TEE rejects the storage key with `-33` (`km_check_key_os_version_patchlevels` in `dmesg`). The cause is in the bootloader (checked on G998BXXSJHZC2):

- When verification is disabled in `vbmeta` (flags 2 or 3, common in custom ROMs), the bootloader ignores the versions stored there. It reads the OS version from offset 16 of the boot image header, and reports a placeholder patch level (2048-00).
- That is correct for header version 3, which the ROM's `boot.img` uses. The recovery image uses version 2, where offset 16 holds the ramdisk size. The TEE is told a version such as "1.8.47" and refuses keys made by the newer system.

The fix is a `vbmeta` with flags 1 that holds the OS version and **no patch levels**. The TEE then sees the same version and the same placeholder in Android and in recovery:

```bash
avbtool make_vbmeta_image --output vbmeta-17.img --padding_size 65536 --flags 1 \
  --algorithm SHA256_RSA4096 --key testkey_rsa4096.pem --rollback_index <from the ROM's vbmeta> \
  --prop com.android.build.system.os_version:17
```

Before you flash it, check all of this. A mistake can make Android refuse its own keys, and then only the old `vbmeta` helps:

- The ROM's `vbmeta` has flags 2 or 3 now, and is signed with the same key (`avbtool info_image`). `testkey_rsa4096.pem` is the AOSP test key from `external/avb/test/data`.
- The version is the one in the ROM's `boot.img`.
- **Never just change the flags of the ROM's own `vbmeta`.** It holds real patch levels, which are older than 2048-00, so the TEE should refuse every key, in Android too. This follows from the code of both; nobody has tried it on a phone.
- You have a copy of the current `vbmeta` on the computer and know how to flash it from Download mode.
- After flashing, start recovery first, not Android. `dmesg | grep bootloader_info` has to show `os_version : 170000` and `os_patchlevel : 204800`. If not, put the old `vbmeta` back before you start Android.

Installing a ROM usually overwrites `vbmeta`. Android works with either one; to decrypt in recovery, flash yours again, made for the version of the new ROM.

A version 3 header for the recovery image would also give the right number, but the bootloader would then take the device tree and the vendor ramdisk from the ROM's `vendor_boot`. Recovery would stop working whenever that partition is damaged or does not match its kernel.

**Installing ROMs.** The decryption services run from `/vendor` and keep it busy, so recovery stops them before it installs a zip. That was not enough: Samsung's `exynos-ssp.c` takes a reference to the executable of every program that uses `/dev/ssp` and never drops it (`get_task_exe_file()` without `fput()`), which blocks the partition until the next boot. The two programs that do this, the Keymaster service and `hermesd`, therefore run from copies in RAM.

After a zip has been installed, `/data` can be unlocked again only after recovery has been restarted, because the TEE does not accept the services a second time. If it was already unlocked, it stays readable.

## Installing

Take `OrangeFox-p3s-*-recovery.img` from [Releases](../../releases) or from the artifacts of a [workflow run](../../actions), and compare its SHA-256 with `SHA256SUMS`. The bootloader has to be unlocked.

- From a recovery you already have: flash the image to the `recovery` partition.
- From Download mode: `heimdall flash --RECOVERY OrangeFox-p3s-….img --no-reboot`, then boot straight into recovery.

## Building

In a fork, run the workflow **Build OrangeFox for p3s** from the Actions tab. It needs no secrets. The free runner of a public repository is enough.

On your own Ubuntu 22.04 machine, install the packages listed in [`build.yml`](.github/workflows/build.yml), then:

```bash
for step in fetch patch build collect; do scripts/build.sh $step ~/fox || break; done
```

It needs about 120 GB of free disk space, 16 GB of RAM and the same amount of swap. The result is in `~/fox/artifacts`.

The recovery partition is 64 MiB and the image nearly fills it. [`pack_ramdisk.sh`](scripts/pack_ramdisk.sh) therefore compresses the ramdisk better than `gzip -9`, in the same format. If it still does not fit, the script leaves out nano, and then the camera drivers with the flashlight. `sources.txt` says what is missing (`left_out`), and the check step prints the largest files.

## Contributing

Reports from phones are the most useful thing here: the ROM and its version, the build name, whether `/data` was decrypted, and `/tmp/recovery.log`. Look through the log before you post it, because it can contain serial numbers. To update a component, change its revision in `sources.env` and say in the pull request what the new commits bring.

## Credits

- [OrangeFox](https://gitlab.com/OrangeFox) and [TeamWin](https://github.com/TeamWin) for the recovery.
- [xfwdrev](https://github.com/xfwdrev/android_device_samsung_exynos2100_ofox) for the device tree and the recovery kernel.
- [malick186](https://github.com/malick186/s21-ultra-fox-recovery) for working out how to decrypt this phone in recovery: the services, their order, and how to run Weaver without changing its state. The code here is a new implementation of it.
- [Flopster101](https://github.com/Flopster101/recovery_device_samsung_exynos2100_ofox) for the colour fix, double tap to wake and the UI defaults.
- [mcajun87](https://github.com/mcajun87/Samsung-d1x-fox-16.0_exynos9820-common), whose notes on the Note10 5G show what `fox_16.0` needs on Exynos.
