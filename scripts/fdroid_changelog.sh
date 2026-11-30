#!/bin/sh
# Copyright (C) 2026 @nightcodex7
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Syncs or validates F-Droid ABI-split Fastlane changelog files (<N>1.txt,
# <N>2.txt, <N>3.txt, and default.txt) from <N>.txt using build number N in
# pubspec.yaml. Enforces F-Droid's 500-byte plain-text limit.

set -eu

PUBSPEC_PATH="pubspec.yaml"
CHANGELOGS_DIR="fastlane/metadata/android/en-US/changelogs"
MAX_BYTES=500
CHECK_ONLY=0

usage() {
    cat <<EOF
Usage: sh $0 [--check] [--pubspec PATH] [--changelogs-dir DIR]
  --check           Verify N.txt <= 500 bytes and N1/N2/N3/default.txt match N.txt
  --pubspec PATH    Path to pubspec.yaml (default: pubspec.yaml)
  --changelogs-dir  Path to en-US changelogs directory
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --check)
            CHECK_ONLY=1
            shift
            ;;
        --pubspec)
            [ $# -ge 2 ] || { echo "Error: --pubspec requires a value" >&2; exit 2; }
            PUBSPEC_PATH="$2"
            shift 2
            ;;
        --changelogs-dir)
            [ $# -ge 2 ] || { echo "Error: --changelogs-dir requires a value" >&2; exit 2; }
            CHANGELOGS_DIR="$2"
            shift 2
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

if [ ! -f "$PUBSPEC_PATH" ]; then
    echo "Error: pubspec not found at '$PUBSPEC_PATH'" >&2
    exit 1
fi

BUILD_NUM=$(sed -n 's/^version:[[:space:]]*[^+]*+\([0-9][0-9]*\).*/\1/p' "$PUBSPEC_PATH" | head -n 1)
if [ -z "$BUILD_NUM" ]; then
    echo "Error: could not parse build number N from 'version: X.Y.Z+N' in '$PUBSPEC_PATH'" >&2
    exit 1
fi

SRC_FILE="${CHANGELOGS_DIR}/${BUILD_NUM}.txt"
if [ ! -f "$SRC_FILE" ]; then
    echo "Error: missing source changelog '$SRC_FILE' for build number $BUILD_NUM" >&2
    exit 1
fi

BYTE_COUNT=$(wc -c < "$SRC_FILE" | tr -d '[:space:]')
if [ "$BYTE_COUNT" -le 0 ]; then
    echo "Error: source changelog '$SRC_FILE' is empty" >&2
    exit 1
fi

if [ "$BYTE_COUNT" -gt "$MAX_BYTES" ]; then
    echo "Error: '$SRC_FILE' is $BYTE_COUNT bytes (max $MAX_BYTES bytes allowed by F-Droid)" >&2
    exit 1
fi

TARGETS="${CHANGELOGS_DIR}/${BUILD_NUM}1.txt ${CHANGELOGS_DIR}/${BUILD_NUM}2.txt ${CHANGELOGS_DIR}/${BUILD_NUM}3.txt ${CHANGELOGS_DIR}/default.txt"

if [ "$CHECK_ONLY" -eq 1 ]; then
    OUT_OF_SYNC=0
    for target in $TARGETS; do
        if [ ! -f "$target" ]; then
            echo "Error: missing changelog '$target'" >&2
            OUT_OF_SYNC=1
        elif ! cmp -s "$SRC_FILE" "$target"; then
            echo "Error: '$target' is out of sync with '$SRC_FILE'" >&2
            OUT_OF_SYNC=1
        fi
    done
    if [ "$OUT_OF_SYNC" -ne 0 ]; then
        echo "Run: sh scripts/fdroid_changelog.sh" >&2
        exit 1
    fi
    echo "OK: F-Droid changelogs for build $BUILD_NUM ($BYTE_COUNT/$MAX_BYTES bytes) are in sync."
    exit 0
fi

for target in $TARGETS; do
    cp "$SRC_FILE" "$target"
done

echo "Synced ${BUILD_NUM}1.txt, ${BUILD_NUM}2.txt, ${BUILD_NUM}3.txt, and default.txt from $SRC_FILE ($BYTE_COUNT/$MAX_BYTES bytes)."
