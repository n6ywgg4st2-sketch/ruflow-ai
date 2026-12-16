#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR="${1:-$PACKAGE_DIR/build}"
APP_DIR="$OUTPUT_DIR/KonkursuAI.app"

swift build --package-path "$PACKAGE_DIR" --configuration release
BIN_DIR="$(swift build --package-path "$PACKAGE_DIR" --configuration release --show-bin-path)"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_DIR/KonkursuAI" "$APP_DIR/Contents/MacOS/KonkursuAI"
cp "$PACKAGE_DIR/Packaging/Info.plist" "$APP_DIR/Contents/Info.plist"

RESOURCE_BUNDLE="$BIN_DIR/KonkursuAI_KonkursuAI.bundle"
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
    printf 'Nerastas programos išteklių paketas: %s\n' "$RESOURCE_BUNDLE" >&2
    exit 1
fi
ditto "$RESOURCE_BUNDLE" "$APP_DIR/Contents/Resources/KonkursuAI_KonkursuAI.bundle"

codesign --force --deep --sign - "$APP_DIR"
printf 'Programa paruošta: %s\n' "$APP_DIR"
