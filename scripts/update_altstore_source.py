#!/usr/bin/env python3
# Copyright (C) 2026 @nightcodex7
# SPDX-License-Identifier: GPL-3.0-or-later
"""Manage and validate the AltStore & SideStore source manifest (altstore.json).

Supports:
  - Updating altstore.json from a compiled .ipa (extracting Info.plist metadata,
    bundle version/build, privacy descriptions, byte size, and SHA-256).
  - Validating schema compatibility across both AltStore v2 and SideStore.
  - Printing an app entry formatted for SideStore/Community-Source submissions.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import re
import sys
import urllib.error
import urllib.request
import zipfile

DEFAULT_SOURCE_PATH = Path("altstore.json")
DEFAULT_CHANGELOG_PATH = Path("CHANGELOG.md")
DEFAULT_FASTLANE_CHANGELOGS_DIR = Path("fastlane/metadata/android/en-US/changelogs")
GITHUB_REPO = "nightcodex7/yala"
SOURCE_RAW_URL = f"https://raw.githubusercontent.com/{GITHUB_REPO}/main/altstore.json"
EXPECTED_BUNDLE_ID = "com.nightcode.luci"
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def parse_version_key(
    version: str,
    build_version: str | None = None,
) -> tuple[tuple[int, ...], int]:
    """Return a comparable tuple (semver_parts, build_number) for sorting."""
    clean = version.strip().split("+")[0].split("-")[0]
    parts: list[int] = []
    for token in clean.split("."):
        digits = re.sub(r"\D", "", token)
        parts.append(int(digits) if digits else 0)
    while len(parts) < 3:
        parts.append(0)
    build_num = 0
    if build_version is not None:
        digits = re.sub(r"\D", "", str(build_version))
        build_num = int(digits) if digits else 0
    return (tuple(parts), build_num)


def normalize_iso8601_utc(raw_date: str | None) -> str:
    """Validate and normalize an ISO 8601 timestamp to UTC 'Z' format."""
    if not raw_date:
        return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    candidate = raw_date.strip()
    if candidate.endswith("Z"):
        candidate = candidate[:-1] + "+00:00"
    parsed = datetime.fromisoformat(candidate)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def compute_sha256_and_size(file_path: Path) -> tuple[str, int]:
    """Compute SHA-256 hex digest and exact byte size of a file."""
    hasher = hashlib.sha256()
    size = 0
    with file_path.open("rb") as handle:
        while True:
            chunk = handle.read(1024 * 1024)
            if not chunk:
                break
            hasher.update(chunk)
            size += len(chunk)
    return hasher.hexdigest(), size


def extract_ipa_metadata(ipa_path: Path) -> dict[str, object]:
    """Extract Info.plist metadata, privacy strings, size, and SHA-256 from an .ipa."""
    if not ipa_path.is_file():
        raise FileNotFoundError(f"IPA file not found: {ipa_path}")

    sha256, size = compute_sha256_and_size(ipa_path)

    with zipfile.ZipFile(ipa_path, "r") as archive:
        info_plists = [
            name
            for name in archive.namelist()
            if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)
        ]
        if len(info_plists) != 1:
            raise ValueError(
                f"Expected exactly one Payload/*.app/Info.plist in {ipa_path}, "
                f"found {info_plists}"
            )

        app_dir = info_plists[0].rsplit("/", 1)[0]
        plist_data = plistlib.loads(archive.read(info_plists[0]))

        entitlements: list[str] = []
        xcent_path = f"{app_dir}/archived-expanded-entitlements.xcent"
        if xcent_path in archive.namelist():
            xcent_data = plistlib.loads(archive.read(xcent_path))
            if isinstance(xcent_data, dict):
                entitlements = sorted(str(key) for key in xcent_data.keys())

    bundle_id = str(plist_data.get("CFBundleIdentifier", "")).strip()
    version = str(plist_data.get("CFBundleShortVersionString", "")).strip()
    build_version = str(plist_data.get("CFBundleVersion", "")).strip()
    min_os = str(plist_data.get("MinimumOSVersion", "15.0")).strip() or "15.0"

    if not bundle_id or not version:
        raise ValueError(
            f"IPA {ipa_path} is missing CFBundleIdentifier or CFBundleShortVersionString"
        )

    privacy = {
        key: str(value).strip()
        for key, value in sorted(plist_data.items())
        if key.startswith("NS")
        and key.endswith("UsageDescription")
        and isinstance(value, str)
        and value.strip()
    }

    return {
        "bundleIdentifier": bundle_id,
        "version": version,
        "buildVersion": build_version,
        "minOSVersion": min_os,
        "size": size,
        "sha256": sha256,
        "entitlements": entitlements,
        "privacy": privacy,
    }


def extract_changelog_notes(
    changelog_path: Path,
    version: str,
    *,
    keep_markdown: bool = False,
) -> str | None:
    """Extract bullet lines for `version` from CHANGELOG.md when available."""
    if not changelog_path.is_file():
        return None
    text = changelog_path.read_text(encoding="utf-8")
    header_re = re.compile(rf"^##\s+\[{re.escape(version)}(?:\+[^\]]+)?\]")
    lines = text.splitlines()
    collecting = False
    collected: list[str] = []

    for line in lines:
        if collecting and line.startswith("## "):
            break
        if not collecting and header_re.match(line):
            collecting = True
            continue
        if not collecting:
            continue
        stripped = line.strip()
        if stripped.startswith("- "):
            bullet = stripped[2:].strip()
            if not keep_markdown:
                bullet = re.sub(r"\*\*([^*]+)\*\*", r"\1", bullet)
            collected.append(f"• {bullet}")

    return "\n".join(collected) if collected else None


def extract_fastlane_notes(
    changelogs_dir: Path,
    build_version: str,
) -> str | None:
    """Extract bullet lines from Fastlane <build_version>.txt when available."""
    if not build_version or not changelogs_dir.is_dir():
        return None
    changelog_file = changelogs_dir / f"{build_version}.txt"
    if not changelog_file.is_file():
        return None

    collected: list[str] = []
    for raw_line in changelog_file.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if not line or re.match(r"^what's new\b", line, re.IGNORECASE):
            continue
        if line.startswith(("- ", "• ")):
            collected.append(f"• {line[2:].strip()}")
        else:
            collected.append(f"• {line}")

    return "\n".join(collected) if collected else None


def resolve_release_notes(
    version: str,
    notes: str | None,
    notes_file: Path | None,
    changelog_path: Path,
    *,
    build_version: str = "",
    fastlane_changelogs_dir: Path = DEFAULT_FASTLANE_CHANGELOGS_DIR,
    keep_markdown: bool = False,
    fallback: str | None = None,
) -> str:
    """Resolve release notes from CLI arguments, CHANGELOG.md, or Fastlane."""
    if notes and notes.strip():
        return notes.strip()
    if notes_file and notes_file.is_file():
        content = notes_file.read_text(encoding="utf-8").strip()
        if content:
            return content
    from_changelog = extract_changelog_notes(
        changelog_path,
        version,
        keep_markdown=keep_markdown,
    )
    if from_changelog:
        return from_changelog
    from_fastlane = extract_fastlane_notes(fastlane_changelogs_dir, build_version)
    if from_fastlane:
        return from_fastlane
    return fallback or f"YALA v{version} (iOS Beta) release for AltStore and SideStore."


def render_github_release_notes(
    ipa_path: Path,
    *,
    notes: str | None = None,
    notes_file: Path | None = None,
    changelog_path: Path = DEFAULT_CHANGELOG_PATH,
    fastlane_changelogs_dir: Path = DEFAULT_FASTLANE_CHANGELOGS_DIR,
) -> str:
    """Render GitHub iOS beta release notes matching the project's template."""
    meta = extract_ipa_metadata(ipa_path)
    version = str(meta["version"])
    build_version = str(meta["buildVersion"])
    min_os = str(meta["minOSVersion"])
    build_suffix = f" (Build {build_version})" if build_version else ""
    highlights = resolve_release_notes(
        version,
        notes,
        notes_file,
        changelog_path,
        build_version=build_version,
        fastlane_changelogs_dir=fastlane_changelogs_dir,
        keep_markdown=True,
        fallback=f"• Experimental community beta build for iPhone and iPad (iOS {min_os}+).",
    )

    return (
        "This is an experimental community beta release of Yet Another LuCI App "
        f"for Apple iOS devices (iPhone and iPad), built from version {version}"
        f"{build_suffix}.\n\n"
        "### Highlights\n"
        f"{highlights}\n\n"
        "### Installation\n"
        f"This is an unsigned iOS package (`.ipa`). It can be sideloaded onto "
        f"compatible iPhones or iPads running iOS {min_os}+ using standard "
        "sideloading tools such as:\n"
        f"- **AltStore / SideStore** (Source URL: `{SOURCE_RAW_URL}`)\n"
        "- **Sideloadly**\n"
        "- **TrollStore**\n"
        "- Personal Apple Developer account signing or enterprise signing\n"
    )


