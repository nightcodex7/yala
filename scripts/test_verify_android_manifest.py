#!/usr/bin/env python3
# Copyright (C) 2026 @nightcodex7
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for scripts/verify_android_manifest.sh."""

from __future__ import annotations

import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "scripts" / "verify_android_manifest.sh"


class VerifyAndroidManifestTests(unittest.TestCase):
    def _run(self, *args: str, env_override: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        env = os.environ.copy()
        if env_override:
            env.update(env_override)
        return subprocess.run(
            ["sh", str(SCRIPT_PATH), *args],
            cwd=REPO_ROOT,
            text=True,
            capture_output=True,
            env=env,
            check=False,
        )

    def _write_temp_file(self, tmpdir: str, name: str, content: str) -> Path:
        path = Path(tmpdir) / name
        path.write_text(content, encoding="utf-8")
        return path

    def test_source_manifest_passes_target_37_auto_and_explicit(self) -> None:
        explicit = self._run(
            "--manifest",
            "android/app/src/main/AndroidManifest.xml",
            "--expected-target",
            "37",
        )
        self.assertEqual(explicit.returncode, 0, explicit.stderr)
        self.assertIn("targetSdk=37", explicit.stdout)
        self.assertIn("ACCESS_LOCAL_NETWORK=present", explicit.stdout)

        auto = self._run("--manifest", "android/app/src/main/AndroidManifest.xml")
        self.assertEqual(auto.returncode, 0, auto.stderr)
        self.assertIn("targetSdk=37", auto.stdout)

    def test_source_manifest_fails_when_expected_target_36(self) -> None:
        res = self._run(
            "--manifest",
            "android/app/src/main/AndroidManifest.xml",
            "--expected-target",
            "36",
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("targetSdkVersion=37 does not equal expected 36", res.stderr)

    def test_merged_manifest_target_36_and_37_rules(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            valid_36 = self._write_temp_file(
                tmpdir,
                "m36.xml",
                """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
                    package="com.nightcode.luci"
                    android:versionCode="42">
                    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
                    <uses-permission android:name="android.permission.INTERNET"/>
                    <application android:networkSecurityConfig="@xml/network_security_config"/>
                </manifest>""",
            )
            res = self._run("--manifest", str(valid_36), "--expected-version-code", "42")
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("minSdk=24, targetSdk=36, ACCESS_LOCAL_NETWORK=absent", res.stdout)

            bad_36_with_lan = self._write_temp_file(
                tmpdir,
                "m36_bad.xml",
                """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
                    package="com.nightcode.luci"
                    android:versionCode="42">
                    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
                    <uses-permission android:name="android.permission.INTERNET"/>
                    <uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK"/>
                    <application android:networkSecurityConfig="@xml/network_security_config"/>
                </manifest>""",
            )
            res_bad36 = self._run("--manifest", str(bad_36_with_lan))
            self.assertNotEqual(res_bad36.returncode, 0)
            self.assertIn("ACCESS_LOCAL_NETWORK must be absent", res_bad36.stderr)

            valid_37 = self._write_temp_file(
                tmpdir,
                "m37.xml",
                """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
                    package="com.nightcode.luci"
                    android:versionCode="422">
                    <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="37"/>
                    <uses-permission android:name="android.permission.INTERNET"/>
                    <uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK"/>
                    <application android:networkSecurityConfig="@xml/network_security_config"/>
                </manifest>""",
            )
            res_37 = self._run(
                "--manifest",
                str(valid_37),
                "--expected-target",
                "37",
                "--expected-version-code",
                "42",
                "--allow-abi-split-version-code",
            )
            self.assertEqual(res_37.returncode, 0, res_37.stderr)
            self.assertIn("targetSdk=37, ACCESS_LOCAL_NETWORK=present", res_37.stdout)

            bad_37_capped_and_cleartext = self._write_temp_file(
                tmpdir,
                "m37_bad.xml",
                """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
                    package="com.nightcode.luci">
                    <uses-sdk android:minSdkVersion="23" android:targetSdkVersion="37"/>
                    <uses-permission android:name="android.permission.INTERNET"/>
                    <uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK" android:maxSdkVersion="36"/>
                    <application android:networkSecurityConfig="@xml/network_security_config" android:usesCleartextTraffic="true"/>
                </manifest>""",
            )
            res_bad37 = self._run("--manifest", str(bad_37_capped_and_cleartext), "--expected-target", "37")
            self.assertNotEqual(res_bad37.returncode, 0)
            self.assertIn("minSdkVersion=23 does not equal expected 24", res_bad37.stderr)
            self.assertIn("must not declare maxSdkVersion='36'", res_bad37.stderr)
            self.assertIn("usesCleartextTraffic='true' must be removed", res_bad37.stderr)

    def test_apk_and_aab_inspector_modes_with_stub_tools(self) -> None:
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            dummy_apk = self._write_temp_file(tmp, "app.apk", "dummy")
            dummy_aab = self._write_temp_file(tmp, "app.aab", "dummy")
            pubspec_fixture = self._write_temp_file(tmp, "pubspec.yaml", "name: x\nversion: 2.9.0+99\n")

            xml_out = """<manifest xmlns:android="http://schemas.android.com/apk/res/android"
                package="com.nightcode.luci"
                android:versionCode="992">
                <uses-sdk android:minSdkVersion="24" android:targetSdkVersion="36"/>
                <uses-permission android:name="android.permission.INTERNET"/>
                <application android:networkSecurityConfig="@0x7f130001"/>
            </manifest>"""

            apkanalyzer = self._write_temp_file(
                tmp,
                "apkanalyzer",
                f"#!/bin/sh\necho '{xml_out}'\n",
            )
            bundletool = self._write_temp_file(
                tmp,
                "bundletool",
                f"#!/bin/sh\necho '{xml_out.replace('992', '99')}'\n",
            )
            for exe in (apkanalyzer, bundletool):
                exe.chmod(exe.stat().st_mode | stat.S_IXUSR)

            env = {"PATH": f"{tmp}:{os.environ.get('PATH', '')}"}
            apk_res = self._run(
                "--apk",
                str(dummy_apk),
                "--pubspec",
                str(pubspec_fixture),
                "--allow-abi-split-version-code",
                env_override=env,
            )
            self.assertEqual(apk_res.returncode, 0, apk_res.stderr)

            aab_res = self._run(
                "--aab",
                str(dummy_aab),
                "--pubspec",
                str(pubspec_fixture),
                env_override=env,
            )
            self.assertEqual(aab_res.returncode, 0, aab_res.stderr)


if __name__ == "__main__":
    unittest.main()
