#!/usr/bin/env python3
# Copyright (C) 2026 @nightcodex7
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for scripts/update_altstore_source.py."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
import zipfile

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))

import update_altstore_source as updater  # noqa: E402


def _make_fake_ipa(
    target_path: Path,
    *,
    bundle_id: str = "com.nightcode.luci",
    version: str = "2.10.1",
    build_version: str = "239",
    min_os: str = "15.0",
    privacy: dict[str, str] | None = None,
) -> tuple[int, str]:
    plist_payload = {
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build_version,
        "MinimumOSVersion": min_os,
    }
    if privacy:
        plist_payload.update(privacy)

    with zipfile.ZipFile(target_path, "w") as archive:
        archive.writestr(
            "Payload/Runner.app/Info.plist",
            plistlib.dumps(plist_payload),
        )
        archive.writestr("Payload/Runner.app/Runner", b"fake-macho-binary")

    data = target_path.read_bytes()
    return len(data), hashlib.sha256(data).hexdigest()


class UpdateAltStoreSourceTests(unittest.TestCase):
    def test_repo_altstore_json_is_valid(self) -> None:
        errors = updater.validate_source(REPO_ROOT / "altstore.json")
        self.assertEqual(errors, [])

    def test_update_source_extracts_metadata_and_syncs_sidestore_fields(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            source_path = tmp_path / "altstore.json"
            source_path.write_text(
                (REPO_ROOT / "altstore.json").read_text(encoding="utf-8"),
                encoding="utf-8",
            )
            ipa_path = tmp_path / "Yet-Another-LuCI-App.ipa"
            size, sha256 = _make_fake_ipa(
                ipa_path,
                version="99.0.0",
                build_version="9999",
                privacy={
                    "NSLocalNetworkUsageDescription": "LAN access",
                    "NSFaceIDUsageDescription": "Face ID lock",
                },
            )

            updater.update_source(
                source_path,
                ipa_path,
                "v99.0.0-beta-ipa",
                release_date="2026-12-05T12:00:00+05:30",
                notes="Added biometric security lock.",
                add_news=True,
            )

            self.assertEqual(updater.validate_source(source_path), [])
            updated = json.loads(source_path.read_text(encoding="utf-8"))
            app = updated["apps"][0]
            self.assertEqual(app["version"], "99.0.0")
            self.assertEqual(app["buildVersion"], "9999")
            self.assertEqual(app["size"], size)
            self.assertEqual(
                app["downloadURL"],
                "https://github.com/nightcodex7/yala/releases/download/v99.0.0-beta-ipa/Yet-Another-LuCI-App.ipa",
            )
            self.assertEqual(app["versions"][0]["sha256"], sha256)
            self.assertEqual(app["versions"][0]["date"], "2026-12-05T06:30:00Z")
            self.assertEqual(
                app["appPermissions"]["privacy"],
                {
                    "NSFaceIDUsageDescription": "Face ID lock",
                    "NSLocalNetworkUsageDescription": "LAN access",
                },
            )
            self.assertEqual(len(updated["news"]), 1)
            self.assertEqual(updated["news"][0]["identifier"], "yala-v99.0.0-beta-ipa")
            self.assertTrue(updated["news"][0]["notify"])

            updater.update_source(
                source_path,
                ipa_path,
                "v99.0.0-beta-ipa",
                release_date="2026-12-05T12:00:00+05:30",
                notes="Added biometric security lock.",
                add_news=False,
            )
            cleared = json.loads(source_path.read_text(encoding="utf-8"))
            self.assertEqual(cleared["news"], [])

    def test_validate_rejects_multiple_or_stale_news_items(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source_path = Path(tmp) / "altstore.json"
            data = json.loads((REPO_ROOT / "altstore.json").read_text(encoding="utf-8"))
            data["news"] = [{"identifier": "old"}, {"identifier": "older"}]
            source_path.write_text(json.dumps(data), encoding="utf-8")

            errors = updater.validate_source(source_path)
            self.assertTrue(any("news" in err for err in errors))

            data["news"] = [{"identifier": "old", "date": "2020-01-01T00:00:00Z"}]
            source_path.write_text(json.dumps(data), encoding="utf-8")
            stale_errors = updater.validate_source(source_path)
            self.assertTrue(any("latest release date" in err for err in stale_errors))

    def test_validate_catches_top_level_sidestore_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source_path = Path(tmp) / "altstore.json"
            data = json.loads((REPO_ROOT / "altstore.json").read_text(encoding="utf-8"))
            data["apps"][0]["downloadURL"] = "https://example.com/stale.ipa"
            source_path.write_text(json.dumps(data), encoding="utf-8")

            errors = updater.validate_source(source_path)
            self.assertTrue(any("downloadURL" in err for err in errors))

    def test_validate_rejects_invalid_fedi_username(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            source_path = Path(tmp) / "altstore.json"
            data = json.loads((REPO_ROOT / "altstore.json").read_text(encoding="utf-8"))
            data["fediUsername"] = "@nightcodex7"
            source_path.write_text(json.dumps(data), encoding="utf-8")

            errors = updater.validate_source(source_path)
            self.assertTrue(any("fediUsername" in err for err in errors))

    def test_sidestore_community_entry_strips_hash_from_tint_color(self) -> None:
        entry = updater.build_sidestore_community_entry(REPO_ROOT / "altstore.json")
        self.assertEqual(entry["bundleIdentifier"], "com.nightcode.luci")
        self.assertEqual(entry["tintColor"], "C2410C")

    def test_render_github_release_notes_from_changelog_without_sha_section(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            ipa_path = tmp_path / "Yet-Another-LuCI-App.ipa"
            _make_fake_ipa(ipa_path, version="2.8.14", build_version="238", min_os="15.0")

            notes_out = tmp_path / "release_notes.md"
            exit_code = updater.main([
                "--ipa",
                str(ipa_path),
                "--changelog",
                str(REPO_ROOT / "CHANGELOG.md"),
                "--write-release-notes",
                str(notes_out),
            ])
            self.assertEqual(exit_code, 0)
            rendered = notes_out.read_text(encoding="utf-8")
            self.assertIn("built from version 2.8.14 (Build 238).", rendered)
            self.assertIn("### Highlights\n• **Startup Stability & Router Compatibility**:", rendered)
            self.assertIn("### Installation", rendered)
            self.assertIn("running iOS 15.0+", rendered)
            self.assertIn(updater.SOURCE_RAW_URL, rendered)
            self.assertNotIn("SHA-256", rendered)

    def test_render_github_release_notes_falls_back_to_fastlane(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            ipa_path = tmp_path / "Yet-Another-LuCI-App.ipa"
            _make_fake_ipa(ipa_path, version="2.99.0", build_version="238", min_os="15.0")

            rendered = updater.render_github_release_notes(
                ipa_path,
                changelog_path=tmp_path / "missing-changelog.md",
                fastlane_changelogs_dir=REPO_ROOT / "fastlane/metadata/android/en-US/changelogs",
            )
            self.assertIn("built from version 2.99.0 (Build 238).", rendered)
            self.assertIn("• Throttled startup RPCs", rendered)
            self.assertNotIn("What's new in", rendered)
            self.assertNotIn("SHA-256", rendered)


if __name__ == "__main__":
    unittest.main()
