#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_DIR="${1:-$PACKAGE_DIR/build}"
ARCH="$(uname -m)"
DMG="$OUTPUT_DIR/KonkursuAI-$ARCH.dmg"
"$SCRIPT_DIR/build.sh" "$OUTPUT_DIR"
mkdir -p "$OUTPUT_DIR"
codesign --verify --deep --strict "$OUTPUT_DIR/KonkursuAI.app"
hdiutil create -volname KonkursuAI -srcfolder "$OUTPUT_DIR/KonkursuAI.app" \
    -ov -format UDZO "$DMG"
printf 'DMG paruoštas: %s\n' "$DMG"
