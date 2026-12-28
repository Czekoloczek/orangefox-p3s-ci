// Starts the decryption services of the installed ROM.
#pragma once

#include <dirent.h>
#include <sys/statvfs.h>

#include <memory>
#include <utility>

#include <android/binder_manager.h>
#include <android/hidl/manager/1.0/IServiceManager.h>
#include <hidl/ServiceManagement.h>

#include "p3s-crypto.hpp"
#include "partitions.hpp"
#include "twrp-functions.hpp"

namespace p3s {

template <typename Condition>
bool WaitFor(Condition condition, std::chrono::seconds timeout) {
	const auto deadline = std::chrono::steady_clock::now() + timeout;
	while (!condition()) {
		if (std::chrono::steady_clock::now() >= deadline)
			return false;
		usleep(100000);
	}
	return true;
}

// Only asks. IServiceManager::get() and getService() could make init start the service.
inline bool HalRegistered(const char* interface) {
	const auto manager = ::android::hardware::defaultServiceManager();
	bool registered = false;
	return manager != nullptr && manager->listByInterface(interface, [&](const auto& instances) {
		registered = instances.size() > 0;
	}).isOk() && registered;
}

inline bool KeystoreRegistered() {
	AIBinder* binder = AServiceManager_checkService("android.system.keystore2.IKeystoreService/default");
	if (!binder)
		return false;
	AIBinder_decStrong(binder);
	return true;
}

inline bool MountReadOnly(const char* path) {
	TWPartition* partition = PartitionManager.Find_Partition_By_Path(path);
	struct statvfs info {};
	if (partition)
		partition->Change_Mount_Read_Only(true);
	if (!partition || !partition->Mount(false) || statvfs(path, &info) != 0 || !(info.f_flag & ST_RDONLY)) {
		LOGERR("Unable to mount %s read-only for decryption\n", path);
		return false;
	}
	return true;
}

// The keymaster tells the TEE these versions. They have to be the ones of the ROM that made the keys.
inline bool CopyVersions() {
	std::string release = TWFunc::System_Property_Get("ro.system.build.version.release");
	if (release.empty())
		release = TWFunc::System_Property_Get("ro.build.version.release");
	const std::pair<const char*, std::string> versions[] = {
		{ "ro.build.version.release", release },
		{ "ro.build.version.security_patch", TWFunc::System_Property_Get("ro.build.version.security_patch") },
		{ "ro.vendor.build.security_patch",
		  TWFunc::Partition_Property_Get("ro.vendor.build.security_patch", PartitionManager, "/vendor", "build.prop") },
	};
	for (const auto& [name, value] : versions) {
		// 2099-12-31 is the date of this recovery, so it was not read from the ROM
		if (value.empty() || value == "2099-12-31" || TWFunc::Property_Override(name, value) != 0 ||
		    android::base::GetProperty(name, "") != value) {
			LOGERR("Unable to take %s from the installed ROM\n", name);
			return false;
		}
	}
	return true;
}

inline bool StartServices() {
	using namespace std::chrono_literals;
	using android::base::SetProperty;
	using android::base::WaitForProperty;
	if (KeystoreRegistered())
		return true;
	if (services_stopped) {
		LOGERR("The decryption services were stopped. Restart recovery to unlock /data.\n");
		return false;
	}
	if (!MountReadOnly("/metadata"))
		return false;
	if (access("/metadata/vold/metadata_encryption/key/version", F_OK) != 0) {
		LOGINFO("There are no metadata encryption keys, /data has nothing to unlock\n");
		return false;
	}
	// /vendor/odm of the ROM points to /odm
	if (!MountReadOnly("/vendor") || !MountReadOnly("/odm") || !CopyVersions() || !OverrideVintf())
		return false;
	RunFromRam();

	SetProperty("ctl.start", "p3s-tzdaemon");
	if (!WaitForProperty("vendor.tzdaemon", "Ready", 5s)) {
		LOGERR("The Samsung TEE daemon did not start\n");
		return false;
	}
	SetProperty("vendor.TEEGRIS.loaded", "true");
	for (const char* service : { "p3s-tzts", "p3s-gatekeeper", "p3s-keymaster" })
		SetProperty("ctl.start", service);
	if (!WaitFor([] { return HalRegistered("android.hardware.keymaster@4.0::IKeymasterDevice"); }, 25s)) {
		LOGERR("The Samsung Keymaster did not start\n");
		return false;
	}
	SetProperty("ctl.start", "keystore2");
	if (!WaitFor(KeystoreRegistered, 10s)) {
		LOGERR("Keystore2 did not start\n");
		return false;
	}
	LOGINFO("Decryption services of the installed ROM started\n");
	return true;
}

// Runs hermesd, which checks the password in the secure element, while this object exists. It works on a copy of its
// state in RAM and sees no firmware files, so it changes nothing on /data and does not update the secure element.
class Weaver {
  public:
	Weaver() {
		using namespace std::chrono_literals;
		if (services_stopped || HalRegistered(kInterface))
			return;
		if (!Prepare()) {
			LOGERR("Unable to prepare Samsung Weaver: %s\n", strerror(errno));
			Clean();
			return;
		}
		android::base::SetProperty("ctl.start", kService);
		if (WaitFor([] { return HalRegistered(kInterface); }, 10s))
			LOGINFO("Samsung Weaver started\n");
		else
			LOGERR("Samsung Weaver did not start\n");
	}

