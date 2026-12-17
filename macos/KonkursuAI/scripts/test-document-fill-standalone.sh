#!/bin/bash
set -euo pipefail
PACKAGE="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${1:?Nurodykite tuščią testinių failų aplanką}"
PYTHON="${PYTHON:-python3}"
mkdir -p "$OUTPUT"
"$PYTHON" "$PACKAGE/Tests/Standalone/document_fixtures.py" create "$OUTPUT"
swiftc "$PACKAGE/Sources/KonkursuAI/DocumentFiller.swift" \
  -parse-as-library -I "$PACKAGE/Sources/CSQLite" \
  "$PACKAGE/Sources/KonkursuAI/Core.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalTenderAgent.swift" \
  "$PACKAGE/Sources/KonkursuAI/Costing.swift" \
  "$PACKAGE/Sources/KonkursuAI/DocumentProcessor.swift" \
  "$PACKAGE/Sources/KonkursuAI/DraftProposalPackage.swift" \
  "$PACKAGE/Sources/KonkursuAI/TemplateMappings.swift" \
  "$PACKAGE/Sources/KonkursuAI/TesseractOCR.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalModel.swift" \
  "$PACKAGE/Sources/KonkursuAI/TenderWorkflow.swift" \
  "$PACKAGE/Sources/KonkursuAI/PriceListImport.swift" \
  "$PACKAGE/Tests/Standalone/DocumentFillCheck.swift" -o "$OUTPUT/document-fill-check"
"$OUTPUT/document-fill-check" "$OUTPUT"
"$PYTHON" "$PACKAGE/Tests/Standalone/document_fixtures.py" verify "$OUTPUT"
