#!/bin/sh
# Copyright (C) 2026 @nightcodex7
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Verifies merged or compiled Android manifest invariants for release gates:
# - Supports source/merged XML (--manifest), compiled APK (--apk via apkanalyzer),
#   and compiled AAB (--aab via bundletool).
# - Verifies minSdkVersion == 24 (configurable), targetSdkVersion matches expected
#   phase (36 or 37), INTERNET permission is present, networkSecurityConfig is set,
#   and ACCESS_LOCAL_NETWORK + usesCleartextTraffic match targetSdk phase rules.

set -eu

MODE=""
INPUT_PATH=""
EXPECTED_TARGET=""
EXPECTED_MIN=24
EXPECTED_PACKAGE="com.nightcode.luci"
EXPECTED_VERSION_CODE=""
PUBSPEC_PATH=""
ALLOW_ABI_SPLIT_VC=0
GRADLE_FILE="android/app/build.gradle.kts"
REQUIRE_USES_SDK=0

usage() {
    cat <<EOF
Usage: sh $0 (--manifest PATH | --apk PATH | --aab PATH) [options]
  --manifest PATH                 Path to AndroidManifest.xml (source or merged)
  --apk PATH                      Path to compiled .apk (requires apkanalyzer)
  --aab PATH                      Path to compiled .aab (requires bundletool or BUNDLETOOL_JAR)
  --expected-target SDK           Assert targetSdkVersion equals SDK (e.g. 36 or 37)
  --expected-min SDK              Assert minSdkVersion equals SDK (default: 24)
  --expected-package PKG          Assert manifest package equals PKG (default: com.nightcode.luci)
  --expected-version-code CODE    Assert versionCode matches CODE (compiled/merged manifests)
  --pubspec PATH                  Read build number (+CODE) from pubspec.yaml for versionCode check
  --allow-abi-split-version-code  Allow versionCode to equal CODE*10+{1,2,3}
  --gradle PATH                   Gradle build file for source manifest targetSdk lookup
  --require-uses-sdk              Fail if <uses-sdk> is missing even in --manifest mode
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --manifest)
            [ $# -ge 2 ] || { echo "Error: --manifest requires a value" >&2; exit 2; }
            MODE="manifest"
            INPUT_PATH="$2"
            shift 2
            ;;
        --apk)
            [ $# -ge 2 ] || { echo "Error: --apk requires a value" >&2; exit 2; }
            MODE="apk"
            INPUT_PATH="$2"
            shift 2
            ;;
        --aab)
            [ $# -ge 2 ] || { echo "Error: --aab requires a value" >&2; exit 2; }
            MODE="aab"
            INPUT_PATH="$2"
            shift 2
            ;;
        --expected-target)
            [ $# -ge 2 ] || { echo "Error: --expected-target requires a value" >&2; exit 2; }
            EXPECTED_TARGET="$2"
            shift 2
            ;;
        --expected-min)
            [ $# -ge 2 ] || { echo "Error: --expected-min requires a value" >&2; exit 2; }
            EXPECTED_MIN="$2"
            shift 2
            ;;
        --expected-package)
            [ $# -ge 2 ] || { echo "Error: --expected-package requires a value" >&2; exit 2; }
            EXPECTED_PACKAGE="$2"
            shift 2
            ;;
        --expected-version-code)
            [ $# -ge 2 ] || { echo "Error: --expected-version-code requires a value" >&2; exit 2; }
            EXPECTED_VERSION_CODE="$2"
            shift 2
            ;;
        --pubspec)
            [ $# -ge 2 ] || { echo "Error: --pubspec requires a value" >&2; exit 2; }
            PUBSPEC_PATH="$2"
            shift 2
            ;;
        --allow-abi-split-version-code)
            ALLOW_ABI_SPLIT_VC=1
            shift
            ;;
        --gradle)
            [ $# -ge 2 ] || { echo "Error: --gradle requires a value" >&2; exit 2; }
            GRADLE_FILE="$2"
            shift 2
            ;;
        --require-uses-sdk)
            REQUIRE_USES_SDK=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Error: Unknown option '$1'" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ -z "$MODE" ] || [ -z "$INPUT_PATH" ]; then
    echo "Error: One of --manifest, --apk, or --aab is required." >&2
    usage >&2
    exit 2
fi

if [ ! -f "$INPUT_PATH" ]; then
    echo "Error: File not found: $INPUT_PATH" >&2
    exit 1
fi

