// What the p3s decryption services need around them in recovery.
#pragma once

#include <errno.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <string>

#include <android-base/file.h>
#include <android-base/properties.h>

#include "twcommon.h"

namespace p3s {

constexpr const char* kManifest = "/system/etc/p3s-vendor-manifest.xml";  // In the ramdisk
constexpr const char* kNoFragments = "/tmp/p3s-no-fragments";
constexpr const char* kVendorVintf = "/vendor/etc/vintf";
constexpr const char* kRamDir = "/tmp/p3s-bin";

// These two use /dev/ssp. The kernel driver (exynos-ssp.c) takes a reference to the executable of its caller and
// never drops it, so the file system that the executable is on stays busy until the next boot.
constexpr const char* kSspUsers[] = {
	"/vendor/bin/hw/android.hardware.keymaster@4.0-service.samsung",
	"/vendor/bin/hermesd",
};

// Set once the services have been stopped. The TEE does not accept them again until the next boot.
inline bool services_stopped = false;

inline bool SameFile(const std::string& first, const std::string& second) {
	struct stat a {}, b {};
	return stat(first.c_str(), &a) == 0 && stat(second.c_str(), &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

inline std::string RamCopy(const std::string& path) {
	return kRamDir + path.substr(path.rfind('/'));
}

// Start the users of /dev/ssp from copies in RAM, bound over the originals. Without this, decryption still works,
// but /vendor cannot be released afterwards.
inline void RunFromRam() {
	mkdir(kRamDir, 0755);
	for (const char* path : kSspUsers) {
		const std::string copy = RamCopy(path);
		if (SameFile(copy, path))
			continue;
		unlink(copy.c_str());
		std::string program;
		if (!android::base::ReadFileToString(path, &program) || !android::base::WriteStringToFile(program, copy) ||
		    chmod(copy.c_str(), 0755) != 0 || mount(copy.c_str(), path, nullptr, MS_BIND, nullptr) != 0)
			LOGINFO("Unable to run %s from RAM: %s\n", path, strerror(errno));
		else
			LOGINFO("%s runs from RAM\n", path);
	}
}

// Put the manifest of this recovery over the one in /vendor, because libvintf rejects a manifest that is newer than
// itself, and hide the fragments. These are bind mounts, nothing is written to the partition.
inline bool OverrideVintf() {
	const std::string manifest = std::string(kVendorVintf) + "/manifest.xml", fragments = std::string(kVendorVintf) + "/manifest";
	if (SameFile(kManifest, manifest))
		return true;
	mkdir(kNoFragments, 0755);
	if (mount(kManifest, manifest.c_str(), nullptr, MS_BIND, nullptr) != 0) {
		LOGERR("Unable to replace the vendor VINTF manifest: %s\n", strerror(errno));
		return false;
	}
	if (access(fragments.c_str(), F_OK) == 0 && mount(kNoFragments, fragments.c_str(), nullptr, MS_BIND, nullptr) != 0) {
		LOGERR("Unable to hide the vendor VINTF fragments: %s\n", strerror(errno));
		umount2(manifest.c_str(), MNT_DETACH);
		return false;
	}
	LOGINFO("Vendor VINTF manifest replaced\n");
	return true;
}

// The services run from /vendor and keep it busy, so a ROM could not replace it. Files that are already
// unlocked stay readable: their keys are in the kernel. The TEE does not accept the services a second time, so
// after this /data can be unlocked only after recovery has been restarted.
inline bool ReleaseVendor() {
	using namespace std::chrono_literals;
	for (const char* service : { "keystore2", "p3s-gatekeeper", "p3s-hermesd", "p3s-keymaster", "p3s-tzts", "p3s-tzdaemon" }) {
		const std::string state = std::string("init.svc.") + service;
		const std::string now = android::base::GetProperty(state, "");
		if (now.empty() || now == "stopped")
			continue;
		services_stopped = true;
		android::base::SetProperty("ctl.stop", service);
		if (!android::base::WaitForProperty(state, "stopped", 5s))
			LOGINFO("Service %s did not stop\n", service);
	}
	android::base::SetProperty("vendor.tzdaemon", "");
	android::base::SetProperty("vendor.TEEGRIS.loaded", "");
	for (const char* path : kSspUsers) {
		if (SameFile(RamCopy(path), path))
			umount2(path, MNT_DETACH);  // The copy itself stays busy, see kSspUsers
	}
	umount2((std::string(kVendorVintf) + "/manifest").c_str(), 0);
	umount2((std::string(kVendorVintf) + "/manifest.xml").c_str(), 0);

	bool released = true;
	for (const char* path : { "/odm", "/vendor" }) {
		int error = 0;
		for (int attempt = 0; attempt < 25; attempt++) {
			error = umount2(path, 0) == 0 ? 0 : errno;
			if (error != EBUSY)
				break;
			usleep(200000);
		}
		if (error == EBUSY) {
			LOGERR("%s is still in use. Restart recovery and try again.\n", path);
			released = false;
		}
	}
	if (released)
		LOGINFO("Decryption services stopped, /vendor and /odm released\n");
	return released;
}

}  // namespace p3s
