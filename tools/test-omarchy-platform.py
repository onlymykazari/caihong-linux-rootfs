#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Unit and static-invariant tests for the Caihong Omarchy 4 build target."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


PROJECT = Path(__file__).resolve().parents[1]
PACMAN_SANDBOX = PROJECT / "rootfs/omarchy/usr/local/sbin/caihong-ensure-pacman-sandbox"
WIFI_REGDOM = PROJECT / "rootfs/archlinuxarm/usr/local/sbin/caihong-wifi-regdom"
AUTO_BRIGHTNESS = PROJECT / "rootfs/omarchy/usr/local/sbin/caihong-auto-brightness"
CAIHONG_SLOT = PROJECT / "rootfs/archlinuxarm/usr/local/sbin/caihong-slot"
MARK_BOOT = PROJECT / "rootfs/archlinuxarm/usr/local/sbin/caihong-mark-boot-successful"
CAIHONG_CONTROL = PROJECT / "rootfs/omarchy/usr/local/bin/caihong-control"
PACKAGER = (PROJECT / "scripts/package-omarchy-rootfs.sh").read_text()
VERIFIER = (PROJECT / "scripts/verify-omarchy-rootfs.sh").read_text()
PLATFORM_PY = (PROJECT / "scripts/package-caihong-platform.py").read_text()


def load_auto_brightness():
    loader = importlib.machinery.SourceFileLoader("caihong_auto_brightness", str(AUTO_BRIGHTNESS))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


class OmarchyHelperTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="caihong-omarchy-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)

    def test_ensure_pacman_sandbox_injects_when_landlock_absent(self):
        conf = self.work / "pacman.conf"
        conf.write_text("[options]\nArchitecture = aarch64\n[omarchy]\n")
        lsm = self.work / "lsm"
        lsm.write_text("capability,yama,bpf\n")

        env = dict(os.environ, CAIHONG_PACMAN_CONF=str(conf), CAIHONG_SECURITY_LSM=str(lsm))
        result = subprocess.run(["sh", str(PACMAN_SANDBOX)], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = conf.read_text().splitlines()
        self.assertEqual(lines.count("DisableSandboxFilesystem"), 1)
        self.assertEqual(lines[1], "DisableSandboxFilesystem")

        # Idempotent on repeated invocation.
        result2 = subprocess.run(["sh", str(PACMAN_SANDBOX)], env=env, text=True, capture_output=True)
        self.assertEqual(result2.returncode, 0, result2.stderr)
        self.assertEqual(conf.read_text().splitlines().count("DisableSandboxFilesystem"), 1)

    def test_ensure_pacman_sandbox_strips_override_when_landlock_enabled_unless_forced(self):
        conf = self.work / "pacman.conf"
        conf.write_text("[options]\nArchitecture = aarch64\n")
        lsm = self.work / "lsm"
        lsm.write_text("capability,landlock,yama\n")

        env = dict(os.environ, CAIHONG_PACMAN_CONF=str(conf), CAIHONG_SECURITY_LSM=str(lsm))
        result = subprocess.run(["sh", str(PACMAN_SANDBOX)], env=env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("DisableSandboxFilesystem", conf.read_text())

        conf.write_text("[options]\nDisableSandboxFilesystem\nArchitecture = aarch64\n")
        stripped = subprocess.run(["sh", str(PACMAN_SANDBOX)], env=env, text=True, capture_output=True)
        self.assertEqual(stripped.returncode, 0, stripped.stderr)
        self.assertEqual(conf.read_text(), "[options]\nArchitecture = aarch64\n")

        forced = subprocess.run(
            ["sh", str(PACMAN_SANDBOX), "--force"], env=env, text=True, capture_output=True
        )
        self.assertEqual(forced.returncode, 0, forced.stderr)
        self.assertIn("DisableSandboxFilesystem", conf.read_text())

    def test_verify_caihong_release_enforces_landlock_and_lsm(self):
        spec = importlib.util.spec_from_file_location(
            "verify_caihong_release", str(PROJECT / "scripts/verify-caihong-release.py")
        )
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        for req in ("CONFIG_SECURITY=y", "CONFIG_SECURITYFS=y", "CONFIG_SECURITY_LANDLOCK=y"):
            self.assertIn(req, mod.REQUIRED_CONFIGS)

        kernel = b"Linux version 7.3.0-caihong\0" + b"SQE_FW" + b"GMU_FW"
        dtb = b"DTB_DATA"
        page_size = 4096
        cmdline = b"console=tty0 rw root=PARTLABEL=linux rootfstype=ext4 rootwait"
        header = bytearray(page_size)
        header[0:8] = b"ANDROID!"
        import struct
        struct.pack_into("<I", header, 8, len(kernel))
        struct.pack_into("<I", header, 36, page_size)
        struct.pack_into("<I", header, 40, 2)
        struct.pack_into("<I", header, 1644, 1660)
        struct.pack_into("<I", header, 1648, len(dtb))
        header[64 : 64 + len(cmdline)] = cmdline

        def pad(data: bytes) -> bytes:
            rem = len(data) % page_size
            return data + (b"\0" * (page_size - rem) if rem else b"")

        boot_bytes = bytes(header) + pad(kernel) + pad(dtb)
        boot_img = self.work / "boot.img"
        boot_img.write_bytes(boot_bytes)
        kernel_file = self.work / "Image"
        kernel_file.write_bytes(kernel)
        dtb_file = self.work / "board.dtb"
        dtb_file.write_bytes(dtb)

        fw_dir = self.work / "fw"
        (fw_dir / "qcom").mkdir(parents=True)
        (fw_dir / "qcom/gen70900_sqe.fw").write_bytes(b"SQE_FW")
        (fw_dir / "qcom/gmu_gen70900.bin").write_bytes(b"GMU_FW")

        mod_root = self.work / "mods/lib/modules/7.3.0-caihong"
        mod_root.mkdir(parents=True)
        for m in mod.REQUIRED_MODULES:
            (mod_root / f"{m}.ko").write_bytes(b"vermagic=7.3.0-caihong")
        (mod_root / "modules.builtin").write_text(
            "".join(f"kernel/{m}.ko\n" for m in mod.REQUIRED_MODULES_OR_BUILTIN)
        )

        cfg_ok = self.work / "config.ok"
        cfg_ok.write_text(
            "\n".join(mod.REQUIRED_CONFIGS)
            + "\nCONFIG_RUST=y\nCONFIG_ANDROID_BINDER_IPC_RUST=y\n"
            + 'CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"\n'
        )
        cfg_no_lsm = self.work / "config.nolsm"
        cfg_no_lsm.write_text(
            "\n".join(mod.REQUIRED_CONFIGS)
            + "\nCONFIG_RUST=y\nCONFIG_ANDROID_BINDER_IPC_RUST=y\n"
            + 'CONFIG_LSM="lockdown,yama,bpf"\n'
        )

        common = [
            "python3",
            str(PROJECT / "scripts/verify-caihong-release.py"),
            str(boot_img),
            "--kernel", str(kernel_file),
            "--dtb", str(dtb_file),
            "--module-tree", str(self.work / "mods"),
            "--firmware-dir", str(fw_dir),
            "--root-partlabel", "linux",
            "--manifest", str(self.work / "manifest.json"),
        ]
        ok_res = subprocess.run(common + ["--config", str(cfg_ok)], text=True, capture_output=True)
        self.assertEqual(ok_res.returncode, 0, ok_res.stderr)

        bad_res = subprocess.run(common + ["--config", str(cfg_no_lsm)], text=True, capture_output=True)
        self.assertNotEqual(bad_res.returncode, 0)
        self.assertIn("CONFIG_LSM", bad_res.stderr)

    def test_wifi_regdom_reads_config_and_rejects_invalid_values(self):
        bin_dir = self.work / "bin"
        bin_dir.mkdir()
        log = self.work / "iw.log"
        iw = bin_dir / "iw"
        iw.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n')
        iw.chmod(0o755)

        conf = self.work / "wifi.conf"
        conf.write_text("# comment\nREGDOM=US\n")
        env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}", CAIHONG_WIFI_REGDOM_CONF=str(conf))
        res = subprocess.run(["sh", str(WIFI_REGDOM)], env=env, text=True, capture_output=True)
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(log.read_text().strip(), "reg set US")

        log.unlink()
        conf.write_text("REGDOM=invalid\n")
        res2 = subprocess.run(["sh", str(WIFI_REGDOM)], env=env, text=True, capture_output=True)
        self.assertEqual(res2.returncode, 0, res2.stderr)
        self.assertEqual(log.read_text().strip(), "reg set CN")

    def test_auto_brightness_curve_is_monotonic_and_clamped(self):
        mod = load_auto_brightness()
        self.assertEqual(mod.lux_to_percent(0.0, 5.0, 100.0), 5.0)
        self.assertEqual(mod.lux_to_percent(40000.0, 5.0, 100.0), 100.0)
        self.assertEqual(mod.lux_to_percent(99999.0, 5.0, 100.0), 100.0)
        samples = [mod.lux_to_percent(lux, 5.0, 100.0) for lux in (0, 5, 10, 50, 200, 1000, 5000, 40000)]
        self.assertEqual(samples, sorted(samples))
        self.assertGreater(mod.lux_to_percent(1000.0), mod.lux_to_percent(50.0))

    def _make_slot_shims(self):
        bin_dir = self.work / "slot-bin"
        bin_dir.mkdir(exist_ok=True)
        fake_id = bin_dir / "id"
        fake_id.write_text("#!/bin/sh\necho 0\n")
        fake_id.chmod(0o755)
        state = self.work / "active-slot"
        state.write_text("_b\n")
        qbootctl = bin_dir / "qbootctl"
        qbootctl.write_text(
            f"""#!/bin/sh
case "${{1:-}}" in
  -c) echo "Current slot: _b" ;;
  -a) echo "Active slot: $(cat '{state}')" ;;
  -s) printf '_%s\\n' "$2" > '{state}' ;;
  -m) exit 0 ;;
  -n) echo "Slot _$2 is marked successful" ;;
  "") echo "Slot _a: unbootable"; echo "Slot _b: active" ;;
esac
"""
        )
        qbootctl.chmod(0o755)
        return bin_dir, qbootctl, state

    def test_caihong_slot_blocks_android_switch_on_single_system_userdata(self):
        bin_dir, qbootctl, state = self._make_slot_shims()
        base_env = dict(
            os.environ,
            PATH=f"{bin_dir}:{os.environ['PATH']}",
            CAIHONG_QBOOTCTL=str(qbootctl),
            CAIHONG_ROOT_PARTLABEL="userdata",
        )

        # android switch is refused without --force and active slot stays _b.
        blocked = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "android"], env=base_env, text=True, capture_output=True
        )
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn("PARTLABEL=userdata", blocked.stderr)
        self.assertEqual(state.read_text().strip(), "_b")

        # explicit opposite slot a is also refused without --force.
        blocked_a = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "a"], env=base_env, text=True, capture_output=True
        )
        self.assertNotEqual(blocked_a.returncode, 0)
        self.assertEqual(state.read_text().strip(), "_b")

        # staying on current Linux slot b is allowed.
        stay_b = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "linux"], env=base_env, text=True, capture_output=True
        )
        self.assertEqual(stay_b.returncode, 0, stay_b.stderr)

        # status explains single-system layout.
        status = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "status"], env=base_env, text=True, capture_output=True
        )
        self.assertEqual(status.returncode, 0, status.stderr)
        self.assertIn("single-system", status.stdout)

        # --force overrides the guard explicitly.
        forced = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "android", "--force"],
            env=base_env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(forced.returncode, 0, forced.stderr)
        self.assertEqual(state.read_text().strip(), "_a")

        # dual-boot (PARTLABEL=linux) allows android switch without --force.
        state.write_text("_b\n")
        dual_env = dict(base_env, CAIHONG_ROOT_PARTLABEL="linux")
        dual = subprocess.run(
            ["sh", str(CAIHONG_SLOT), "android"], env=dual_env, text=True, capture_output=True
        )
        self.assertEqual(dual.returncode, 0, dual.stderr)
        self.assertEqual(state.read_text().strip(), "_a")

    def test_mark_boot_successful_hides_android_launcher_only_on_userdata(self):
        bin_dir, qbootctl, _ = self._make_slot_shims()
        slot_file = self.work / "run/boot-slot"
        apps_dir = self.work / "local-apps"
        override = apps_dir / "caihong-switch-to-android.desktop"
        base_env = dict(
            os.environ,
            PATH=f"{bin_dir}:{os.environ['PATH']}",
            CAIHONG_QBOOTCTL=str(qbootctl),
            CAIHONG_BOOT_SLOT_FILE=str(slot_file),
            CAIHONG_LOCAL_APPLICATIONS_DIR=str(apps_dir),
        )

        res_single = subprocess.run(
            ["sh", str(MARK_BOOT)],
            env=dict(base_env, CAIHONG_ROOT_PARTLABEL="userdata"),
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_single.returncode, 0, res_single.stderr)
        self.assertTrue(override.exists())
        self.assertIn("Hidden=true", override.read_text())

        res_dual = subprocess.run(
            ["sh", str(MARK_BOOT)],
            env=dict(base_env, CAIHONG_ROOT_PARTLABEL="linux"),
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_dual.returncode, 0, res_dual.stderr)
        self.assertFalse(override.exists())

    def test_caihong_control_hides_reboot_to_android_on_userdata(self):
        bin_dir = self.work / "ctrl-bin"
        bin_dir.mkdir()
        args_log = self.work / "gum.args"
        gum = bin_dir / "gum"
        gum.write_text(f'#!/bin/sh\nprintf "%s\\n" "$@" > "{args_log}"\necho "Exit"\n')
        gum.chmod(0o755)
        base_env = dict(os.environ, PATH=f"{bin_dir}:{os.environ['PATH']}")

        res_single = subprocess.run(
            ["bash", str(CAIHONG_CONTROL)],
            env=dict(base_env, CAIHONG_ROOT_PARTLABEL="userdata"),
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_single.returncode, 0, res_single.stderr)
        self.assertNotIn("Reboot to Android", args_log.read_text())

        res_dual = subprocess.run(
            ["bash", str(CAIHONG_CONTROL)],
            env=dict(base_env, CAIHONG_ROOT_PARTLABEL="linux"),
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_dual.returncode, 0, res_dual.stderr)
        self.assertIn("Reboot to Android", args_log.read_text())