	~Weaver() {
		using namespace std::chrono_literals;
		if (!prepared_)
			return;
		android::base::SetProperty("ctl.stop", kService);
		if (android::base::WaitForProperty(std::string("init.svc.") + kService, "stopped", 3s))
			Clean();
		else  // It must not get to see the real files
			LOGINFO("Samsung Weaver did not stop\n");
	}

	Weaver(const Weaver&) = delete;
	Weaver& operator=(const Weaver&) = delete;

  private:
	static constexpr const char* kInterface = "android.hardware.weaver@1.0::IWeaver";
	static constexpr const char* kService = "p3s-hermesd";
	static constexpr const char* kState = "/data/vendor/gatekeeper";
	static constexpr const char* kFirmware = "/vendor/etc/secnvm";
	static constexpr const char* kRam = "/tmp/p3s-weaver";
	bool prepared_ = false;

	static bool CopyState(const std::string& to) {
		struct stat info {};
		if (stat(kState, &info) != 0 || mkdir(to.c_str(), 0700) != 0 || chown(to.c_str(), info.st_uid, info.st_gid) != 0 ||
		    chmod(to.c_str(), info.st_mode & 07777) != 0)
			return false;
		std::unique_ptr<DIR, decltype(&closedir)> dir(opendir(kState), closedir);
		if (!dir)
			return false;
		while (const dirent* entry = readdir(dir.get())) {
			const std::string name = entry->d_name, from = std::string(kState) + "/" + name, copy = to + "/" + name;
			std::string content;
			if (name == "." || name == "..")
				continue;
			if (lstat(from.c_str(), &info) != 0 || !S_ISREG(info.st_mode) || !android::base::ReadFileToString(from, &content) ||
			    !android::base::WriteStringToFile(content, copy, info.st_mode & 07777, info.st_uid, info.st_gid))
				return false;
		}
		return true;
	}

	bool Prepare() {
		const std::string state = std::string(kRam) + "/state", firmware = std::string(kRam) + "/firmware";
		mkdir(kRam, 0700);
		if (mount("tmpfs", kRam, "tmpfs", MS_NODEV | MS_NOSUID | MS_NOEXEC, "mode=0755,size=4m") != 0)
			return false;
		prepared_ = true;
		return CopyState(state) && mkdir(firmware.c_str(), 0755) == 0 &&
		       mount(firmware.c_str(), kFirmware, nullptr, MS_BIND, nullptr) == 0 &&
		       mount(state.c_str(), kState, nullptr, MS_BIND, nullptr) == 0;
	}

	void Clean() {
		const std::string ram = kRam;
		if (SameFile(ram + "/state", kState))
			umount2(kState, MNT_DETACH);
		if (SameFile(ram + "/firmware", kFirmware))
			umount2(kFirmware, MNT_DETACH);
		umount2(kRam, MNT_DETACH);
		rmdir(kRam);
		prepared_ = false;
	}
};

}  // namespace p3s