if [ -n "$PUBSPEC_PATH" ] && [ -z "$EXPECTED_VERSION_CODE" ]; then
    if [ ! -f "$PUBSPEC_PATH" ]; then
        echo "Error: pubspec file not found: $PUBSPEC_PATH" >&2
        exit 1
    fi
    EXPECTED_VERSION_CODE=$(python3 - "$PUBSPEC_PATH" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
m = re.search(r"^\s*version:\s*[^\s+]+\+(\d+)\s*(?:#.*)?$", text, re.MULTILINE)
if not m:
    print("Error: could not parse build number (+N) from pubspec.yaml", file=sys.stderr)
    sys.exit(1)
print(m.group(1))
PY
)
fi

find_apkanalyzer() {
    if command -v apkanalyzer >/dev/null 2>&1; then
        command -v apkanalyzer
        return 0
    fi
    for sdk_dir in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}"; do
        if [ -n "$sdk_dir" ] && [ -x "$sdk_dir/cmdline-tools/latest/bin/apkanalyzer" ]; then
            printf '%s\n' "$sdk_dir/cmdline-tools/latest/bin/apkanalyzer"
            return 0
        fi
        if [ -n "$sdk_dir" ] && [ -d "$sdk_dir/cmdline-tools" ]; then
            for candidate in "$sdk_dir"/cmdline-tools/*/bin/apkanalyzer; do
                if [ -x "$candidate" ]; then
                    printf '%s\n' "$candidate"
                    return 0
                fi
            done
        fi
    done
    return 1
}

TMP_XML=$(mktemp)
cleanup() {
    rm -f "$TMP_XML"
}
trap cleanup EXIT

case "$MODE" in
    manifest)
        cp "$INPUT_PATH" "$TMP_XML"
        ;;
    apk)
        REQUIRE_USES_SDK=1
        APKANALYZER_BIN=$(find_apkanalyzer) || {
            echo "Error: apkanalyzer not found in PATH or ANDROID_HOME/ANDROID_SDK_ROOT." >&2
            exit 1
        }
        "$APKANALYZER_BIN" manifest print "$INPUT_PATH" > "$TMP_XML"
        ;;
    aab)
        REQUIRE_USES_SDK=1
        if BUNDLETOOL_BIN=$(command -v bundletool 2>/dev/null); then
            "$BUNDLETOOL_BIN" dump manifest --module=base --bundle="$INPUT_PATH" > "$TMP_XML"
        elif [ -n "${BUNDLETOOL_JAR:-}" ] && [ -f "$BUNDLETOOL_JAR" ]; then
            java -jar "$BUNDLETOOL_JAR" dump manifest --module=base --bundle="$INPUT_PATH" > "$TMP_XML"
        else
            echo "Error: bundletool (or BUNDLETOOL_JAR) not found to inspect $INPUT_PATH." >&2
            exit 1
        fi
        ;;
esac

python3 - "$TMP_XML" "$MODE" "$EXPECTED_TARGET" "$EXPECTED_MIN" "$EXPECTED_PACKAGE" \
    "$EXPECTED_VERSION_CODE" "$ALLOW_ABI_SPLIT_VC" "$GRADLE_FILE" "$REQUIRE_USES_SDK" \
    "$INPUT_PATH" <<'PY'
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

(
    xml_path,
    mode,
    expected_target_raw,
    expected_min_raw,
    expected_pkg,
    expected_vc_raw,
    allow_abi_split_raw,
    gradle_path,
    require_uses_sdk_raw,
    display_input,
) = sys.argv[1:11]

ANDROID_NS = "{http://schemas.android.com/apk/res/android}"

def android_attr(elem, name):
    return elem.attrib.get(f"{ANDROID_NS}{name}") or elem.attrib.get(f"android:{name}")

try:
    tree = ET.parse(xml_path)
    root = tree.getroot()
except ET.ParseError as exc:
    print(f"FAIL [{display_input}]: Invalid manifest XML: {exc}", file=sys.stderr)
    sys.exit(1)

if root.tag != "manifest":
    print(f"FAIL [{display_input}]: Expected root <manifest>, found <{root.tag}>", file=sys.stderr)
    sys.exit(1)

errors = []

pkg = root.attrib.get("package")
if pkg and expected_pkg and pkg != expected_pkg:
    errors.append(f"manifest package='{pkg}' does not equal expected '{expected_pkg}'")

expected_min = int(expected_min_raw)
expected_target = int(expected_target_raw) if expected_target_raw else None
require_uses_sdk = require_uses_sdk_raw == "1"

uses_sdk = root.find("uses-sdk")
detected_target = None
detected_min = None

if uses_sdk is not None:
    min_raw = android_attr(uses_sdk, "minSdkVersion")
    target_raw = android_attr(uses_sdk, "targetSdkVersion")
    if min_raw is None:
        errors.append("<uses-sdk> missing android:minSdkVersion")
    else:
        try:
            detected_min = int(min_raw, 0)
            if detected_min != expected_min:
                errors.append(f"minSdkVersion={detected_min} does not equal expected {expected_min}")
        except ValueError:
            errors.append(f"non-integer android:minSdkVersion='{min_raw}'")

    if target_raw is None:
        errors.append("<uses-sdk> missing android:targetSdkVersion")
    else:
        try:
            detected_target = int(target_raw, 0)
        except ValueError:
            errors.append(f"non-integer android:targetSdkVersion='{target_raw}'")
else:
    if require_uses_sdk:
        errors.append("<uses-sdk> is missing from compiled/merged manifest")
    else:
        gradle_file = Path(gradle_path)
        if gradle_file.is_file():
            gradle_text = gradle_file.read_text(encoding="utf-8")
            m = re.search(r"\btargetSdk\s*=\s*(\d+)", gradle_text)
            if m:
                detected_target = int(m.group(1))

if expected_target is not None:
    if detected_target is None:
        errors.append(f"could not determine targetSdkVersion to verify expected target {expected_target}")
    elif detected_target != expected_target:
        errors.append(f"targetSdkVersion={detected_target} does not equal expected {expected_target}")
    effective_target = expected_target
else:
    effective_target = detected_target

if effective_target is None:
    errors.append("unable to resolve effective targetSdkVersion (pass --expected-target or inspect merged manifest)")
else:
    if effective_target < 36:
        errors.append(f"targetSdkVersion={effective_target} is below minimum baseline 36")

if expected_vc_raw:
    vc_raw = android_attr(root, "versionCode")
    if vc_raw is None:
        errors.append("manifest missing android:versionCode")
    else:
        try:
            vc = int(vc_raw, 0)
            exp_vc = int(expected_vc_raw)
            allowed = {exp_vc}
            if allow_abi_split_raw == "1":
                allowed.update({exp_vc * 10 + 1, exp_vc * 10 + 2, exp_vc * 10 + 3})
            if vc not in allowed:
                errors.append(f"versionCode={vc} not in allowed set {sorted(allowed)}")
        except ValueError:
            errors.append(f"non-integer android:versionCode='{vc_raw}'")

permissions = {}
for tag in ("uses-permission", "uses-permission-sdk-23"):
    for perm in root.findall(tag):
        name = android_attr(perm, "name")
        if name:
            permissions.setdefault(name, []).append(perm)

if "android.permission.INTERNET" not in permissions:
    errors.append("missing required permission android.permission.INTERNET")
else:
    for entry in permissions["android.permission.INTERNET"]:
        max_sdk = android_attr(entry, "maxSdkVersion")
        if max_sdk is not None:
            errors.append(f"android.permission.INTERNET must not declare maxSdkVersion='{max_sdk}'")

local_net_entries = permissions.get("android.permission.ACCESS_LOCAL_NETWORK", [])
if effective_target is not None:
    if effective_target < 37:
        if local_net_entries:
            errors.append(
                f"android.permission.ACCESS_LOCAL_NETWORK must be absent for targetSdk={effective_target} (< 37)"
            )
    else:
        if len(local_net_entries) != 1:
            errors.append(
                f"expected exactly 1 android.permission.ACCESS_LOCAL_NETWORK for targetSdk={effective_target}, found {len(local_net_entries)}"
            )
        else:
            max_sdk = android_attr(local_net_entries[0], "maxSdkVersion")
            if max_sdk is not None:
                errors.append(
                    f"android.permission.ACCESS_LOCAL_NETWORK must not declare maxSdkVersion='{max_sdk}'"
                )

app = root.find("application")
if app is None:
    errors.append("missing <application> element")
else:
    nsc = android_attr(app, "networkSecurityConfig")
    if not nsc:
        errors.append("<application> missing android:networkSecurityConfig")
    elif mode == "manifest" and nsc != "@xml/network_security_config":
        errors.append(f"unexpected android:networkSecurityConfig='{nsc}' in XML manifest")

    cleartext = android_attr(app, "usesCleartextTraffic")
    if effective_target is not None and effective_target >= 37 and cleartext == "true":
        errors.append(
            f"android:usesCleartextTraffic='true' must be removed for targetSdk={effective_target} (>= 37)"
        )

if errors:
    print(f"FAIL [{display_input}] (mode={mode}, targetSdk={effective_target}):", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

min_desc = str(detected_min) if detected_min is not None else "gradle-default"
print(
    f"PASS [{display_input}] (mode={mode}, minSdk={min_desc}, targetSdk={effective_target}, "
    f"ACCESS_LOCAL_NETWORK={'present' if local_net_entries else 'absent'})"
)
PY
