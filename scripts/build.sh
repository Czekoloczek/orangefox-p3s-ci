#!/usr/bin/env bash
# Builds OrangeFox for the Galaxy S21 Ultra (p3s) in steps, so CI shows where it stopped.
#   scripts/build.sh fetch|patch|build|collect <build dir>
# Everything comes from the revisions in sources.env; nothing from third parties is copied into this repository.
set -Eeo pipefail
trap 'echo "::error::$(basename "$0") ${step:-}: line $LINENO failed" >&2' ERR
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=../sources.env
source "$here/sources.env"
step=${1:?step} root=${2:?build dir}
mkdir -p "$root"; root=$(cd -- "$root" && pwd -P)
src=$root/fox_12.1 in=$root/inputs dev=$root/fox_12.1/device/samsung/exynos2100
export LC_ALL=C GIT_TERMINAL_PROMPT=0

retry() { local n; for n in 1 2 3 4; do "$@" && return; echo "attempt $n failed: $*" >&2; sleep $((n * 15)); done; return 1; }
checkout() {  # url revision directory
  [ -d "$3/.git" ] || { rm -rf "$3"; git init -q "$3"; git -C "$3" remote add origin "$1"; }
  git -C "$3" cat-file -e "$2^{commit}" 2>/dev/null || retry git -C "$3" fetch -q --depth=1 origin "$2"
  git -C "$3" checkout -q --detach "$2"
  echo "$2  ${3#"$root"/}"
}
apply() {  # directory patch [git apply options]
  git -C "$1" apply "${@:3}" "$2"; echo "applied $(basename "$2") to ${1#"$src"/}"
}
insert_before() {  # file, a whole line that occurs once, text
  python3 - "$@" <<'PY'
import sys
path, line, text = sys.argv[1:]
lines = open(path, encoding="utf-8").read().split("\n")
if lines.count(line) != 1:
    sys.exit(f"{path}: expected one line {line!r}, found {lines.count(line)}")
lines.insert(lines.index(line), text)
open(path, "w", encoding="utf-8").write("\n".join(lines))
print("changed", path.rsplit("/", 1)[-1])
PY
}

fetch() {
  checkout "$SYNC_URL" "$SYNC_REV" "$in/sync"
  checkout "$RECIPE_URL" "$RECIPE_REV" "$in/recipe"
  checkout "$EXTRAS_URL" "$EXTRAS_REV" "$in/extras"
  mkdir -p "$src"; cd "$src"
  retry repo init --depth=1 -u "$MANIFEST_URL" -b "$MANIFEST_REV" --manifest-upstream-branch="$MANIFEST_BRANCH" --repo-rev="$REPO_REV"
  install -D -m 644 "$in/recipe/patches/platform-revisions.xml" .repo/local_manifests/platform-revisions.xml
  retry repo sync --force-sync -c -j"${SYNC_JOBS:-4}" --no-clone-bundle --no-tags --retry-fetches=3 --no-manifest-update
  repo manifest -r -o "$root/checkout-revisions.xml"
  python3 "$in/recipe/scripts/verify.py" platform "$in/recipe/patches/platform-revisions.xml" "$root/checkout-revisions.xml"
  # OrangeFox replaces these projects of the TWRP manifest
  rm -rf system/update_engine system/vold external/zstd bootable/recovery vendor/recovery device/samsung/exynos2100
  checkout "$UPDATE_ENGINE_URL" "$UPDATE_ENGINE_REV" "$src/system/update_engine"
  checkout "$VOLD_URL" "$VOLD_REV" "$src/system/vold"
  checkout "$ZSTD_URL" "$ZSTD_REV" "$src/external/zstd"
  checkout "$RECOVERY_URL" "$RECOVERY_REV" "$src/bootable/recovery"
  checkout "$VENDOR_URL" "$VENDOR_REV" "$src/vendor/recovery"
  checkout "$DEVICE_URL" "$DEVICE_REV" "$dev"
  retry git -C "$dev" fetch -q --depth=1 origin "$PREBUILT_REV"
  git -C "$dev" restore --source="$PREBUILT_REV" --staged --worktree -- p3s/prebuilt p3s/recovery/root/lib/modules
  echo "$KERNEL_SHA256  $dev/p3s/prebuilt/Image" | sha256sum -c -
}

