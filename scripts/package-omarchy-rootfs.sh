#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a flashable OnePlus Pad Pro / Pad 2 (caihong) Omarchy 4 (aarch64) rootfs
# image using the same linux-caihong and caihong-platform-omarchy packages used
# for incremental updates.
set -Eeuo pipefail
CDPATH=

project_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
# shellcheck source=../config/omarchy.env
# shellcheck disable=SC1091
source "$project_dir/config/omarchy.env"

output=${1:-"$project_dir/caihong-omarchy-rootfs.img"}
source_archive=${2:-"$project_dir/downloads/ArchLinuxARM-aarch64-latest.tar.gz"}
module_tree=${MODULE_TREE:-"$project_dir/modules-current"}
arch_bootstrap_mirror=${ARCHLINUXARM_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/archlinuxarm}
arch_bootstrap_mirror=${arch_bootstrap_mirror%/}
omarchy_arm_mirror=${OMARCHY_ARM_MIRROR:-https://arm-stable-mirror.omarchy.org}
omarchy_arm_mirror=${omarchy_arm_mirror%/}
omarchy_pkgs_url=${OMARCHY_PKGS_URL:-https://pkgs.omarchy.org/stable/\$arch}
omarchy_user=${OMARCHY_USER:-alarm}
package_cache=${PACKAGE_CACHE:-"$project_dir/build/omarchy-pacman-cache"}
ssc_bundle=${SSC_BUNDLE:-"$project_dir/firmware-assets/caihong-ssc"}
platform_package=${CAIHONG_PLATFORM_PACKAGE:-}
output_format=${OUTPUT_FORMAT:-ext4}
image_size_gib=${IMAGE_SIZE_GIB:-}
image_min_free_mib=${IMAGE_MIN_FREE_MIB:-2048}
image_slack_percent=${IMAGE_SLACK_PERCENT:-25}
sparse_image=${SPARSE_IMAGE:-1}
image_populator=${IMAGE_POPULATOR:-mount}
zstd_level=${ZSTD_LEVEL:-10}
chroot_tool=${CHROOT_TOOL:-arch-chroot}
use_proxy=${USE_PROXY:-1}
case $(uname -m) in
	aarch64|arm64) native_aarch64=1 ;;
	*) native_aarch64=0 ;;
esac
cpu_count=$(nproc)
if (( cpu_count > 1 )); then
	zstd_threads_default=$((cpu_count - 1))
else
	zstd_threads_default=1
fi
zstd_threads=${ZSTD_THREADS:-$zstd_threads_default}

if [[ ! -d $module_tree/lib/modules ]]; then
	echo "module tree not found: $module_tree/lib/modules" >&2
	exit 1
fi
module_releases=()
for candidate in "$module_tree"/lib/modules/*; do
	[[ -d $candidate ]] || continue
	module_releases+=("${candidate##*/}")
