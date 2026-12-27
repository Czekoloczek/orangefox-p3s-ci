// Two things the p3s decryption services need around them on ROMs newer than this platform (12.1).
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

// Android 17 ROMs ship a version 9.0 manifest. The 12.1 libvintf rejects it and keystore2 crashes.
// Cover it, and its fragments, with bind mounts. Nothing is written to the partition.
inline bool OverrideVintf() {
	const std::string dir = kVintfDir, vendor = kVendorVintf;
	struct stat ours {}, used {};
	if (stat((dir + "/manifest.xml").c_str(), &ours) == 0 && stat((vendor + "/manifest.xml").c_str(), &used) == 0 &&
	    ours.st_dev == used.st_dev && ours.st_ino == used.st_ino)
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
// unlocked stay readable: their keys are in the kernel. Unlocking again starts the services again.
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
			LOGERR("%s is still in use. Restart recovery and install before you enter the PIN.\n", path);
			released = false;
		}
	}
	if (released)
		LOGINFO("Decryption services stopped, /vendor and /odm released\n");
	return released;
}

}  // namespace p3s