patch_tree() {
  local p=$in/sync/patches r=$in/recipe/patches x=$in/extras/patches rc
  # OrangeFox's own changes to the TWRP tree, the same ones orangefox_sync.sh makes
  (cd "$src/build" && patch -p1 <"$p/patch-manifest-fox_12.1.diff")
  (cd "$src/system" && patch -p1 <"$p/patch-system-fox_12.1.diff")
  (cd "$src/vendor/twrp" && patch -p1 <"$p/patch-vendor-twrp-fox_12.1.diff")

  # /data decryption with the Samsung TEE services from the installed ROM
  apply "$dev" "$r/disable-extra-languages.patch" --unidiff-zero
  apply "$dev" "$r/enable-recovery-crypto.patch"
  apply "$dev" "$r/p3s-legacy-vendor-crypto.patch"
  apply "$src/bootable/recovery" "$r/p3s-start-vendor-crypto.patch"
  apply "$src/bootable/recovery" "$r/require-known-fbe-user.patch"
  apply "$src/system/vold" "$r/guard-recovery-key-upgrade.patch"
  apply "$src/system/vold" "$r/read-existing-storage-keys.patch"
  apply "$src/system/vold" "$r/start-p3s-weaver.patch"
  apply "$src/system/vold" "$r/verify-weaver-credential.patch"
  apply "$src/system/security" "$r/refuse-storage-key-upgrade.patch"
  apply "$src/build/make" "$r/compress-recovery-ramdisk.patch"
  apply "$src/build/make" "$r/stage-current-keystore2.patch"
  # ROMs built from LineageOS sources ship this service under another name than the stock firmware
  rc=$dev/recovery/root/system/etc/init/p3s-recovery-crypto.rc
  sed -i "s#^\(service p3s-keymaster /vendor/bin/hw/android.hardware.keymaster@4.0-service\)\$#\1.samsung#" "$rc"
  grep -qx 'service p3s-keymaster /vendor/bin/hw/android.hardware.keymaster@4.0-service.samsung' "$rc"
  # Replace the VINTF manifest that 12.1 cannot read, and let go of /vendor before a ROM is installed (p3s-crypto.hpp)
  install -m 644 "$here/files/p3s-crypto.hpp" "$src/bootable/recovery/p3s-crypto.hpp"
  insert_before "$src/bootable/recovery/partitionmanager.cpp" \
    '	if (!WaitForProperty("hwservicemanager.ready", "true", 2s) || !SetProperty("ctl.start", "p3s-keymaster")) {' '	p3s::RunFromRam();'
  insert_before "$src/bootable/recovery/partitionmanager.cpp" '	if (!SetProperty("ctl.start", "keystore2")) {' '	if (!p3s::OverrideVintf())
		return false;'
  insert_before "$src/bootable/recovery/partitionmanager.cpp" '#include "partitions.hpp"' '#include "p3s-crypto.hpp"'
  insert_before "$src/bootable/recovery/twrpinstall/twinstall.cpp" '   if (unmount_vendor) {' '   if (!p3s::ReleaseVendor())
	return -1;'
  insert_before "$src/bootable/recovery/twrpinstall/twinstall.cpp" '#include "partitions.hpp"' '#include "p3s-crypto.hpp"'

  # Colours on Exynos (the device tree sets the flag, the code is in these patches)
  for rc in "$dev"/patches/*.patch; do apply "$src/bootable/recovery" "$rc" --whitespace=nowarn; done
  # Navigation bar and dark theme by default, wake up with a double tap, ADB without toggling MTP
  apply "$src/bootable/recovery" "$x/0001-recovery-ui-QoL-improvements.patch" --whitespace=nowarn
  apply "$src/bootable/recovery" "$x/0002-recovery-gui-Turn-on-with-KEY_WAKEUP.patch"
  install -D -m 755 -t "$dev/recovery/root/system/bin" "$in"/extras/recovery/root/system/bin/postscreen{,un}blank.sh
  install -m 644 "$in/extras/recovery/root/init.recovery.exynos2100.rc" "$dev/recovery/root/init.recovery.exynos2100.rc"

  # A "twrp" command sent while recovery is busy made it ignore every later one
  local gui="$src/bootable/recovery/gui/gui.cpp"
  sed -i '/Command cannot be performed, operation in progress/{n;s/^\(\t*\)fclose(orsout);$/&\n\1orsout = NULL;/}' "$gui"
  [ "$(grep -c '^			orsout = NULL;$' "$gui")" = 1 ]

  # This is not a build by the device tree's author
  sed -i -e "s/^TW_DEVICE_VERSION := .*/TW_DEVICE_VERSION := p3s-${BUILD_ID:-local}/" \
    -e "s/^OF_MAINTAINER := .*/OF_MAINTAINER := ${MAINTAINER:-local build}/" "$dev/BoardConfig.mk"
  grep -E '^(TW_DEVICE_VERSION|OF_MAINTAINER|TW_INCLUDE_CRYPTO|TW_EXTRA_LANGUAGES|TW_EXYNOS_FBDEV_COLOR_SWAP) ' "$dev/BoardConfig.mk"
}