done
if (( ${#module_releases[@]} != 1 )); then
	echo "expected exactly one kernel release below $module_tree/lib/modules" >&2
	exit 1
fi
kernel_release=${module_releases[0]}
kernel_package=${KERNEL_PACKAGE:-}
if [[ -z $kernel_package && -f $project_dir/release/LINUX_CAIHONG_PACKAGE ]]; then
	kernel_package=$project_dir/release/$(<"$project_dir/release/LINUX_CAIHONG_PACKAGE")
fi
if [[ ! -f $kernel_package ]]; then
	echo "linux-caihong package not found: ${kernel_package:-unset}" >&2
	exit 1
fi
kernel_package=$(cd -- "$(dirname -- "$kernel_package")" && pwd)/${kernel_package##*/}

if [[ ! -d $ssc_bundle ]]; then
	echo "missing release SSC bundle: $ssc_bundle" >&2
	exit 1
fi
ssc_bundle=$(cd -- "$ssc_bundle" && pwd)

platform_pointer=$project_dir/release/CAIHONG_PLATFORM_PACKAGE_OMARCHY
if [[ -z $platform_package && -f $platform_pointer ]]; then
	platform_package=$project_dir/release/$(<"$platform_pointer")
fi
if [[ -n $platform_package ]]; then
	platform_package=$(cd -- "$(dirname -- "$platform_package")" && pwd)/${platform_package##*/}
	[[ -f $platform_package ]] || {
		echo "platform package not found: $platform_package" >&2
		exit 1
	}
fi
[[ -n $platform_package ]] || {
	echo "a Caihong Omarchy platform package is required to build the Omarchy rootfs" >&2
	exit 1
}
platform_distribution=$(bsdtar -xOf "$platform_package" \
	usr/share/caihong-platform/distribution)
[[ $platform_distribution == omarchy ]] || {
	echo "platform package targets $platform_distribution, expected omarchy" >&2
	exit 1
}
bsdtar -xOf "$platform_package" .PKGINFO | grep -qx 'pkgname = caihong-platform-omarchy'
[[ $(bsdtar -xOf "$platform_package" usr/share/caihong-npu/libdir) == lib ]]

# Curated Omarchy 4 ("Quattro") AArch64 desktop + Pogo-keyboard developer stack.
# Excludes x86_64-only packages, PC/UEFI bootloaders (limine, systemd-ukify,
# systemd-stub-omarchy, omarchy-boot-secure, kernel-modules-hook), generic
# Qualcomm laptop firmware extractors, and omarchy-power-profiles-daemon (which
# targets cppc_cpufreq rather than Caihong's qcom_cpufreq patch).
packages=(
	omarchy
	omarchy-settings
	omarchy-keyring
	omarchy-themes-backgrounds
	omarchy-themes-intros
	omarchy-themes-loops
	omarchy-hyprland-titlebars
	omarchy-nvim
	omarchy-chromium-bin
	omarchy-screensaver
	owe
	base-devel
	bash-completion
	git
	neovim
	tmux
	lazygit
	ripgrep
	fd
	fzf
	bat
	eza
	zoxide
	btop
	starship
	jq
	gum
	docker
	docker-buildx
	docker-compose
	mise-bin
	uv
	nodejs
	python
	python-gobject
	yay
	less
	man-db
	rsync
	unzip
	sudo
	openssh
	android-tools
	usbutils
	pciutils
	i2c-tools
	ethtool
	evtest
	strace
	lsof
	tcpdump
	e2fsprogs
	dosfstools
	exfatprogs
	zram-generator
	ufw
	avahi
	nss-mdns
	networkmanager
	wpa_supplicant
	hostapd
	dnsmasq
	nftables
	iw
	iproute2
	wireless-regdb
	bluez
	bluez-tools
	bluez-utils
	udisks2
	polkit
	upower
	rtkit
	greetd
	seatd
	hyprland
	hyprland-guiutils
	hyprland-preview-share-picker
	hyprpicker
	hyprsunset
	quickshell
	uwsm
	sway
	wlroots0.20
	qtengine
	qt6-base
	qt6-declarative
	qt6-imageformats
	qt6-multimedia
	qt6-svg
	qt6-wayland
	gnome-themes-extra
	imagemagick
	expac
	socat
	xorg-xrandr
	xdg-desktop-portal-gtk
	xdg-desktop-portal-hyprland
	xdg-terminal-exec
	xdg-user-dirs
	xorg-xwayland
	mesa
	mesa-utils
	vulkan-freedreno
	vulkan-tools
	foot
	grim
	slurp
	wl-clipboard
	wtype
	brightnessctl
	pamixer
	pipewire
	pipewire-audio
	pipewire-pulse
	pipewire-jack
	pipewire-libcamera
	wireplumber
	gst-plugin-pipewire
	alsa-utils
	alsa-ucm-conf
	ffmpeg
	ffmpegthumbnailer
	v4l-utils
	iio-sensor-proxy
	libva
	libdrm
	libgudev
	exiv2
	libyaml
	libevent
	libjpeg-turbo
	libtiff
	gnutls
	gstreamer
	gst-plugins-base
	libqmi
	libqrtr-glib
	protobuf-c
	libunwind
	fcitx5
	fcitx5-chinese-addons
	fcitx5-gtk
	fcitx5-qt
	noto-fonts
	noto-fonts-cjk-vf
	noto-fonts-emoji
	ttf-jetbrains-mono-nerd-basic
	woff2-font-awesome
)

# Android boot v2 owns the kernel and DTB; caihong-platform-omarchy owns all
# device firmware.
unwanted_boot_packages=(
	linux-aarch64
	linux-aarch64-headers
	linux-firmware
	linux-firmware-amd
	linux-firmware-amdgpu
	linux-firmware-atheros
	linux-firmware-broadcom
	linux-firmware-cirrus
	linux-firmware-intel
	linux-firmware-mediatek
	linux-firmware-nvidia
	linux-firmware-other
	linux-firmware-qcom
	linux-firmware-radeon
	linux-firmware-realtek
	linux-firmware-ti
	linux-firmware-whence
	omarchy-boot-secure
	kernel-modules-hook
	qcom-firmware-extract
	systemd-ukify
	systemd-stub-omarchy
)

if [[ -n ${EXTRA_PACKAGES:-} ]]; then
	read -r -a extra_packages <<< "$EXTRA_PACKAGES"
	packages+=("${extra_packages[@]}")
fi

if [[ $use_proxy != 0 && $use_proxy != 1 ]]; then
	echo "USE_PROXY must be 0 or 1" >&2
	exit 1
fi
if (( EUID != 0 )); then
	echo "run as root so ownership, ACLs and xattrs are preserved" >&2
	exit 1
fi

required_tools=("$chroot_tool" bsdtar curl mount mountpoint nproc rsync sha256sum umount)
if (( ! native_aarch64 )); then
	required_tools+=(qemu-aarch64-static)
fi
for tool in "${required_tools[@]}"; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "missing host tool: $tool" >&2
		exit 1
	fi
done

case "$output_format" in
	ext4)
		for tool in blkid du e2fsck img2simg mkfs.ext4 rsync truncate; do
			if ! command -v "$tool" >/dev/null 2>&1; then
				echo "missing host tool: $tool" >&2
				exit 1
			fi
		done
		case "$image_populator" in
			mount|mke2fs) ;;
			e2fsdroid)
				command -v e2fsdroid >/dev/null 2>&1 || {
					echo "missing host tool: e2fsdroid" >&2
					exit 1
				}
				;;
			*)
				echo "IMAGE_POPULATOR must be mount, mke2fs or e2fsdroid" >&2
				exit 1
				;;
		esac
		;;
	tar)
		command -v zstd >/dev/null 2>&1 || {
			echo "missing host tool: zstd" >&2
			exit 1
		}
		;;
	*)
		echo "OUTPUT_FORMAT must be ext4 or tar" >&2
		exit 1
		;;
