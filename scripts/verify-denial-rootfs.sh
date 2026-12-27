#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Verify an assembled Caihong Denial (aarch64) rootfs before packaging it.
set -eu
CDPATH=

project_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
target=${1:-}
if [ -z "$target" ] || [ ! -d "$target" ]; then
	echo "usage: $0 ROOTFS_DIR" >&2
	exit 2
fi
target=$(cd -- "$target" && pwd)

required_paths='etc/NetworkManager/conf.d/99-caihong-hardware-mac.conf
etc/NetworkManager/conf.d/30-caihong-hotspot.conf
etc/bluetooth/main.conf
etc/locale.conf
etc/caihong-autocharge.json
etc/caihong-hotspot.conf
etc/caihong-pen.json
etc/caihong-wifi-regdom.conf
etc/caihong-auto-brightness.conf
etc/modules-load.d/caihong.conf
etc/sudoers.d/10-alarm
etc/denial/caihong-session.env
etc/denial/outputs.conf
etc/greetd/config.toml
etc/udev/rules.d/99-caihong-charge-hold.rules
etc/systemd/system/caihong-grow-rootfs.service
etc/systemd/system/caihong-autocharge.service
etc/systemd/system/caihong-auto-brightness.service
etc/systemd/system/caihong-bluetooth-autostart.service
etc/systemd/system/seatd.service.d/10-caihong-run-writable.conf
usr/lib/systemd/system/bluetooth.service.d/10-caihong-report-map.conf
usr/libexec/caihong-platform/bluetoothd
etc/systemd/system/caihong-hardware-mac.service
etc/systemd/system/caihong-hotspot.service
etc/systemd/system/caihong-keyboard.service
etc/systemd/system/caihong-mark-boot-successful.service
etc/systemd/system/caihong-wifi-regdom.service
etc/systemd/system/caihong-pen-autoconnect.service
etc/systemd/system/caihong-pen-autoconnect.timer
etc/systemd/system/caihong-pen-charge.service
etc/systemd/system/caihong-pen-charge.timer
etc/systemd/system/caihong-pen-pair.service
etc/systemd/system/caihong-pen-pair.timer
etc/systemd/system/multi-user.target.wants/NetworkManager.service
etc/systemd/system/multi-user.target.wants/caihong-bluetooth-autostart.service
etc/systemd/system/multi-user.target.wants/caihong-hardware-mac.service
etc/systemd/system/multi-user.target.wants/caihong-adbd.service
etc/systemd/system/multi-user.target.wants/caihong-mark-boot-successful.service
etc/systemd/system/multi-user.target.wants/caihong-ssc.service
etc/systemd/system/multi-user.target.wants/caihong-wifi-regdom.service
etc/systemd/system/multi-user.target.wants/caihong-auto-brightness.service
etc/systemd/system/multi-user.target.wants/sshd.service
etc/systemd/system/multi-user.target.wants/seatd.service
etc/systemd/system/display-manager.service
etc/systemd/system/timers.target.wants/caihong-pen-autoconnect.timer
etc/systemd/system/timers.target.wants/caihong-pen-charge.timer
etc/systemd/system/timers.target.wants/caihong-pen-pair.timer
usr/local/libexec/caihong-nvram-mac
usr/local/sbin/caihong-npu-info
usr/local/sbin/caihong-bluetooth-autostart
usr/local/sbin/caihong-hardware-mac
usr/local/sbin/caihong-adbd-gadget
usr/local/sbin/caihong-adbd-run
usr/local/libexec/caihong-adbd-serial
usr/local/sbin/caihong-hotspot
usr/local/sbin/caihong-flashlight
usr/local/sbin/caihong-mark-boot-successful
usr/local/sbin/caihong-pen-autoconnect
usr/local/sbin/caihong-pen-charge
usr/local/sbin/caihong-pen-pair
usr/local/sbin/caihong-slot
usr/local/sbin/caihong-autocharge
usr/local/sbin/caihong-wifi-regdom
usr/local/sbin/caihong-auto-brightness
usr/local/sbin/caihong-droidloom
usr/local/sbin/qbootctl
usr/local/bin/caihong-denial-session
usr/local/bin/caihong-control
usr/share/applications/caihong-control.desktop
usr/share/applications/caihong-switch-to-android.desktop
usr/lib/dri/qcom_drv_video.so
usr/lib/dri/msm_drv_video.so
usr/lib/libcamera.so.0.7
usr/lib/gstreamer-1.0/libgstlibcamera.so
usr/lib/power-profiles-daemon
usr/lib/libcdsprpc.so.1
usr/lib/linux-caihong/boot-linux.img
usr/lib/linux-caihong/boot-userdata.img
usr/lib/linux-caihong/install-current-slot
usr/lib/linux-caihong/kernel-release
usr/lib/firmware/qcom/sm8650/Oneplus/caihong/vpu33_4v.mbn
usr/lib/systemd/system/rtkit-daemon.service'

