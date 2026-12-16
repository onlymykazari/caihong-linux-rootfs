#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Preserve DisableSandboxFilesystem when Omarchy refreshes pacman.conf on
# kernels without CONFIG_SECURITY_LANDLOCK.
if [ -x /usr/local/sbin/caihong-ensure-pacman-sandbox ]; then
	/usr/local/sbin/caihong-ensure-pacman-sandbox
fi