def update_source(
    source_path: Path,
    ipa_path: Path,
    tag: str,
    *,
    release_date: str | None = None,
    download_url: str | None = None,
    notes: str | None = None,
    notes_file: Path | None = None,
    changelog_path: Path = DEFAULT_CHANGELOG_PATH,
    fastlane_changelogs_dir: Path = DEFAULT_FASTLANE_CHANGELOGS_DIR,
    add_news: bool = False,
) -> dict[str, object]:
    """Update altstore.json with metadata extracted from the given IPA."""
    source = json.loads(source_path.read_text(encoding="utf-8"))
    meta = extract_ipa_metadata(ipa_path)
    apps = source.get("apps")
    if not isinstance(apps, list) or not apps:
        raise ValueError("Source manifest must contain a non-empty 'apps' list")

    bundle_id = str(meta["bundleIdentifier"])
    app = next(
        (item for item in apps if item.get("bundleIdentifier") == bundle_id),
        None,
    )
    if app is None:
        raise ValueError(
            f"Bundle identifier '{bundle_id}' not found in {source_path}"
        )

    version = str(meta["version"])
    build_version = str(meta["buildVersion"])
    iso_date = normalize_iso8601_utc(release_date)
    resolved_url = (
        download_url.strip()
        if download_url
        else f"https://github.com/{GITHUB_REPO}/releases/download/{tag}/{ipa_path.name}"
    )
    resolved_notes = resolve_release_notes(
        version,
        notes,
        notes_file,
        changelog_path,
        build_version=build_version,
        fastlane_changelogs_dir=fastlane_changelogs_dir,
    )

    new_entry = {
        "version": version,
        "buildVersion": build_version,
        "date": iso_date,
        "localizedDescription": resolved_notes,
        "downloadURL": resolved_url,
        "size": meta["size"],
        "sha256": meta["sha256"],
        "minOSVersion": meta["minOSVersion"],
    }

    versions = [
        item
        for item in app.get("versions", [])
        if not (
            item.get("version") == version
            and str(item.get("buildVersion", "")) == build_version
        )
    ]
    versions.append(new_entry)
    versions.sort(
        key=lambda item: (
            parse_version_key(
                str(item.get("version", "")),
                item.get("buildVersion"),
            ),
            str(item.get("date", "")),
        ),
        reverse=True,
    )
    app["versions"] = versions

    latest = versions[0]
    app["version"] = latest["version"]
    if latest.get("buildVersion"):
        app["buildVersion"] = latest["buildVersion"]
    app["versionDate"] = latest["date"]
    app["versionDescription"] = latest.get("localizedDescription", "")
    app["downloadURL"] = latest["downloadURL"]
    app["size"] = latest["size"]

    is_latest = (
        latest.get("version") == version
        and str(latest.get("buildVersion", "")) == build_version
    )
    if is_latest:
        app["appPermissions"] = {
            "entitlements": meta["entitlements"],
            "privacy": meta["privacy"],
        }

    if add_news and is_latest:
        news_id = f"yala-{tag}"
        source["news"] = [
            {
                "title": f"YALA v{version} (iOS Beta) Available",
                "identifier": news_id,
                "caption": f"Version {version} (build {build_version or 'beta'}) is now available via AltStore & SideStore.",
                "date": iso_date,
                "tintColor": source.get("tintColor", "#C2410C"),
                "imageURL": source.get("headerURL", ""),
                "url": f"https://github.com/{GITHUB_REPO}/releases/tag/{tag}",
                "appID": bundle_id,
                "notify": True,
            }
        ]
    elif not add_news:
        source["news"] = []

    source_path.write_text(
        json.dumps(source, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    return new_entry


def _is_https_url(value: object) -> bool:
    return isinstance(value, str) and value.startswith("https://")


def _validate_screenshots(app: dict[str, object], prefix: str) -> list[str]:
    errors: list[str] = []
    screenshots = app.get("screenshots")
    if not isinstance(screenshots, dict):
        errors.append(f"{prefix}: 'screenshots' must be an object with iphone/ipad lists")
    else:
        for platform in ("iphone", "ipad"):
            items = screenshots.get(platform)
            if not isinstance(items, list) or not items:
                errors.append(f"{prefix}: screenshots.{platform} must be a non-empty list")
                continue
            for idx, item in enumerate(items):
                if not isinstance(item, dict):
                    errors.append(f"{prefix}: screenshots.{platform}[{idx}] must be an object")
                    continue
                if not _is_https_url(item.get("imageURL")):
                    errors.append(
                        f"{prefix}: screenshots.{platform}[{idx}].imageURL must be https://"
                    )
                for dim in ("width", "height"):
                    val = item.get(dim)
                    if not isinstance(val, int) or isinstance(val, bool) or val <= 0:
                        errors.append(
                            f"{prefix}: screenshots.{platform}[{idx}].{dim} must be a positive int"
                        )

    screenshot_urls = app.get("screenshotURLs")
    if not isinstance(screenshot_urls, list) or not screenshot_urls:
        errors.append(f"{prefix}: 'screenshotURLs' must be a non-empty list for SideStore")
    elif any(not _is_https_url(u) for u in screenshot_urls):
        errors.append(f"{prefix}: all 'screenshotURLs' entries must be https:// URLs")

    return errors


def _validate_versions(app: dict[str, object], prefix: str) -> list[str]:
    errors: list[str] = []
    versions = app.get("versions")
    if not isinstance(versions, list) or not versions:
        return [f"{prefix}: 'versions' must be a non-empty list"]

    prev_key: tuple[tuple[int, ...], int] | None = None
    for idx, ver in enumerate(versions):
        vprefix = f"{prefix}.versions[{idx}]"
        if not isinstance(ver, dict):
            errors.append(f"{vprefix}: must be an object")
            continue

        ver_str = ver.get("version")
        if not isinstance(ver_str, str) or not ver_str.strip():
            errors.append(f"{vprefix}: 'version' must be a non-empty string")
        else:
            key = parse_version_key(ver_str, ver.get("buildVersion"))
            if prev_key is not None and key > prev_key:
                errors.append(
                    f"{vprefix}: versions must be sorted newest-first "
                    f"({ver_str} appeared after older/lower version)"
                )
            prev_key = key

        raw_date = ver.get("date")
        if not isinstance(raw_date, str):
            errors.append(f"{vprefix}: 'date' must be an ISO 8601 string")
        else:
            try:
                normalize_iso8601_utc(raw_date)
            except ValueError as exc:
                errors.append(f"{vprefix}: invalid ISO 8601 date '{raw_date}': {exc}")

        if not _is_https_url(ver.get("downloadURL")):
            errors.append(f"{vprefix}: 'downloadURL' must be an https:// URL")

        size = ver.get("size")
        if not isinstance(size, int) or isinstance(size, bool) or size <= 0:
            errors.append(f"{vprefix}: 'size' must be a positive integer")

        sha256 = ver.get("sha256")
        if not isinstance(sha256, str) or not SHA256_RE.fullmatch(sha256):
            errors.append(f"{vprefix}: 'sha256' must be 64 lowercase hex chars")

        min_os = ver.get("minOSVersion")
        if not isinstance(min_os, str) or not min_os.strip():
            errors.append(f"{vprefix}: 'minOSVersion' must be a non-empty string")

    latest = versions[0]
    if isinstance(latest, dict):
        for field in ("version", "downloadURL", "size"):
            if app.get(field) != latest.get(field):
                errors.append(
                    f"{prefix}: top-level '{field}' ({app.get(field)!r}) must match "
                    f"versions[0].{field} ({latest.get(field)!r}) for SideStore compatibility"
                )
        if latest.get("buildVersion") and app.get("buildVersion") != latest.get("buildVersion"):
            errors.append(
                f"{prefix}: top-level 'buildVersion' must match versions[0].buildVersion"
            )

    return errors


def _validate_permissions(app: dict[str, object], prefix: str) -> list[str]:
    errors: list[str] = []
    perms = app.get("appPermissions")
    if not isinstance(perms, dict):
        return [f"{prefix}: 'appPermissions' must be an object"]

    entitlements = perms.get("entitlements")
    if not isinstance(entitlements, list) or any(
        not isinstance(item, str) for item in entitlements
    ):
        errors.append(f"{prefix}: appPermissions.entitlements must be a list of strings")

    privacy = perms.get("privacy")
    if not isinstance(privacy, dict) or not privacy:
        errors.append(f"{prefix}: appPermissions.privacy must be a non-empty object")
    else:
        for key, value in privacy.items():
            if not isinstance(key, str) or not isinstance(value, str) or not value.strip():
                errors.append(
                    f"{prefix}: appPermissions.privacy['{key}'] must be a non-empty string"
                )
    return errors


def _check_http_urls(source: dict[str, object]) -> list[str]:
    urls: list[str] = []
    for key in ("sourceURL", "iconURL", "headerURL"):
        if _is_https_url(source.get(key)):
            urls.append(str(source[key]))
    for app in source.get("apps", []):
        if _is_https_url(app.get("iconURL")):
            urls.append(str(app["iconURL"]))
        for shot in app.get("screenshotURLs", []):
            if _is_https_url(shot):
                urls.append(str(shot))
        for ver in app.get("versions", []):
            if _is_https_url(ver.get("downloadURL")):
                urls.append(str(ver["downloadURL"]))

    errors: list[str] = []
    seen: set[str] = set()
    for url in urls:
        if url in seen:
            continue
        seen.add(url)
        req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "YALA-SourceCheck/1.0"})
        try:
            with urllib.request.urlopen(req, timeout=15) as resp:
                if resp.status >= 400:
                    errors.append(f"HTTP {resp.status} for {url}")
        except urllib.error.HTTPError as exc:
            errors.append(f"HTTP {exc.code} for {url}")
        except urllib.error.URLError as exc:
            errors.append(f"Network error for {url}: {exc.reason}")
    return errors


