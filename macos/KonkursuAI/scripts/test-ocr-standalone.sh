#!/bin/bash
set -euo pipefail

PACKAGE="$(cd "$(dirname "$0")/.." && pwd)"
COMPONENT="${1:?Nurodykite OCR komponento katalogą}"
OUTPUT="${2:?Nurodykite naują testų katalogą}"
APP="$OUTPUT/OCRCheck.app/Contents"
if [[ -e "$OUTPUT/OCRCheck.app" ]]; then
    echo "Pasirinkite naują OCR testų katalogą." >&2
    exit 1
fi
mkdir -p "$APP/MacOS" "$APP/Resources"
cp "$PACKAGE/Packaging/Info.plist" "$APP/Info.plist"
ditto "$COMPONENT" "$APP/Resources/OCR"
swiftc -parse-as-library -I "$PACKAGE/Sources/CSQLite" \
  "$PACKAGE/Sources/KonkursuAI/DocumentFiller.swift" \
  "$PACKAGE/Sources/KonkursuAI/Core.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalTenderAgent.swift" \
  "$PACKAGE/Sources/KonkursuAI/Costing.swift" \
  "$PACKAGE/Sources/KonkursuAI/DocumentProcessor.swift" \
  "$PACKAGE/Sources/KonkursuAI/TesseractOCR.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalModel.swift" \
  "$PACKAGE/Sources/KonkursuAI/TenderWorkflow.swift" \
  "$PACKAGE/Sources/KonkursuAI/PriceListImport.swift" \
  "$PACKAGE/Tests/Standalone/OCRCheck.swift" -o "$APP/MacOS/OCRCheck"
if [[ "${KONKURSUAI_TEST_OFFLINE:-0}" == "1" ]]; then
    /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network*)' \
        "$APP/MacOS/OCRCheck" "$OUTPUT"
else
    "$APP/MacOS/OCRCheck" "$OUTPUT"
fi