esac

output_dir=$(dirname -- "$output")
mkdir -p "$output_dir" "$project_dir/build" "$project_dir/downloads"
output_dir=$(cd -- "$output_dir" && pwd)
output="$output_dir/$(basename -- "$output")"
temporary="$output.part"

if [[ -e $output || -e $temporary ]]; then
	if [[ ${FORCE:-0} != 1 ]]; then
		echo "refusing to overwrite existing output: $output" >&2
		echo "set FORCE=1 to replace it, or choose another output path" >&2
		exit 1
	fi
	rm -f -- "$output" "$temporary"
fi

work_dir=$(mktemp -d "$project_dir/build/omarchy-package.XXXXXX")
rootfs="$work_dir/rootfs"
image_mount="$work_dir/image-mount"
mkdir -p "$rootfs"
rootfs_mounted=0
image_mounted=0

unmount_image()
{
	if (( image_mounted )) && mountpoint -q "$image_mount"; then
		if ! umount "$image_mount"; then
			return 1
		fi
	fi
	image_mounted=0
}

unmount_rootfs()
{
	if (( rootfs_mounted )); then
		for api_directory in run sys proc dev; do
			if mountpoint -q "$rootfs/$api_directory"; then
				umount --lazy "$rootfs/$api_directory" || return 1
			fi
		done
		if mountpoint -q "$rootfs"; then
			umount --lazy "$rootfs" || return 1
		fi
		for api_directory in run sys proc dev; do
			mountpoint -q "$rootfs/$api_directory" && return 1
		done
		mountpoint -q "$rootfs" && return 1
	fi
	rootfs_mounted=0
}

