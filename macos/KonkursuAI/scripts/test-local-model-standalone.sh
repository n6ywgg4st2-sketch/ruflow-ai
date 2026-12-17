#!/bin/bash
set -euo pipefail
PACKAGE="$(cd "$(dirname "$0")/.." && pwd)"
LLAMA="${1:?Nurodykite llama-cli kelią}"
MODEL="${2:?Nurodykite GGUF modelio kelią}"
BIN="$(mktemp "${TMPDIR:-/tmp}/konkursuai-model-test.XXXXXX")"
trap 'rm -f "$BIN"' EXIT
swiftc -parse-as-library -I "$PACKAGE/Sources/CSQLite" \
  "$PACKAGE/Sources/KonkursuAI/Core.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalTenderAgent.swift" \
  "$PACKAGE/Sources/KonkursuAI/Costing.swift" \
  "$PACKAGE/Sources/KonkursuAI/DocumentFiller.swift" \
  "$PACKAGE/Sources/KonkursuAI/DocumentProcessor.swift" \
  "$PACKAGE/Sources/KonkursuAI/TesseractOCR.swift" \
  "$PACKAGE/Sources/KonkursuAI/LocalModel.swift" \
  "$PACKAGE/Sources/KonkursuAI/TenderWorkflow.swift" \
  "$PACKAGE/Tests/Standalone/LocalModelCheck.swift" -o "$BIN"
if [[ $# -ge 3 ]]; then
  "$BIN" "$LLAMA" "$MODEL" "$3"
else
  "$BIN" "$LLAMA" "$MODEL"
fi
