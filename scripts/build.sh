#!/usr/bin/env bash
# Builds OrangeFox for the Galaxy S21 Ultra (p3s) in steps, so CI shows where it stopped.
#   scripts/build.sh fetch|patch|build|collect <build dir>
# Everything comes from the revisions in sources.env and manifests/pins.xml; nothing from third parties is copied
# into this repository.
set -Eeo pipefail
trap 'echo "::error::$(basename "$0") ${step:-}: line $LINENO failed" >&2' ERR
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=../sources.env
source "$here/sources.env"
step=${1:?step} root=${2:?build dir}
mkdir -p "$root"; root=$(cd -- "$root" && pwd -P)
src=$root/fox_16.0 in=$root/inputs
dev=$src/device/samsung/p3s rec=$src/bootable/recovery
export LC_ALL=C GIT_TERMINAL_PROMPT=0

retry() { local n; for n in 1 2 3 4; do "$@" && return; echo "attempt $n failed: $*" >&2; sleep $((n * 15)); done; return 1; }
checkout() {  # url revision directory
  [ -d "$3/.git" ] || { rm -rf "$3"; git init -q "$3"; git -C "$3" remote add origin "$1"; }
  git -C "$3" cat-file -e "$2^{commit}" 2>/dev/null || retry git -C "$3" fetch -q --depth=1 origin "$2"
  git -C "$3" checkout -q --detach "$2"
  echo "$2  ${3#"$root"/}"
}
apply() {  # directory patch. Without images: one patch also replaces the maintainer's picture.
  git -C "$1" apply --whitespace=nowarn --exclude='*.png' "$2"; echo "applied $(basename "$2")"
}
edit() { python3 "$here/scripts/edit.py" "$@"; }

fetch() {
  checkout "$DEVICE_URL" "$DEVICE_REV" "$in/device"
  retry git -C "$in/device" fetch -q --depth=1 origin "$PREBUILT_REV"
  git -C "$in/device" restore --source="$PREBUILT_REV" --staged --worktree -- p3s/prebuilt p3s/recovery/root/lib/modules
  echo "$KERNEL_SHA256  $in/device/p3s/prebuilt/Image" | sha256sum -c -
  checkout "$EXTRAS_URL" "$EXTRAS_REV" "$in/extras"
  mkdir -p "$src"; cd "$src"
  retry repo init --depth=1 -u "$MANIFEST_URL" -b "$MANIFEST_REV" --manifest-upstream-branch="$MANIFEST_BRANCH" --repo-rev="$REPO_REV"
  install -D -m 644 "$here/manifests/pins.xml" .repo/local_manifests/pins.xml
  retry repo sync --force-sync -c -j"${SYNC_JOBS:-4}" --no-clone-bundle --no-tags --retry-fetches=3 --no-manifest-update
  repo manifest -r -o "$root/checkout-revisions.xml"
}