def validate_source(source_path: Path, verify_urls: bool = False) -> list[str]:
    """Validate altstore.json against AltStore v2 & SideStore rules."""
    if not source_path.is_file():
        return [f"Source file not found: {source_path}"]

    try:
        source = json.loads(source_path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        return [f"Invalid JSON in {source_path}: {exc}"]

    if not isinstance(source, dict):
        return ["Root JSON value must be an object"]

    errors: list[str] = []
    for key in ("name", "identifier", "subtitle", "description"):
        val = source.get(key)
        if not isinstance(val, str) or not val.strip():
            errors.append(f"Root '{key}' must be a non-empty string")

    for url_key in ("sourceURL", "iconURL", "headerURL", "website"):
        if not _is_https_url(source.get(url_key)):
            errors.append(f"Root '{url_key}' must be an https:// URL")

    fedi_username = source.get("fediUsername")
    if fedi_username is not None and (
        not isinstance(fedi_username, str)
        or not re.fullmatch(r"[A-Za-z0-9_]+", fedi_username)
    ):
        errors.append(
            "Root 'fediUsername' must contain only letters, digits, or underscores"
        )

    apps = source.get("apps")
    if not isinstance(apps, list) or not apps:
        errors.append("Root 'apps' must be a non-empty list")
        return errors

    for idx, app in enumerate(apps):
        prefix = f"apps[{idx}]"
        if not isinstance(app, dict):
            errors.append(f"{prefix}: must be an object")
            continue
        if app.get("beta") is True or "patreon" in app:
            errors.append(f"{prefix}: must not enable 'beta' or 'patreon' gating")
        for req_key in (
            "name",
            "bundleIdentifier",
            "developerName",
            "subtitle",
            "localizedDescription",
        ):
            val = app.get(req_key)
            if not isinstance(val, str) or not val.strip():
                errors.append(f"{prefix}.{req_key} must be a non-empty string")
        if not _is_https_url(app.get("iconURL")):
            errors.append(f"{prefix}.iconURL must be an https:// URL")

        errors.extend(_validate_screenshots(app, prefix))
        errors.extend(_validate_permissions(app, prefix))
        errors.extend(_validate_versions(app, prefix))

    news = source.get("news")
    if news is not None:
        if not isinstance(news, list):
            errors.append("Root 'news' must be a list")
        elif len(news) > 1:
            errors.append("Root 'news' must not retain past release announcements")
        elif len(news) == 1:
            latest_versions = apps[0].get("versions") if isinstance(apps[0], dict) else None
            latest_date = (
                latest_versions[0].get("date")
                if isinstance(latest_versions, list) and latest_versions
                else None
            )
            if not isinstance(news[0], dict) or (
                latest_date and news[0].get("date") != latest_date
            ):
                errors.append("Root 'news[0]' must match the latest release date")

    if verify_urls and not errors:
        errors.extend(_check_http_urls(source))

    return errors


def build_sidestore_community_entry(
    source_path: Path,
    bundle_id: str = EXPECTED_BUNDLE_ID,
) -> dict[str, object]:
    """Return a clean app entry suitable for SideStore/Community-Source PRs."""
    source = json.loads(source_path.read_text(encoding="utf-8"))
    for app in source.get("apps", []):
        if app.get("bundleIdentifier") == bundle_id:
            entry = dict(app)
            tint = str(entry.get("tintColor", "")).lstrip("#")
            if tint:
                entry["tintColor"] = tint
            return entry
    raise ValueError(f"App '{bundle_id}' not found in {source_path}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate or update the AltStore & SideStore source manifest.",
    )
    parser.add_argument(
        "--source",
        type=Path,
        default=DEFAULT_SOURCE_PATH,
        help="Path to altstore.json (default: altstore.json)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Validate source manifest schema and invariants",
    )
    parser.add_argument(
        "--verify-urls",
        action="store_true",
        help="With --check, also issue HTTP HEAD requests to verify remote URLs",
    )
    parser.add_argument(
        "--print-sidestore-entry",
        action="store_true",
        help="Print app JSON formatted for SideStore/Community-Source submission",
    )
    parser.add_argument(
        "--ipa",
        type=Path,
        help="Path to compiled .ipa file to insert/update in the source manifest",
    )
    parser.add_argument(
        "--tag",
        help="GitHub release tag for the .ipa (e.g. v2.10.1-beta-ipa)",
    )
    parser.add_argument(
        "--date",
        help="ISO 8601 release timestamp (defaults to current UTC time)",
    )
    parser.add_argument(
        "--download-url",
        help="Explicit HTTPS download URL override for the .ipa",
    )
    parser.add_argument(
        "--notes",
        help="Release notes text for this version",
    )
    parser.add_argument(
        "--notes-file",
        type=Path,
        help="File containing release notes for this version",
    )
    parser.add_argument(
        "--changelog",
        type=Path,
        default=DEFAULT_CHANGELOG_PATH,
        help="Fallback CHANGELOG.md path (default: CHANGELOG.md)",
    )
    parser.add_argument(
        "--fastlane-changelogs-dir",
        type=Path,
        default=DEFAULT_FASTLANE_CHANGELOGS_DIR,
        help="Fallback Fastlane en-US changelogs directory",
    )
    parser.add_argument(
        "--write-release-notes",
        type=Path,
        help="Write formatted GitHub iOS beta release notes for --ipa to this path",
    )
    parser.add_argument(
        "--add-news",
        action="store_true",
        help="Prepend/update a release announcement in the source 'news' array",
    )

    args = parser.parse_args(argv)

    if args.print_sidestore_entry:
        entry = build_sidestore_community_entry(args.source)
        print(json.dumps(entry, indent=2, ensure_ascii=False))
        return 0

    if args.write_release_notes:
        if not args.ipa:
            parser.error("--ipa is required when using --write-release-notes")
        rendered = render_github_release_notes(
            args.ipa,
            notes=args.notes,
            notes_file=args.notes_file,
            changelog_path=args.changelog,
            fastlane_changelogs_dir=args.fastlane_changelogs_dir,
        )
        args.write_release_notes.parent.mkdir(parents=True, exist_ok=True)
        args.write_release_notes.write_text(rendered, encoding="utf-8")
        print(f"Wrote release notes to {args.write_release_notes}")

    if args.ipa and (args.tag or not args.write_release_notes):
        if not args.tag:
            parser.error("--tag is required when updating altstore.json from --ipa")
        added = update_source(
            args.source,
            args.ipa,
            args.tag,
            release_date=args.date,
            download_url=args.download_url,
            notes=args.notes,
            notes_file=args.notes_file,
            changelog_path=args.changelog,
            fastlane_changelogs_dir=args.fastlane_changelogs_dir,
            add_news=args.add_news,
        )
        print(
            f"Updated {args.source}: version={added['version']} "
            f"(build {added['buildVersion']}), size={added['size']}"
        )
        if not args.check:
            return 0

    if args.check or not args.ipa:
        errors = validate_source(args.source, verify_urls=args.verify_urls)
        if errors:
            for err in errors:
                print(f"ERROR: {err}", file=sys.stderr)
            return 1
        print(f"OK: {args.source} is valid for AltStore and SideStore.")
        return 0

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