class OmarchyBuildInvariantTests(unittest.TestCase):
    def test_seatd_can_bind_its_socket_under_protect_system_strict(self):
        seatd_dropin = "etc/systemd/system/seatd.service.d/10-caihong-run-writable.conf"
        self.assertIn(
            "[Service]\nReadWritePaths=/run\n",
            (PROJECT / "rootfs/omarchy" / seatd_dropin).read_text(),
        )
        self.assertIn(seatd_dropin, VERIFIER)
        self.assertIn("multi-user.target.wants/seatd.service", VERIFIER)

    def test_omarchy_packager_uses_platform_package_and_omarchy_mirrors(self):
        self.assertIn("CAIHONG_PLATFORM_PACKAGE_OMARCHY", PACKAGER)
        self.assertIn("pkgname = caihong-platform-omarchy", PACKAGER)
        self.assertIn("CAIHONG_PLATFORM_IMAGE_BUILD=1", PACKAGER)
        self.assertIn("CAIHONG_SKIP_BOOT_FLASH=1", PACKAGER)
        self.assertIn("greetd.service", PACKAGER)
        self.assertIn("caihong-ensure-pacman-sandbox", PACKAGER)
        self.assertIn("verify-omarchy-rootfs.sh", PACKAGER)
        self.assertNotIn("plasma-meta", PACKAGER)
        self.assertNotIn("plasma-login-manager", PACKAGER)

    def test_omarchy_platform_package_avoids_kde_and_replaces_omarchy_ppd(self):
        self.assertIn("caihong-platform-omarchy", PLATFORM_PY)
        self.assertIn("provides = omarchy-power-profiles-daemon=", PLATFORM_PY)
        self.assertIn("conflict = omarchy-power-profiles-daemon", PLATFORM_PY)
        self.assertIn("if distribution == 'archlinuxarm':", PLATFORM_PY)

    def test_omarchy_verifier_checks_omarchy_and_rejects_kde_remnants(self):
        for expected in (
            "caihong-platform-omarchy",
            "DisableSandboxFilesystem",
            "must not hardcode DisableSandboxFilesystem",
            "greetd.service",
            "monitors.lua",
            "input.lua",
            "caihong-wifi-regdom",
            "caihong-auto-brightness",
            "caihong-control",
        ):
            self.assertIn(expected, VERIFIER)


if __name__ == "__main__":
    unittest.main()