save_package_cache()
{
	local source="$rootfs/var/cache/pacman/pkg"
	[[ -d $source ]] || return 0
	mkdir -p "$package_cache"
	rsync -a --include='*.pkg.tar.*' --exclude='*' "$source/" "$package_cache/"
}

cleanup()
{
	status=$?
	trap - EXIT HUP INT TERM
	if ! save_package_cache; then
		echo "warning: failed to preserve the Omarchy pacman package cache" >&2
	fi
	if ! unmount_image; then
		echo "failed to unmount temporary ext4 image: $image_mount" >&2
		rm -f -- "$temporary"
		exit 1
	fi
	if ! unmount_rootfs; then
		echo "failed to unmount temporary rootfs: $rootfs" >&2
		rm -f -- "$temporary"
		exit 1
	fi
	rm -f -- "$temporary"
	rm -rf -- "$work_dir"
	exit "$status"
}
trap cleanup EXIT HUP INT TERM

echo "populating base Arch Linux ARM rootfs using Omarchy's AArch64 snapshot mirror"
ALLOW_DIRECTORY=1 \
	ARCHLINUXARM_MIRROR="$arch_bootstrap_mirror" \
	PACMAN_SERVER="$omarchy_arm_mirror/\$arch/\$repo" \
	ROOTFS_DISTRIBUTION_NAME="Omarchy AArch64" \
	ROOT_SPEC=LABEL=linux \
	ROOT_FSTYPE=ext4 \
	MODULE_TREE="$module_tree" \
	INSTALL_KERNEL_MODULES=0 \
	"$project_dir/scripts/build-archlinuxarm-rootfs.sh" \
	"$rootfs" "$source_archive"

write_omarchy_pacman_conf()
{
	local omarchy_siglevel=$1
	cat > "$rootfs/etc/pacman.conf" <<EOF
[options]
Color
ILoveCandy
VerbosePkgLists
HoldPkg = pacman glibc
Architecture = aarch64
CheckSpace
ParallelDownloads = 5
DownloadUser = alpm
DisableSandboxFilesystem
SigLevel = Required DatabaseOptional
LocalFileSigLevel = Optional

[omarchy]
SigLevel = $omarchy_siglevel
Server = $omarchy_pkgs_url

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

[alarm]
Include = /etc/pacman.d/mirrorlist
EOF
}

resolver_saved=0
if [[ -e $rootfs/etc/resolv.conf || -L $rootfs/etc/resolv.conf ]]; then
	cp -a --no-dereference "$rootfs/etc/resolv.conf" "$work_dir/resolv.conf.original"
	resolver_saved=1
fi
rm -f -- "$rootfs/etc/resolv.conf"
cp -L -- /etc/resolv.conf "$rootfs/etc/resolv.conf"

mount --bind "$rootfs" "$rootfs"
rootfs_mounted=1
mount --make-private "$rootfs"
if [[ $chroot_tool == chroot ]]; then
	for api_directory in dev proc sys; do
		mount --bind "/$api_directory" "$rootfs/$api_directory"
		mount --make-private "$rootfs/$api_directory"
	done
	mount -t tmpfs -o mode=0755,nosuid,nodev tmpfs "$rootfs/run"
fi

if (( ! native_aarch64 )); then
	install -D -m 0755 "$(command -v qemu-aarch64-static)" \
		"$rootfs/usr/bin/qemu-aarch64-static"
fi
"$chroot_tool" "$rootfs" /usr/bin/true

chroot_env=(/usr/bin/env -i HOME=/root LANG=C
	PATH=/usr/local/sbin:/usr/local/bin:/usr/bin SYSTEMD_OFFLINE=1)
if [[ $use_proxy == 1 ]]; then
	for variable in http_proxy https_proxy ftp_proxy all_proxy no_proxy \
		HTTP_PROXY HTTPS_PROXY FTP_PROXY ALL_PROXY NO_PROXY; do
		if [[ -n ${!variable:-} ]]; then
			chroot_env+=("$variable=${!variable}")
		fi
	done
fi