compile() {
  local log=$root/build.log level product=$src/out/target/product/p3s
  export BUILD_HOSTNAME=build-host BUILD_USERNAME=android-build FOX_BUILD_DEVICE=p3s ALLOW_MISSING_DEPENDENCIES=true
  export OF_DISABLE_MIUI_SPECIFIC_FEATURES=1 OF_FORCE_PREBUILT_KERNEL=1 FOX_REMOVE_AAPT=1 OUT_DIR=$src/out
  cd "$src"
  # The recovery partition is 64 MiB and the image nearly fills it. If it does not fit, drop the least
  # useful tools one by one and pack it again, instead of failing after an hour.
  for level in '' FOX_EXCLUDE_NANO_EDITOR FOX_REMOVE_BASH FOX_DRASTIC_SIZE_REDUCTION; do
    if [ -n "$level" ]; then
      echo "::warning::The image is too large, trying again with $level=1"
      export "$level=1"
      rm -f "$product"/ramdisk-recovery.* "$product"/recovery.img "$product"/obj/PACKAGING/recovery_intermediates/ramdisk_files-timestamp
    fi
    if (set +eE; trap - ERR; source build/envsetup.sh; lunch twrp_p3s-eng && mka -j"${BUILD_JOBS:-$(nproc)}" recoveryimage) 2>&1 | tee "$log"; then
      echo "${level:-none}" >"$root/size-level"; return
    fi
    grep -q 'too large (' "$log" || return 1
  done
  return 1
}

collect() {
  local product=$src/out/target/product/p3s out=$root/artifacts f
  rm -rf "$out"; mkdir -p "$out"
  python3 "$in/recipe/scripts/verify.py" image "$product/recovery.img" "$KERNEL_SHA256"
  python3 "$here/scripts/check_image.py" "$product/recovery.img"
  cp "$product/recovery.img" "$out/OrangeFox-p3s-${BUILD_ID:-local}-recovery.img"
  for f in "$product"/OrangeFox-*.zip; do [ -f "$f" ] && cp "$f" "$out/OrangeFox-p3s-${BUILD_ID:-local}.zip"; done
  { grep -E '^[A-Z_]+=' "$here/sources.env" | sed 's/ *#.*//'; echo "size_level=$(cat "$root/size-level")"; } >"$out/sources.txt"
  (cd "$out" && sha256sum -- * >SHA256SUMS && cat SHA256SUMS && ls -l)
}

case $step in
  fetch) fetch;; patch) patch_tree;; build) compile;; collect) collect;;
  *) echo "unknown step: $step" >&2; exit 2;;
esac
