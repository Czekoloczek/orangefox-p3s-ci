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

constexpr const char* kVintfDir = "/tmp/p3s-vintf";
constexpr const char* kVendorVintf = "/vendor/etc/vintf";
constexpr const char* kRamDir = "/tmp/p3s-bin";

// These two use /dev/ssp. The kernel driver (exynos-ssp.c) takes a reference to the executable of its caller and
// never drops it, so the file system that the executable is on stays busy until the next boot.
constexpr const char* kSspUsers[] = {
	"/vendor/bin/hw/android.hardware.keymaster@4.0-service.samsung",
	"/vendor/bin/hermesd",
};

// The HALs that recovery starts itself, in a manifest version that this platform can read.
constexpr const char* kManifest = R"(<manifest version="4.0" type="device" target-level="6">
    <hal format="hidl">
        <name>android.hardware.gatekeeper</name>
        <transport>hwbinder</transport>
        <fqname>@1.0::IGatekeeper/default</fqname>
    </hal>
    <hal format="hidl">
        <name>android.hardware.keymaster</name>
        <transport>hwbinder</transport>
        <fqname>@4.0::IKeymasterDevice/default</fqname>
    </hal>
    <hal format="hidl">
        <name>android.hardware.weaver</name>
        <transport>hwbinder</transport>
        <fqname>@1.0::IWeaver/default</fqname>
    </hal>
</manifest>
)";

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

// Android 17 ROMs ship a version 9.0 manifest. The 12.1 libvintf rejects it and keystore2 crashes.
// Cover it, and its fragments, with bind mounts. Nothing is written to the partition.
inline bool OverrideVintf() {
	const std::string dir = kVintfDir, vendor = kVendorVintf;
	if (SameFile(dir + "/manifest.xml", vendor + "/manifest.xml"))
		return true;
	mkdir(dir.c_str(), 0755);
	mkdir((dir + "/fragments").c_str(), 0755);
	if (!android::base::WriteStringToFile(kManifest, dir + "/manifest.xml") || chmod((dir + "/manifest.xml").c_str(), 0644) != 0 ||
	    mount((dir + "/manifest.xml").c_str(), (vendor + "/manifest.xml").c_str(), nullptr, MS_BIND, nullptr) != 0) {
		LOGERR("Unable to replace the vendor VINTF manifest: %s\n", strerror(errno));
		return false;
	}
	if (access((vendor + "/manifest").c_str(), F_OK) == 0 &&
	    mount((dir + "/fragments").c_str(), (vendor + "/manifest").c_str(), nullptr, MS_BIND, nullptr) != 0) {
		LOGERR("Unable to hide the vendor VINTF fragments: %s\n", strerror(errno));
		umount2((vendor + "/manifest.xml").c_str(), MNT_DETACH);
		return false;
	}
	LOGINFO("Vendor VINTF manifest replaced for keystore2\n");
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