echo "initializing Arch Linux ARM and Omarchy package keyrings"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" pacman-key --init
"$chroot_tool" "$rootfs" "${chroot_env[@]}" pacman-key --populate archlinuxarm

# Bootstrap omarchy-keyring first so subsequent package installs verify Omarchy signatures.
write_omarchy_pacman_conf "Optional TrustAll"
if [[ -d $package_cache ]]; then
	rsync -a --include='*.pkg.tar.*' --exclude='*' \
		"$package_cache/" "$rootfs/var/cache/pacman/pkg/"
fi
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	pacman -Sy --disable-sandbox --noconfirm --needed omarchy-keyring
"$chroot_tool" "$rootfs" "${chroot_env[@]}" pacman-key --populate omarchy
write_omarchy_pacman_conf "Required DatabaseOptional"

echo "removing boot-owned kernel and generic firmware packages"
for package in "${unwanted_boot_packages[@]}"; do
	if "$chroot_tool" "$rootfs" "${chroot_env[@]}" \
		pacman -Qq "$package" >/dev/null 2>&1; then
		"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
			pacman -R --noconfirm "$package"
	fi
done
rm -rf -- "$rootfs/boot/caihong"

echo "installing Omarchy 4 AArch64 desktop and developer stack"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	pacman -Syu --disable-sandbox --noconfirm --needed \
	--overwrite 'usr/share/alsa/ucm2/conf.d/sm8650/SM8650-MTP.conf' \
	"${packages[@]}"
save_package_cache
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	pacman -Scc --disable-sandbox --noconfirm

# Replace stock libcamera / power-profiles-daemon with Caihong's patched builds.
for package in libcamera libcamera-ipa libcamera-tools gst-plugin-libcamera \
	power-profiles-daemon omarchy-power-profiles-daemon; do
	if "$chroot_tool" "$rootfs" "${chroot_env[@]}" \
		pacman -Qq "$package" >/dev/null 2>&1; then
		"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
			pacman -Rdd --noconfirm "$package"
	fi
done

echo "configuring locale and Asia/Shanghai timezone"
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$rootfs/etc/locale.gen"
if ! grep -qx 'en_US.UTF-8 UTF-8' "$rootfs/etc/locale.gen"; then
	printf 'en_US.UTF-8 UTF-8\n' >> "$rootfs/etc/locale.gen"
fi
"$chroot_tool" "$rootfs" "${chroot_env[@]}" locale-gen
printf 'LANG=en_US.UTF-8\n' > "$rootfs/etc/locale.conf"
ln -sfn /usr/share/zoneinfo/Asia/Shanghai "$rootfs/etc/localtime"

for package in "${unwanted_boot_packages[@]}"; do
	if "$chroot_tool" "$rootfs" "${chroot_env[@]}" \
		pacman -Qq "$package" >/dev/null 2>&1; then
		echo "unwanted package was installed: $package" >&2
		exit 1
	fi
done

echo "installing packaged Caihong Omarchy platform payload"
install -d -m 0755 "$rootfs/tmp/caihong-packages"
install -m 0644 "$platform_package" \
	"$rootfs/tmp/caihong-packages/${platform_package##*/}"
install -d -m 0755 "$rootfs/run/caihong"
touch "$rootfs/run/caihong/offline-rootfs-build"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	env CAIHONG_PLATFORM_IMAGE_BUILD=1 \
	pacman -U --noconfirm "/tmp/caihong-packages/${platform_package##*/}"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" pacman -Q caihong-platform-omarchy

for path in \
	usr/lib/dri/qcom_drv_video.so \
	usr/lib/dri/msm_drv_video.so \
	usr/bin/cam \
	usr/bin/qcam \
	usr/lib/libcamera.so.0.7 \
	usr/lib/gstreamer-1.0/libgstlibcamera.so \
	usr/lib/power-profiles-daemon \
	usr/local/sbin/qbootctl \
	usr/local/sbin/caihong-wifi-regdom \
	usr/local/sbin/caihong-ensure-pacman-sandbox \
	usr/local/sbin/caihong-auto-brightness \
	usr/local/bin/caihong-control \
	etc/omarchy/caihong/monitors.lua \
	etc/omarchy/caihong/input.lua; do
	if [[ ! -e $rootfs/$path && ! -L $rootfs/$path ]]; then
		echo "Omarchy platform package did not provide /$path" >&2
		exit 1
	fi