for relative in $required_paths; do
	if [ ! -e "$target/$relative" ] && [ ! -L "$target/$relative" ]; then
		echo "missing required Denial rootfs path: $relative" >&2
		exit 1
	fi
done

forbidden_paths='usr/bin/plasma-camera
usr/bin/caihong-toolbox
usr/local/sbin/caihong-fix-kwin-brightness
usr/local/sbin/caihong-clean-pogo-kde
usr/local/sbin/caihong-display-input
usr/local/sbin/caihong-flashlight-panel
usr/share/plasma
etc/systemd/system/caihong-fix-kwin-brightness.service
etc/systemd/system/caihong-clean-pogo-kde.service'

for relative in $forbidden_paths; do
	if [ -e "$target/$relative" ] || [ -L "$target/$relative" ]; then
		echo "unexpected KDE/display-manager remnant in Denial rootfs: $relative" >&2
		exit 1
	fi
done

dm_target=$(readlink -- "$target/etc/systemd/system/display-manager.service" 2>/dev/null || true)
case "$dm_target" in
	*/greetd.service) ;;
	*)
		echo "display-manager.service does not point to greetd.service: ${dm_target:-unset}" >&2
		exit 1
		;;
esac

grep -qx 'DENIAL_SHELL_PROFILE=mobile' "$target/etc/denial/caihong-session.env" || {
	echo "Denial rootfs must default DENIAL_SHELL_PROFILE=mobile" >&2
	exit 1
}
grep -q '/usr/local/bin/caihong-denial-session' "$target/etc/greetd/config.toml" || {
	echo "Denial greetd config must launch /usr/local/bin/caihong-denial-session" >&2
	exit 1
}
grep -qx 'ReadWritePaths=/run' "$target/etc/systemd/system/seatd.service.d/10-caihong-run-writable.conf" || {
	echo "Denial rootfs must let seatd write to /run: its unit sets ProtectSystem=strict" >&2
	exit 1
}
if grep -qx 'DisableSandboxFilesystem' "$target/etc/pacman.conf"; then
	echo "Denial pacman.conf must not hardcode DisableSandboxFilesystem now that Landlock is enabled" >&2
	exit 1
fi
grep -qx '\[denial\]' "$target/etc/pacman.conf" || {
	echo "Denial pacman.conf is missing [denial] repository" >&2
	exit 1
}
if grep -qx '\[droidloom\]' "$target/etc/pacman.conf"; then
	echo "Denial pacman.conf must not pre-enable [droidloom] in the base rootfs" >&2
	exit 1
fi

if command -v chroot >/dev/null 2>&1 &&
	{ [ "$(uname -m)" = aarch64 ] || [ "$(uname -m)" = arm64 ]; }; then
	for pkg in denial denial-flutter-engine greetd seatd vulkan-freedreno \
		caihong-platform-denial linux-caihong rtkit wireless-regdb foot firefox; do
		chroot "$target" pacman -Qq "$pkg" >/dev/null || {
			echo "required Denial package missing from pacman DB: $pkg" >&2
			exit 1
		}
	done
	for forbidden_pkg in linux-aarch64 plasma-login-manager sddm sddm-kcm pyside6; do
		installed=$(chroot "$target" pacman -Qq "$forbidden_pkg" 2>/dev/null || true)
		if [ "$installed" = "$forbidden_pkg" ]; then
			echo "forbidden package present in Denial rootfs: $forbidden_pkg" >&2
			exit 1
		fi
	done
	forbidden_prefixed=$(chroot "$target" pacman -Qq | grep -E '^(plasma-|kwin|kf6-|kirigami|droidloom-)' || true)
	if [ -n "$forbidden_prefixed" ]; then
		echo "forbidden KDE or preinstalled Droidloom packages present in Denial rootfs:" >&2
		printf '%s\n' "$forbidden_prefixed" >&2
		exit 1
	fi
fi

(
	cd "$project_dir/firmware"
	awk '$2 != "./regulatory.db" && $2 != "./regulatory.db.p7s"' SHA256SUMS |
	while read -r expected file; do
		clean=${file#./}
		actual=$(sha256sum "$target/usr/lib/firmware/$clean" | awk '{ print $1 }')
		if [ "$actual" != "$expected" ]; then
			echo "firmware checksum mismatch in Denial rootfs: $clean" >&2
			exit 1
		fi
	done
)

echo "verified Caihong Denial rootfs: $target"
