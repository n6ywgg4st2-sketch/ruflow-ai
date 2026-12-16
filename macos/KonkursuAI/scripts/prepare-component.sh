#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PACKAGE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
COMPONENT="${1:?Nurodykite OCR arba AI}"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/konkursuai-components.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT

case "$COMPONENT" in
    OCR)
        brew install tesseract
        PREFIX="$(brew --prefix tesseract)"
        python3 "$SCRIPT_DIR/bundle-macos-dependencies.py" "$PREFIX/bin/tesseract" "$TEMP/OCR"
        mkdir -p "$TEMP/OCR/tessdata"
        REV="87416418657359cb625c412a48b6e1d6d41c29bd"
        for lang in lit eng osd; do
            curl --fail --location --retry 3 --silent --show-error \
                "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/$REV/$lang.traineddata" \
                --output "$TEMP/OCR/tessdata/$lang.traineddata"
        done
        curl --fail --location --retry 3 --silent --show-error \
            "https://raw.githubusercontent.com/tesseract-ocr/tessdata_fast/$REV/LICENSE" \
            --output "$TEMP/OCR/tessdata/LICENSE"
        "$TEMP/OCR/bin/tesseract" --tessdata-dir "$TEMP/OCR/tessdata" --list-langs
        for lang in lit eng osd; do
            "$TEMP/OCR/bin/tesseract" --tessdata-dir "$TEMP/OCR/tessdata" --list-langs | grep -Fx "$lang"
        done
        ;;
    AI)
        brew install llama.cpp
        PREFIX="$(brew --prefix llama.cpp)"
        python3 "$SCRIPT_DIR/bundle-macos-dependencies.py" "$PREFIX/bin/llama-cli" "$TEMP/AI"
        "$TEMP/AI/bin/llama-cli" --version
        ;;
    *) echo "Nežinomas komponentas: $COMPONENT" >&2; exit 2 ;;
esac

mkdir -p "$TEMP/$COMPONENT/licenses"
brew info --json=v2 "$([[ "$COMPONENT" == OCR ]] && echo tesseract || echo llama.cpp)" > "$TEMP/$COMPONENT/licenses/homebrew-formula.json"
if [[ -f "$PREFIX/LICENSE" ]]; then cp "$PREFIX/LICENSE" "$TEMP/$COMPONENT/licenses/"; fi
cp -R "$TEMP/$COMPONENT/." "$PACKAGE_DIR/Sources/KonkursuAI/Resources/$COMPONENT/"
