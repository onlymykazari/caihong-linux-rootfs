# bluez

Caihong ships BlueZ 5.88 with the upstream HID-over-GATT long Report Map fix
backported so the Pogo keyboard works over Bluetooth LE as well as on the pogo
pins.

## Problem

BlueZ 5.88 switched HoG to `shared/hog`, which reads characteristic values
through `bt_gatt_client`. Long reads there are capped at
`BT_ATT_MAX_VALUE_LEN` (512 bytes). The Caihong keyboard's Report Map is about
563 bytes, so only the first 512 bytes reach uHID and the kernel rejects the
truncated descriptor:

```
hid-multitouch 0005:0000:0000.0001: item fetching failed at offset 511/512
hid-multitouch 0005:0000:0000.0001: probe with driver hid-multitouch failed with error -22
```

The keyboard shows as connected, but no input device or key events appear.

## Fix

`0001-hog-accept-report-maps-longer-than-512-bytes.patch` contains the four
upstream commits merged for
[bluez/bluez#2814](https://github.com/bluez/bluez/issues/2814), backported to
the 5.88 release tag. Report Maps up to 4096 bytes are accepted when
`[Input] LongReportMap` is enabled (default `true`; disabled under `Testing`).

`scripts/checkout-dependencies.sh` pins BlueZ 5.88 into `external/bluez` and
`scripts/install-caihong-bluez-stage.sh` builds a patched `bluetoothd` inside
the prepared build root and installs it into the platform package at
`/usr/libexec/caihong-platform/bluetoothd`. A systemd drop-in at
`/usr/lib/systemd/system/bluetooth.service.d/10-caihong-report-map.conf`
starts that binary instead of the distribution's `/usr/lib/bluetooth/bluetoothd`
(or `/usr/libexec/bluetooth/bluetoothd` on Armada). The stock `bluez` package
stays installed for its libraries, tools, units and D-Bus policy.

The rootfs default `/etc/bluetooth/main.conf` also sets
`[Input] LongReportMap = true`, which both documents the requirement and
covers distributions once their stock BlueZ includes the upstream fix. The
private `bluetoothd` override can be removed from `rootfs/archlinuxarm/usr`
and the platform package once every supported distribution ships fixed BlueZ.