done

echo "configuring Omarchy user ($omarchy_user), Hyprland defaults and greetd"
for group in audio input video wheel seat docker; do
	if "$chroot_tool" "$rootfs" "${chroot_env[@]}" getent group "$group" >/dev/null 2>&1; then
		"$chroot_tool" "$rootfs" "${chroot_env[@]}" usermod -aG "$group" "$omarchy_user"
	fi
done
chmod 0440 "$rootfs/etc/sudoers.d/10-alarm"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" visudo -cf /etc/sudoers

# Seed Omarchy's /etc/skel defaults into the pre-provisioned user home.
if [[ -d $rootfs/etc/skel ]]; then
	rsync -a "$rootfs/etc/skel/" "$rootfs/home/$omarchy_user/"
fi

# Wire Caihong display & Pogo keyboard Lua defaults into both /etc/skel and the user config.
wire_caihong_hypr()
{
	local target_dir=$1
	install -d -m 0755 "$target_dir/hypr" "$target_dir/omarchy/hooks/pre-refresh-pacman.d"
	install -m 0644 "$rootfs/etc/omarchy/caihong/monitors.lua" "$target_dir/hypr/monitors.lua"
	install -m 0644 "$rootfs/etc/omarchy/caihong/input.lua" "$target_dir/hypr/input.lua"
	install -m 0755 \
		"$rootfs/etc/omarchy/hooks/pre-refresh-pacman.d/10-caihong-landlock.sh" \
		"$target_dir/omarchy/hooks/pre-refresh-pacman.d/10-caihong-landlock.sh"
}
wire_caihong_hypr "$rootfs/etc/skel/.config"
wire_caihong_hypr "$rootfs/home/$omarchy_user/.config"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	chown -R "$omarchy_user:$omarchy_user" "/home/$omarchy_user"

# Configure greetd for the pre-provisioned user via Omarchy's own login helper.
omarchy_login_bin=""
if [[ -x $rootfs/usr/share/omarchy/bin/omarchy-system-login ]]; then
	omarchy_login_bin=/usr/share/omarchy/bin/omarchy-system-login
elif [[ -x $rootfs/usr/bin/omarchy-system-login ]]; then
	omarchy_login_bin=/usr/bin/omarchy-system-login
fi
if [[ -n $omarchy_login_bin ]]; then
	"$chroot_tool" "$rootfs" "${chroot_env[@]}" "$omarchy_login_bin" "$omarchy_user"
else
	echo "warning: omarchy-system-login binary not found in rootfs" >&2
fi

# Run Omarchy's offline per-user finalization so first boot lands directly in a ready desktop.
omarchy_provision_bin=""
if [[ -x $rootfs/usr/share/omarchy/bin/omarchy-provision-user ]]; then
	omarchy_provision_bin=/usr/share/omarchy/bin/omarchy-provision-user
elif [[ -x $rootfs/usr/bin/omarchy-provision-user ]]; then
	omarchy_provision_bin=/usr/bin/omarchy-provision-user
fi
if [[ -n $omarchy_provision_bin ]]; then
	if ! "$chroot_tool" "$rootfs" /usr/bin/env -i \
		HOME="/home/$omarchy_user" USER="$omarchy_user" LOGNAME="$omarchy_user" \
		LANG=en_US.UTF-8 PATH=/usr/share/omarchy/bin:/usr/local/bin:/usr/bin \
		OMARCHY_PATH=/usr/share/omarchy OMARCHY_SETUP_CONTEXT=iso-chroot \
		runuser -u "$omarchy_user" -- \
		"$omarchy_provision_bin" --first-install; then
		echo "warning: omarchy-provision-user exited non-zero inside offline chroot" >&2
	fi
	# Clear VM-only graphics toggles if the offline image was built on a VM runner.
	rm -f -- \
		"$rootfs/home/$omarchy_user/.local/state/omarchy/toggles/hypr/no-animations.lua" \
		"$rootfs/home/$omarchy_user/.local/state/omarchy/toggles/hypr/window-opaque.lua"
	# Re-apply Caihong hardware Lua defaults in case user provisioning refreshed defaults.
	wire_caihong_hypr "$rootfs/home/$omarchy_user/.config"
	"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
		chown -R "$omarchy_user:$omarchy_user" "/home/$omarchy_user/.config"