# Everything that is specific to the phone, in device/samsung/p3s
device_tree() {
  local root=$dev/recovery/root d=$in/device
  rm -rf "$dev"; mkdir -p "$root"
  cp "$here"/device/*.mk "$d/recovery.fstab" "$dev/"
  cp -a "$d/p3s/prebuilt" "$dev/prebuilt"
  cp -a "$d/recovery/root/." "$d/p3s/recovery/root/." "$root/"
  install -m 755 -t "$root/system/bin" "$in"/extras/recovery/root/system/bin/postscreen{,un}blank.sh
  install -m 644 "$in/extras/recovery/root/init.recovery.exynos2100.rc" "$root/init.recovery.exynos2100.rc"
  # Drivers that recovery does not use: Wi-Fi, the video codec, scalers, AI and signal processors, sensors, S Pen,
  # fingerprint reader, UWB, USB network and serial adapters, profiling. Firmware may go only together with its driver:
  # vl53l5.ko without p3_vl53l5.bin blocks init until the watchdog restarts the phone.
  python3 "$here/scripts/drop_module.py" "$root/lib/modules" dhd.ko exynos_mfc.ko smfc.ko scaler.ko mcfrc.ko gdc.ko \
    npu.ko dsp.ko broadcom-sensorhub.ko tsl2510.ko sx9360.ko w9020.ko fingerprint.ko uwb.ko \
    cdc_ncm.ko smsc75xx.ko smsc95xx.ko ftdi_sio.ko xperf.ko
  rm "$root"/vendor/firmware/w9020_p3_c[0-3].bin
  # The TEE and crypto services of the ROM
  install -D -m 644 "$here/files/p3s-crypto.rc" "$root/system/etc/init/p3s-crypto.rc"
  install -m 644 "$here/files/vendor-manifest.xml" "$root/system/etc/p3s-vendor-manifest.xml"
  install -m 644 "$here/files/vendor-manifest.xml" "$root/vendor/etc/vintf/manifest.xml"
  printf '\n# TEE, keymaster and secure element\n' >>"$root/vendor/etc/ueventd.rc"
  printf '/dev/%-10s 0660 system system\n' tzdev tziwsock tziwshmem tzirs ssp k250a >>"$root/vendor/etc/ueventd.rc"
  printf 'TW_DEVICE_VERSION := p3s-%s\nOF_MAINTAINER := %s\n' "${BUILD_ID:-local}" "${MAINTAINER:-local build}" >>"$dev/BoardConfig.mk"
}

patch_tree() {
  local p theme=$rec/gui/theme/portrait_hdpi
  device_tree

  # Decryption: start the services of the ROM before the keys are needed, stop them before a zip is installed
  cp "$here"/files/p3s-*.hpp "$rec/"
  edit "$rec/partitionmanager.cpp" before '#include "partitions.hpp"' '#include "p3s-services.hpp"'
  edit "$rec/partitionmanager.cpp" before '		TWPartition* Key_Directory_Partition = Find_Partition_By_Path(Decrypt_Data->Key_Directory);' \
    '		if (!Decrypt_Data->Key_Directory.empty() && !p3s::StartServices())
			return;'
  edit "$rec/partitionmanager.cpp" before '		gui_msg(Msg("decrypting_user_fbe=Attempting to decrypt FBE for user {1}...")(user_id));' \
    '		p3s::Weaver weaver;'
  edit "$rec/twrpinstall/twinstall.cpp" before '#include "partitions.hpp"' '#include "p3s-crypto.hpp"'
  edit "$rec/twrpinstall/twinstall.cpp" before '   if (unmount_vendor) {' '   if (!p3s::ReleaseVendor())
	return -1;'
  edit "$rec/etc/init/keystore2.rc" delete 'on late-init' '    start keystore2'
  edit "$rec/etc/init/keystore2.rc" before '    class early_hal' '    disabled'
  # Without this check vold reads an upgraded key that does not exist
  edit "$src/system/vold/KeyStorage.cpp" replace '    // if (!opHandle.getUpgradedBlob()) return opHandle;' \
    '    if (!opHandle.getUpgradedBlob()) return opHandle;'

  # Colours on Exynos, and wake up with a double tap
  for p in "$in"/device/patches/*.patch "$in/extras/patches/0002-recovery-gui-Turn-on-with-KEY_WAKEUP.patch"; do apply "$rec" "$p"; done
  # Without this line the option of the colour patch does not reach the compiler, and icons have red and blue swapped
  edit "$src/vendor/twrp/config/BoardConfigSoong.mk" after 'EXPORT_TO_SOONG := \' '    TW_EXYNOS_FBDEV_COLOR_SWAP \'
  # Navigation bar and dark theme by default
  edit "$theme/themes/navbar.xml" replace '		<variable name="navbar_disable" value="1"/>' '		<variable name="navbar_disable" value="0"/>'
  edit "$theme/themes/navbar.xml" replace '		<variable name="navbar_disable_add" value="96"/>' '		<variable name="navbar_disable_add" value="0"/>'
  edit "$theme/themes/navbar.xml" replace '		<variable name="screen_h" value="%screen_original_h%+96"/>' '		<variable name="screen_h" value="%screen_original_h%+0"/>'
  edit "$theme/themes/navbar.xml" replace '		<variable name="real_gestures_enable" value="1"/>' '		<variable name="real_gestures_enable" value="0"/>'
  edit "$theme/resources/vars.xml" replace '		<variable name="navbar_sams" value="0" persist="1"/>' '		<variable name="navbar_sams" value="1" persist="1"/>'
  edit "$theme/ui.xml" replace '		<xml name="%fox_theme_path%/style.xml"   default="/twres/themes/style.xml"/>' \
    '		<xml name="%fox_theme_path%/style.xml"   default="/twres/themes/styles/Dark.xml"/>'

  # A "twrp" command sent while recovery is busy made it ignore every later one
  edit "$rec/gui/gui.cpp" after '			LOGINFO("Command cannot be performed, operation in progress.\n");' '			fclose(orsout);' '			orsout = NULL;'
  # The recovery partition is small: compress the ramdisk better, and leave parts out if it still does not fit
  edit "$src/build/make/core/Makefile" replace '	$(COMPRESSION_COMMAND) < $(recovery_uncompressed_ramdisk) > $@' \
    "	\$(BASH) $here/scripts/pack_ramdisk.sh "'$(TARGET_RECOVERY_ROOT_OUT) $(recovery_uncompressed_ramdisk) $@ \
		$(BOARD_RECOVERYIMAGE_PARTITION_SIZE) device/samsung/p3s/prebuilt "$(MKBOOTFS) -d $(TARGET_OUT)"'
}

compile() {
  export BUILD_HOSTNAME=build-host BUILD_USERNAME=android-build FOX_BUILD_DEVICE=p3s ALLOW_MISSING_DEPENDENCIES=true
  export OF_DISABLE_MIUI_SPECIFIC_FEATURES=1 OF_FORCE_PREBUILT_KERNEL=1 FOX_REMOVE_AAPT=1 OUT_DIR=$src/out
  export FOX_SETTINGS_ROOT_DIRECTORY=/cache FOX_MISCELLANEOUS_ROOT_DIRECTORY=/cache
  cd "$src"
  # -k: after an error, build the rest too, so one run shows every problem
  (set +eE; trap - ERR; source build/envsetup.sh; lunch twrp_p3s-bp2a-eng && mka -k -j"${BUILD_JOBS:-$(nproc)}" recoveryimage) 2>&1 |
    tee "$root/build.log"
}

collect() {
  local product=$src/out/target/product/p3s out=$root/artifacts f
  rm -rf "$out"; mkdir -p "$out"
  python3 "$here/scripts/check_image.py" "$product/recovery.img" "$KERNEL_SHA256"
  cp "$product/recovery.img" "$out/OrangeFox-p3s-${BUILD_ID:-local}-recovery.img"
  for f in "$product"/OrangeFox-*.zip; do [ -f "$f" ] && cp "$f" "$out/OrangeFox-p3s-${BUILD_ID:-local}.zip"; done
  cp "$root/checkout-revisions.xml" "$out/"
  { grep -E '^[A-Z_]+[0-9]*=' "$here/sources.env" | sed 's/ *#.*//'; echo "left_out=$(cat "$product/ramdisk-recovery.img.left_out")"; } >"$out/sources.txt"
  (cd "$out" && sha256sum -- * >SHA256SUMS && cat SHA256SUMS && ls -l)
}

case $step in
  fetch) fetch;; patch) patch_tree;; build) compile;; collect) collect;;
  *) echo "unknown step: $step" >&2; exit 2;;
esac
