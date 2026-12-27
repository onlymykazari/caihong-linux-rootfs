#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Unit and static-invariant tests for the Caihong Denial build target."""

from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest


PROJECT = Path(__file__).resolve().parents[1]
SESSION_WRAPPER = PROJECT / "rootfs/denial/usr/local/bin/caihong-denial-session"
DROIDLOOM_HELPER = PROJECT / "rootfs/denial/usr/local/sbin/caihong-droidloom"
CAIHONG_CONTROL = PROJECT / "rootfs/denial/usr/local/bin/caihong-control"
DENIAL_AUTO_BRIGHTNESS = PROJECT / "rootfs/denial/usr/local/sbin/caihong-auto-brightness"
OMARCHY_AUTO_BRIGHTNESS = PROJECT / "rootfs/omarchy/usr/local/sbin/caihong-auto-brightness"
SESSION_ENV = (PROJECT / "rootfs/denial/etc/denial/caihong-session.env").read_text()
DENIAL_ENV = (PROJECT / "config/denial.env").read_text()
PACKAGER = (PROJECT / "scripts/package-denial-rootfs.sh").read_text()
VERIFIER = (PROJECT / "scripts/verify-denial-rootfs.sh").read_text()
PLATFORM_PY = (PROJECT / "scripts/package-caihong-platform.py").read_text()
PLATFORM_VERIFIER = (PROJECT / "scripts/verify-platform-packages.py").read_text()
BUILD_KERNEL = (PROJECT / "scripts/build-kernel-release.sh").read_text()
RELEASE_YML = (PROJECT / ".github/workflows/release.yml").read_text()
KERNEL_YML = (PROJECT / ".github/workflows/kernel-package.yml").read_text()
CI_YML = (PROJECT / ".github/workflows/ci.yml").read_text()


class DenialKernelInvariantTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="caihong-denial-kernel-")
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)

    def test_build_kernel_and_verify_release_enforce_binder_and_container_configs(self):
        for setting in (
            "CONFIG_PSI=y",
            "CONFIG_USER_NS=y",
            "CONFIG_ANDROID_BINDER_IPC=y",
            "CONFIG_ANDROID_BINDERFS=y",
            "CONFIG_RUST=y",
            "CONFIG_ANDROID_BINDER_IPC_RUST=y",
            "rustavailable",
        ):
            self.assertIn(setting, BUILD_KERNEL)

        spec = importlib.util.spec_from_file_location(
            "verify_caihong_release", str(PROJECT / "scripts/verify-caihong-release.py")
        )
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        for setting in ("CONFIG_PSI=y", "CONFIG_USER_NS=y"):
            self.assertIn(setting, mod.REQUIRED_CONFIGS)

        kernel = b"Linux version 7.4.0-caihong\0" + b"SQE_FW" + b"GMU_FW"
        dtb = b"DTB_DATA"
        page_size = 4096
        cmdline = b"console=tty0 rw root=PARTLABEL=linux rootfstype=ext4 rootwait"
        header = bytearray(page_size)
        header[0:8] = b"ANDROID!"
        struct.pack_into("<I", header, 8, len(kernel))
        struct.pack_into("<I", header, 36, page_size)
        struct.pack_into("<I", header, 40, 2)
        struct.pack_into("<I", header, 1644, 1660)
        struct.pack_into("<I", header, 1648, len(dtb))
        header[64 : 64 + len(cmdline)] = cmdline

        def pad(data: bytes) -> bytes:
            rem = len(data) % page_size
            return data + (b"\0" * (page_size - rem) if rem else b"")

        boot_img = self.work / "boot.img"
        boot_img.write_bytes(bytes(header) + pad(kernel) + pad(dtb))
        kernel_file = self.work / "Image"
        kernel_file.write_bytes(kernel)
        dtb_file = self.work / "board.dtb"
        dtb_file.write_bytes(dtb)

        fw_dir = self.work / "fw"
        (fw_dir / "qcom").mkdir(parents=True)
        (fw_dir / "qcom/gen70900_sqe.fw").write_bytes(b"SQE_FW")
        (fw_dir / "qcom/gmu_gen70900.bin").write_bytes(b"GMU_FW")

        mod_root = self.work / "mods/lib/modules/7.4.0-caihong"
        mod_root.mkdir(parents=True)
        for m in mod.REQUIRED_MODULES:
            (mod_root / f"{m}.ko").write_bytes(b"vermagic=7.4.0-caihong")
        (mod_root / "modules.builtin").write_text(
            "".join(f"kernel/{m}.ko\n" for m in mod.REQUIRED_MODULES_OR_BUILTIN)
        )

        cfg_c = self.work / "config.c"
        cfg_c.write_text(
            "\n".join(mod.REQUIRED_CONFIGS)
            + "\nCONFIG_ANDROID_BINDER_IPC=y\nCONFIG_ANDROID_BINDERFS=y\n"
            + 'CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"\n'
        )
        cfg_rust = self.work / "config.rust"
        cfg_rust.write_text(
            "\n".join(mod.REQUIRED_CONFIGS)
            + "\nCONFIG_RUST=y\nCONFIG_ANDROID_BINDER_IPC_RUST=y\n"
            + 'CONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"\n'
        )
        cfg_no_binder = self.work / "config.nobinder"
        cfg_no_binder.write_text(
            "\n".join(mod.REQUIRED_CONFIGS)
            + '\nCONFIG_LSM="landlock,lockdown,yama,loadpin,safesetid,ipe,bpf"\n'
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
        ok_c = subprocess.run(common + ["--config", str(cfg_c)], text=True, capture_output=True)
        self.assertEqual(ok_c.returncode, 0, ok_c.stderr)

        ok_rust = subprocess.run(common + ["--config", str(cfg_rust)], text=True, capture_output=True)
        self.assertEqual(ok_rust.returncode, 0, ok_rust.stderr)

        bad = subprocess.run(common + ["--config", str(cfg_no_binder)], text=True, capture_output=True)
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("Android Binder", bad.stderr)


class DenialHelperTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="caihong-denial-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)

    def _run_session(self, env_contents: str | None, extra_args: list[str] = ()):
        session_bin = self.work / "fake-denial-session"
        session_bin.write_text(
            '#!/bin/sh\n'
            'printf "ARGS=%s\\n" "$*"\n'
            'printf "PROFILE=%s\\n" "${DENIAL_SHELL_PROFILE:-<unset>}"\n'
            'printf "NO_VULKAN=%s\\n" "${DENIAL_NO_VULKAN:-<unset>}"\n'
            'printf "XMODIFIERS=%s\\n" "${XMODIFIERS:-<unset>}"\n'
            'printf "MOZ_ENABLE_WAYLAND=%s\\n" "${MOZ_ENABLE_WAYLAND:-<unset>}"\n'
        )
        session_bin.chmod(0o755)
        env_file = self.work / "session.env"
        if env_contents is not None:
            env_file.write_text(env_contents)
        env = dict(os.environ)
        env.pop("DENIAL_SHELL_PROFILE", None)
        env.pop("DENIAL_NO_VULKAN", None)
        env["CAIHONG_DENIAL_SESSION_ENV"] = str(env_file)
        env["CAIHONG_DENIAL_SESSION_BIN"] = str(session_bin)
        res = subprocess.run(
            ["bash", str(SESSION_WRAPPER), *extra_args],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        return dict(line.split("=", 1) for line in res.stdout.strip().splitlines())

    def test_denial_session_wrapper_defaults_and_modes(self):
        default_env = self._run_session(None)
        self.assertEqual(default_env["PROFILE"], "mobile")
        self.assertEqual(default_env["NO_VULKAN"], "<unset>")
        self.assertEqual(default_env["XMODIFIERS"], "@im=fcitx")
        self.assertEqual(default_env["MOZ_ENABLE_WAYLAND"], "1")
        self.assertEqual(default_env["ARGS"], "")

        desktop_env = self._run_session(
            "DENIAL_SHELL_PROFILE=desktop\nDENIAL_NO_VULKAN=1\nDENIAL_START_LOCKED=1\n",
            extra_args=["--check"],
        )
        self.assertEqual(desktop_env["PROFILE"], "<unset>")
        self.assertEqual(desktop_env["NO_VULKAN"], "1")
        self.assertEqual(desktop_env["ARGS"], "--start-locked --check")

        dedup_locked = self._run_session(
            "DENIAL_START_LOCKED=1\n",
            extra_args=["--start-locked"],
        )
        self.assertEqual(dedup_locked["ARGS"], "--start-locked")

    def _make_droidloom_env(self, binder_mode: str = "c"):
        root = self.work / f"dl-{binder_mode}"
        root.mkdir(parents=True, exist_ok=True)
        bin_dir = root / "dl-bin"
        bin_dir.mkdir(exist_ok=True)
        pac_log = root / "pacman.log"
        sys_log = root / "systemctl.log"
        pkg_db = root / "installed.txt"
        pkg_db.write_text("bash\ndenial\n")

        pacman = bin_dir / "pacman"
        pacman.write_text(
            f'''#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "{pac_log}"
case "$1" in
  -Qq) cat "{pkg_db}" ;;
  -Sy) exit 0 ;;
  -S)
    for arg in "$@"; do
      case "$arg" in
        droidloom-*) echo "$arg" >> "{pkg_db}" ;;
      esac
    done
    sort -u -o "{pkg_db}" "{pkg_db}"
    ;;
  -Rn)
    for arg in "$@"; do
      case "$arg" in
        droidloom-*) grep -vxF "$arg" "{pkg_db}" > "{pkg_db}.tmp" && mv "{pkg_db}.tmp" "{pkg_db}" || true ;;
      esac
    done
    ;;
esac
'''
        )
        pacman.chmod(0o755)

        systemctl = bin_dir / "systemctl"
        systemctl.write_text(
            f'''#!/usr/bin/env bash
printf '%s\\n' "$*" >> "{sys_log}"
case "$1" in
  is-active) echo inactive; exit 3 ;;
  is-enabled) echo disabled; exit 1 ;;
  *) exit 0 ;;
esac
'''
        )
        systemctl.chmod(0o755)

        pac_conf = root / "pacman.conf"
        pac_conf.write_text("[options]\nArchitecture = aarch64\n[denial]\n")
        dl_conf = root / "caihong-droidloom.conf"
        kcfg = root / "kernel.config"
        if binder_mode == "c":
            kcfg.write_text("CONFIG_ANDROID_BINDER_IPC=y\nCONFIG_ANDROID_BINDERFS=y\n")
        elif binder_mode == "rust":
            kcfg.write_text("CONFIG_RUST=y\nCONFIG_ANDROID_BINDER_IPC_RUST=y\n")
        else:
            kcfg.write_text("CONFIG_PSI=y\n")
        data_dir = root / "var-lib-droidloom"
        sync_dir = root / "sync"
        sync_dir.mkdir(exist_ok=True)
        (sync_dir / "droidloom.db").write_text("db")

        env = dict(
            os.environ,
            CAIHONG_ALLOW_NONROOT="1",
            CAIHONG_PACMAN_CONF=str(pac_conf),
            CAIHONG_DROIDLOOM_CONF=str(dl_conf),
            CAIHONG_KERNEL_CONFIG=str(kcfg),
            CAIHONG_DROIDLOOM_DATA_DIR=str(data_dir),
            CAIHONG_PACMAN_SYNC_DIR=str(sync_dir),
            CAIHONG_PACMAN_BIN=str(pacman),
            CAIHONG_SYSTEMCTL_BIN=str(systemctl),
        )
        return env, pac_conf, dl_conf, data_dir, sync_dir, pac_log, pkg_db

    def test_droidloom_install_idempotency_and_uninstall_data_policy(self):
        env, pac_conf, dl_conf, data_dir, sync_dir, pac_log, pkg_db = self._make_droidloom_env("c")

        status0 = subprocess.run(["bash", str(DROIDLOOM_HELPER), "status"], env=env, text=True, capture_output=True)
        self.assertEqual(status0.returncode, 0, status0.stderr)
        self.assertIn("Kernel Android Binder: supported (classic C binder)", status0.stdout)
        self.assertIn("Installed packages: none", status0.stdout)

        inst = subprocess.run(["bash", str(DROIDLOOM_HELPER), "install", "--gapps"], env=env, text=True, capture_output=True)
        self.assertEqual(inst.returncode, 0, inst.stderr)
        self.assertTrue(dl_conf.is_file())
        self.assertIn("SigLevel = Never", dl_conf.read_text())
        include_line = f"Include = {dl_conf}"
        self.assertEqual(pac_conf.read_text().splitlines().count(include_line), 1)
        self.assertIn("droidloom-runtime", pkg_db.read_text())
        self.assertIn("droidloom-image", pkg_db.read_text())
        self.assertIn("droidloom-gapps", pkg_db.read_text())

        # Re-running install does not duplicate Include line.
        inst2 = subprocess.run(["bash", str(DROIDLOOM_HELPER), "install"], env=env, text=True, capture_output=True)
        self.assertEqual(inst2.returncode, 0, inst2.stderr)
        self.assertEqual(pac_conf.read_text().splitlines().count(include_line), 1)

        data_dir.mkdir()
        (data_dir / "keep-me").write_text("android-data")

        # Normal uninstall removes packages & repo config but preserves user data.
        uninst = subprocess.run(["bash", str(DROIDLOOM_HELPER), "uninstall"], env=env, text=True, capture_output=True)
        self.assertEqual(uninst.returncode, 0, uninst.stderr)
        self.assertFalse(dl_conf.exists())
        self.assertNotIn(include_line, pac_conf.read_text())
        self.assertFalse((sync_dir / "droidloom.db").exists())
        self.assertTrue((data_dir / "keep-me").exists())
        self.assertNotIn("droidloom-", pkg_db.read_text())
        self.assertNotIn("-Rns", pac_log.read_text())

        # --purge-data explicitly removes the user data directory.
        purge = subprocess.run(
            ["bash", str(DROIDLOOM_HELPER), "uninstall", "--purge-data"],
            env=env,
            text=True,
            capture_output=True,
        )
        self.assertEqual(purge.returncode, 0, purge.stderr)
        self.assertFalse(data_dir.exists())

    def test_droidloom_supports_rust_binder_and_rejects_missing_binder(self):
        env_rust, _, dl_conf_rust, *_ = self._make_droidloom_env("rust")
        status_rust = subprocess.run(
            ["bash", str(DROIDLOOM_HELPER), "status"], env=env_rust, text=True, capture_output=True
        )
        self.assertEqual(status_rust.returncode, 0, status_rust.stderr)
        self.assertIn("Kernel Android Binder: supported (Rust binder)", status_rust.stdout)
        inst_rust = subprocess.run(
            ["bash", str(DROIDLOOM_HELPER), "install"], env=env_rust, text=True, capture_output=True
        )
        self.assertEqual(inst_rust.returncode, 0, inst_rust.stderr)
        self.assertTrue(dl_conf_rust.is_file())

        env_none, pac_conf_none, dl_conf_none, *_ = self._make_droidloom_env("none")
        res = subprocess.run(
            ["bash", str(DROIDLOOM_HELPER), "install"], env=env_none, text=True, capture_output=True
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Android Binder", res.stderr)
        self.assertFalse(dl_conf_none.exists())
        self.assertNotIn("Include =", pac_conf_none.read_text())

    def test_denial_control_menu_exposes_session_droidloom_and_userdata_guard(self):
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
        menu_single = args_log.read_text()
        self.assertIn("Denial Session Mode", menu_single)
        self.assertIn("Droidloom Android Support", menu_single)
        self.assertNotIn("Reboot to Android", menu_single)

        res_dual = subprocess.run(
            ["bash", str(CAIHONG_CONTROL)],
            env=dict(base_env, CAIHONG_ROOT_PARTLABEL="linux"),
            text=True,
            capture_output=True,
        )
        self.assertEqual(res_dual.returncode, 0, res_dual.stderr)
        self.assertIn("Reboot to Android", args_log.read_text())


class DenialBuildInvariantTests(unittest.TestCase):
    def test_auto_brightness_daemon_matches_omarchy(self):
        self.assertEqual(DENIAL_AUTO_BRIGHTNESS.read_bytes(), OMARCHY_AUTO_BRIGHTNESS.read_bytes())

    def test_seatd_can_bind_its_socket_under_protect_system_strict(self):
        seatd_dropin = "etc/systemd/system/seatd.service.d/10-caihong-run-writable.conf"
        for distribution in ("denial", "omarchy"):
            self.assertIn(
                "[Service]\nReadWritePaths=/run\n",
                (PROJECT / "rootfs" / distribution / seatd_dropin).read_text(),
            )
        self.assertIn(seatd_dropin, VERIFIER)
        self.assertIn("multi-user.target.wants/seatd.service", VERIFIER)

    def test_default_session_profile_is_mobile(self):
        self.assertIn("DENIAL_SHELL_PROFILE=mobile", SESSION_ENV)
        self.assertIn("DENIAL_NO_VULKAN=0", SESSION_ENV)

    def test_denial_packager_avoids_kde_and_droidloom(self):
        self.assertIn("CAIHONG_PLATFORM_PACKAGE_DENIAL", PACKAGER)
        self.assertIn("pkgname = caihong-platform-denial", PACKAGER)
        self.assertIn("CAIHONG_PLATFORM_IMAGE_BUILD=1", PACKAGER)
        self.assertIn("CAIHONG_SKIP_BOOT_FLASH=1", PACKAGER)
        self.assertIn("AE4108FA5E91E26BE0EE331E0F5B3AD16E023091", DENIAL_ENV)
        self.assertIn("DENIAL_KEY_FINGERPRINT", PACKAGER)
        self.assertIn("gpg --homedir", PACKAGER)
        self.assertIn("verify-denial-rootfs.sh", PACKAGER)
        self.assertIn("greetd.service", PACKAGER)
        for forbidden in (
            "plasma-meta",
            "plasma-login-manager",
            "plasma-camera",
            "sddm",
            "droidloom-runtime",
            "droidloom-image",
            "droidloom-base",
            "droidloom-gapps",
        ):
            self.assertNotIn(f"\t{forbidden}\n", PACKAGER)

    def test_denial_verifier_blocks_kde_and_preinstalled_droidloom(self):
        for expected in (
            "caihong-platform-denial",
            "DENIAL_SHELL_PROFILE=mobile",
            "caihong-denial-session",
            "caihong-droidloom",
            "greetd.service",
            "DisableSandboxFilesystem",
            "[denial]",
            "[droidloom]",
            "droidloom-",
            "plasma-",
            "kwin",
            "kf6-",
            "kirigami",
            "pyside6",
        ):
            self.assertIn(expected, VERIFIER)

    def test_platform_and_workflows_wire_denial(self):
        self.assertIn("caihong-platform-denial", PLATFORM_PY)
        self.assertIn("CAIHONG_PLATFORM_PACKAGE_DENIAL", PLATFORM_PY)
        self.assertIn("NON_KDE_ARCH_DISTRIBUTIONS = ('omarchy', 'denial')", PLATFORM_VERIFIER)
        self.assertIn("FORBIDDEN_NON_KDE_DEPS", PLATFORM_VERIFIER)
        self.assertIn("caihong-denial-rootfs-", RELEASE_YML)
        self.assertIn("DISTRIBUTION=denial", RELEASE_YML)
        self.assertIn("libclang-dev", RELEASE_YML)
        self.assertIn("rust-src", RELEASE_YML)
        self.assertIn("bindgen-cli", RELEASE_YML)
        self.assertIn("kernel-and-denial", KERNEL_YML)
        self.assertIn("DISTRIBUTION=denial", KERNEL_YML)
        self.assertIn("libclang-dev", KERNEL_YML)
        self.assertIn("rust-src", KERNEL_YML)
        self.assertIn("bindgen-cli", KERNEL_YML)
        self.assertIn("test-denial-platform.py", CI_YML)
        self.assertIn("scripts/package-denial-rootfs.sh", CI_YML)
        self.assertIn("scripts/verify-denial-rootfs.sh", CI_YML)


if __name__ == "__main__":
    unittest.main()