else
	echo "warning: omarchy-provision-user binary not found in rootfs" >&2
fi

echo "enabling Omarchy and Caihong systemd services"
systemctl --root="$rootfs" disable --no-reload \
	sddm.service plasmalogin.service dhcpcd.service \
	systemd-networkd.service systemd-networkd-wait-online.service \
	hostapd.service dnsmasq.service omarchy-shutdown-ramfs.timer \
	2>/dev/null || true
rm -f -- "$rootfs/etc/systemd/system/display-manager.service"
systemctl --root="$rootfs" mask NetworkManager-wait-online.service 2>/dev/null || true

for unit in \
	NetworkManager.service \
	bluetooth.service \
	power-profiles-daemon.service \
	sshd.service \
	greetd.service \
	seatd.service \
	docker.socket \
	avahi-daemon.service \
	systemd-resolved.service \
	systemd-oomd.service \
	caihong-grow-rootfs.service \
	caihong-keyboard.service \
	caihong-bluetooth-autostart.service \
	caihong-hardware-mac.service \
	caihong-mark-boot-successful.service \
	caihong-adbd.service \
	caihong-ssc.service \
	caihong-wifi-regdom.service \
	caihong-pacman-sandbox.service \
	caihong-auto-brightness.service \
	caihong-pen-autoconnect.timer \
	caihong-pen-charge.timer \
	caihong-pen-pair.timer; do
	systemctl --root="$rootfs" enable "$unit"
done
systemctl --root="$rootfs" set-default graphical.target

echo "installing linux-caihong pacman package"
install -m 0644 "$kernel_package" "$rootfs/tmp/linux-caihong.pkg.tar.zst"
rm -rf -- "$rootfs/usr/lib/modules"
install -d -m 0755 "$rootfs/run/caihong"
touch "$rootfs/run/caihong/offline-rootfs-build"
"$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	env CAIHONG_SKIP_BOOT_FLASH=1 \
	pacman -U --noconfirm /tmp/linux-caihong.pkg.tar.zst
rm -f -- "$rootfs/run/caihong/offline-rootfs-build"
if ! "$chroot_tool" "$rootfs" "${chroot_env[@]}" \
	pacman -Qq linux-caihong >/dev/null; then
	echo "linux-caihong was not registered in the Omarchy rootfs package database" >&2
	exit 1
fi
rm -f -- "$rootfs/tmp/linux-caihong.pkg.tar.zst"
rm -rf -- "$rootfs/tmp/caihong-packages"

# Guarantee DisableSandboxFilesystem survives any Omarchy pacman config update.
CAIHONG_PACMAN_CONF="$rootfs/etc/pacman.conf" \
	"$rootfs/usr/local/sbin/caihong-ensure-pacman-sandbox" --force

rm -f -- "$rootfs/usr/bin/qemu-aarch64-static"
rm -f -- "$rootfs/etc/resolv.conf"
if (( resolver_saved )); then
	cp -a --no-dereference "$work_dir/resolv.conf.original" "$rootfs/etc/resolv.conf"
fi
unmount_rootfs

"$project_dir/scripts/verify-omarchy-rootfs.sh" "$rootfs"

