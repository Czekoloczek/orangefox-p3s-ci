# OrangeFox for the Galaxy S21 Ultra (Exynos), built by GitHub Actions

Unofficial builds of [OrangeFox Recovery](https://orangefox.download) R12, branch `fox_12.1`, for the **SM-G998B/N** (`p3s`, Exynos 2100). They do not work on the Snapdragon models (SM-G998U, U1, W, 0).

This repository holds only the build recipe. Every source is downloaded from its author at a pinned commit, listed in [`sources.env`](sources.env).

## What is in the build

- Current OrangeFox `fox_12.1`, including the vold change that reads the password format introduced with Android 17 QPR2.
- The Samsung TEE services needed to decrypt `/data`, taken from the installed ROM. The recipe starts `android.hardware.keymaster@4.0-service.samsung`, the name used by ROMs built from LineageOS sources. **Decryption does not work yet on Android 17 ROMs, see [Decryption](#decryption).** For ROMs based on stock One UI, which names this service differently, use the build by malick186 linked below.
- Correct colours on Exynos, double tap to wake, the navigation bar and the dark theme by default, and ADB from the start.

## Status

The image is checked automatically for its size, kernel and decryption components. That does not prove that it boots or decrypts your phone. Before you flash it:

1. Keep a copy of the recovery you use now, on the computer. You can flash it back from Download mode.
2. Back up your data while Android is running. Do not count on reading `/data` from recovery.

The first build (2026-12-26) boots on an SM-G998B with an Android 17 ROM based on LineageOS. ADB works. `/data` stays encrypted.

## Decryption

On the phone above the TEE accepts the storage key and then rejects it because of its version (`-33`, shown in `dmesg` as `km_check_key_os_version_patchlevels`). The cause is in the bootloader (checked on G998BXXSJHZC2):

- When verification is disabled in `vbmeta` (flags 2 or 3, common in custom ROMs), the bootloader ignores the versions stored there. It reads the OS version from offset 16 of the boot image header instead.
- That is correct for header version 3, which the ROM's `boot.img` uses. The recovery image uses version 2, where offset 16 holds the ramdisk size. The TEE is told a size such as "1.8.47" instead of 17.0.0 and refuses keys made by the newer system.

A version 3 header would give the right number, but the bootloader would then take the device tree and the vendor ramdisk from the ROM's `vendor_boot`. Recovery would stop working whenever that partition is damaged or does not match its kernel, so this build does not do it.

**Do not try to fix this by changing the `vbmeta` flags on a phone that holds data.** With flags 3 the keys are bound to a placeholder patch level (2048-00). Once the bootloader reports the real date, the TEE should see it as older and refuse every key, in Android too. This follows from the code of both; nobody has tried it on a phone.

There is a second, separate problem: the 12.1 platform cannot parse the version 9.0 VINTF manifest of Android 17 ROMs, so `keystore2` does not start.

Installing ROMs does not need `/data`. Use `adb sideload`, or push the file to `/tmp`.

## Installing

Take `OrangeFox-p3s-*-recovery.img` from [Releases](../../releases) or from the artifacts of a [workflow run](../../actions), and compare its SHA-256 with `SHA256SUMS`. The bootloader has to be unlocked.

- From a recovery you already have: flash the image to the `recovery` partition.
- From Download mode: `heimdall flash --RECOVERY OrangeFox-p3s-….img --no-reboot`, then boot straight into recovery.

## Building

In a fork, run the workflow **Build OrangeFox for p3s** from the Actions tab. It needs no secrets. A build takes about an hour on the free runner of a public repository.

On your own Ubuntu 22.04 machine, install the packages listed in [`build.yml`](.github/workflows/build.yml), then:

```bash
for step in fetch patch build collect; do scripts/build.sh $step ~/fox || break; done
```

It needs about 100 GB of free disk space and 16 GB of RAM. The result is in `~/fox/artifacts`.

The recovery partition is 64 MiB and the image nearly fills it. If a build does not fit, the script removes nano, then bash, then other optional tools until it does. The check step prints what was removed (`size_level`) and the largest files.

## Contributing

Reports from phones are the most useful thing here: the ROM and its version, the build name, whether `/data` was decrypted, and `/tmp/recovery.log`. Look through the log before you post it, because it can contain serial numbers. To update a component, change its revision in `sources.env` and say in the pull request what the new commits bring.

## Credits

- [OrangeFox](https://gitlab.com/OrangeFox) and [TeamWin](https://github.com/TeamWin) for the recovery.
- [xfwdrev](https://github.com/xfwdrev/android_device_samsung_exynos2100_ofox) for the device tree and the recovery kernel.
- [malick186](https://github.com/malick186/s21-ultra-fox-recovery) for the decryption work, the platform revisions and the image checks.
- [Flopster101](https://github.com/Flopster101/recovery_device_samsung_exynos2100_ofox) for the colour fix, double tap to wake and the UI defaults.
