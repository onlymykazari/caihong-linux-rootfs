#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
#
# Build BlueZ 5.88 with the HoG long Report Map fix into the common platform
# package stage. The source is patched in a disposable copy and built inside
# the prepared AArch64 build root so images and updates use one binary.
set -Eeuo pipefail
CDPATH=

project_dir=$(cd -- "$(dirname -- "$0")/.." && pwd)
stage=${1:-}
build_root=${CAIHONG_BUILD_ROOT:-}
source_tree=$project_dir/external/bluez
patch_file=$project_dir/packaging/bluez/0001-hog-accept-report-maps-longer-than-512-bytes.patch

if [[ -z $stage || ! -d $stage ]]; then
	echo "usage: $0 STAGE_DIR" >&2
	exit 2
fi
stage=$(cd -- "$stage" && pwd)
case $stage in
	/|/boot|/home|/usr|/var)
		echo "refusing unsafe stage directory: $stage" >&2
		exit 1
		;;
esac
if [[ -z $build_root || ! -d $build_root ]]; then
	echo "CAIHONG_BUILD_ROOT must point to a prepared AArch64 build root" >&2
	exit 1
fi
build_root=$(cd -- "$build_root" && pwd)
[[ -f $source_tree/configure.ac ]] || {
	echo "missing BlueZ source; run scripts/checkout-dependencies.sh" >&2
	exit 1
}
[[ -f $patch_file ]] || {
	echo "missing BlueZ patch: $patch_file" >&2
	exit 1
}
for tool in chroot git patch rsync; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "missing host tool: $tool" >&2
		exit 1
	}
done

work_dir=$(mktemp -d "$project_dir/build/caihong-bluez-stage.XXXXXX")
source_copy=$work_dir/source
cleanup()
{
	rm -rf -- "$work_dir"
}
trap cleanup EXIT HUP INT TERM

mkdir -p "$source_copy"
rsync -aHAX --numeric-ids --exclude=.git --exclude=build \
	"$source_tree/" "$source_copy/"
patch -d "$source_copy" -Np1 --batch -i "$patch_file"

install -d -m 0755 "$build_root/var/tmp"
rm -rf -- "$build_root/var/tmp/caihong-bluez-src"
rsync -aHAX --numeric-ids "$source_copy/" "$build_root/var/tmp/caihong-bluez-src/"

chroot_env=(/usr/bin/env -i HOME=/root LANG=C
	PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin)
jobs=$(nproc 2>/dev/null || echo 1)

chroot "$build_root" "${chroot_env[@]}" /bin/sh -c '
	cd /var/tmp/caihong-bluez-src
	autoreconf -vfi
' >/dev/null
chroot "$build_root" "${chroot_env[@]}" /bin/sh -c '
	cd /var/tmp/caihong-bluez-src
	./configure \
		--prefix=/usr \
		--mandir=/usr/share/man \
		--sysconfdir=/etc \
		--localstatedir=/var \
		--libexecdir=/usr/lib \
		--with-dbusconfdir=/usr/share \
		--enable-midi \
		--enable-sixaxis \
		--enable-experimental \
		--enable-datafiles \
		--disable-mesh \
		--disable-obex \
		--disable-cups \
		--disable-manpages \
		--disable-btpclient
' >/dev/null
# shellcheck disable=SC2016 # $1 expands inside the chroot shell from "$jobs".
chroot "$build_root" "${chroot_env[@]}" /bin/sh -c '
	cd /var/tmp/caihong-bluez-src
	make -j"$1" src/builtin.h
	make -j"$1" src/bluetoothd
' sh "$jobs" >/dev/null

daemon=$build_root/var/tmp/caihong-bluez-src/src/bluetoothd
[[ -x $daemon ]] || {
	echo "BlueZ build is missing src/bluetoothd" >&2
	exit 1
}
grep -aq 'LongReportMap' "$daemon" || {
	echo "bluetoothd was built without the long Report Map fix" >&2
	exit 1
}

install -D -m 0755 "$daemon" "$stage/usr/libexec/caihong-platform/bluetoothd"
install -d -m 0755 "$stage/usr/share/caihong"
if [[ -d $source_tree/.git ]]; then
	source_commit=$(git -C "$source_tree" rev-parse --verify HEAD)
else
	source_commit=$(sed -n 's/^BLUEZ_COMMIT=//p' \
		"$project_dir/build/dependencies.resolved.env" 2>/dev/null | tail -n 1)
fi
{
	printf 'bluez_version=5.88\n'
	if [[ -n ${source_commit:-} ]]; then
		printf 'source_commit=%s\n' "$source_commit"
	fi
} > "$stage/usr/share/caihong/bluez-build-info"
chmod 0644 "$stage/usr/share/caihong/bluez-build-info"

rm -rf -- "$build_root/var/tmp/caihong-bluez-src"
echo "BlueZ bluetoothd staged for the platform package"