{
	printf 'device=caihong\n'
	printf 'architecture=aarch64\n'
	printf 'distribution=omarchy\n'
	printf 'omarchy_channel=%s\n' "$OMARCHY_CHANNEL"
	printf 'omarchy_arm_mirror=%s\n' "$omarchy_arm_mirror"
	printf 'omarchy_pkgs_url=%s\n' "$omarchy_pkgs_url"
	printf 'boot_roots=PARTLABEL=linux,PARTLABEL=userdata\n'
	printf 'boot_kernel=android-boot-v2-direct-root\n'
	printf 'kernel_release=%s\n' "$kernel_release"
	printf 'kernel_package=%s\n' "${kernel_package##*/}"
	printf 'platform_package=%s\n' "${platform_package##*/}"
	printf 'ssc_bundle_version=%s\n' "$(head -n 1 "$ssc_bundle/VERSION")"
	if [[ -f $ssc_bundle/SHA256SUMS ]]; then
		printf 'ssc_manifest_sha256=%s\n' \
			"$(sha256sum "$ssc_bundle/SHA256SUMS" | awk '{ print $1 }')"
	fi
} > "$rootfs/etc/caihong-rootfs-build-info"
chmod 0644 "$rootfs/etc/caihong-rootfs-build-info"
: > "$rootfs/etc/machine-id"

echo "creating $output"
if [[ $output_format == tar ]]; then
	bsdtar --acls --xattrs -cpf - -C "$rootfs" . \
		| zstd -T"$zstd_threads" "-$zstd_level" -o "$temporary"
	zstd -t "$temporary"
	bsdtar -tf "$temporary" >/dev/null
else
	used_bytes=$(du -sx --block-size=1 "$rootfs" | awk 'NR == 1 { print $1 }')
	percent_free=$((used_bytes * image_slack_percent / 100))
	minimum_free=$((image_min_free_mib * 1024 * 1024))
	if (( percent_free < minimum_free )); then
		free_bytes=$minimum_free
	else
		free_bytes=$percent_free
	fi
	required_bytes=$((used_bytes + free_bytes))
	if [[ -n $image_size_gib ]]; then
		image_bytes=$((image_size_gib * 1024 * 1024 * 1024))
		if (( image_bytes < required_bytes )); then
			echo "IMAGE_SIZE_GIB=$image_size_gib is too small" >&2
			exit 1
		fi
	else
		round_bytes=$((256 * 1024 * 1024))
		image_bytes=$(((required_bytes + round_bytes - 1) / round_bytes * round_bytes))
	fi

	raw_image="$work_dir/rootfs.raw.img"
	mkdir -p "$image_mount"
	truncate -s "$image_bytes" "$raw_image"
	if [[ $image_populator == mke2fs ]]; then
		mkfs.ext4 -q -F -L linux -m 0 \
			-E lazy_itable_init=0,lazy_journal_init=0 \
			-d "$rootfs" "$raw_image"
	else
		mkfs.ext4 -q -F -L linux -m 0 \
			-E lazy_itable_init=0,lazy_journal_init=0 "$raw_image"
	fi
	if [[ $image_populator == mount ]]; then
		mount -o loop "$raw_image" "$image_mount"
		image_mounted=1
		rsync -aHAX --numeric-ids "$rootfs/" "$image_mount/"
		sync -f "$image_mount"
		unmount_image
	elif [[ $image_populator == e2fsdroid ]]; then
		fs_config="$work_dir/fs_config"
		: > "$fs_config"
		while IFS= read -r -d '' relative &&
			IFS= read -r -d '' file_uid &&
			IFS= read -r -d '' file_gid &&
			IFS= read -r -d '' file_mode; do
			if [[ $relative == *[$'\t\n ']* ]]; then
				continue
			fi
			config_path=${relative:-/}
			printf '%s %s %s 0%s\n' \
				"$config_path" "$file_uid" "$file_gid" "$file_mode" \
				>> "$fs_config"
		done < <(find "$rootfs" -printf '%P\0%U\0%G\0%m\0')
		e2fsdroid -e -C "$fs_config" -a / -f "$rootfs" "$raw_image"
	fi
	e2fsck -fn "$raw_image"
	if [[ $(blkid -s LABEL -o value "$raw_image") != linux ]]; then
		echo "generated ext4 image does not have LABEL=linux" >&2
		exit 1
	fi
	if [[ $sparse_image == 1 ]]; then
		img2simg "$raw_image" "$temporary"
	else
		mv -- "$raw_image" "$temporary"
	fi
	echo "ext4 logical size: $image_bytes bytes"
fi
mv -- "$temporary" "$output"
echo "created $output"
du -h "$output"
sha256sum "$output"
