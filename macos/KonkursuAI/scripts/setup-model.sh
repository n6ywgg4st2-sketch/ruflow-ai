#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 || ! -f "$1" || "${1##*.}" != "gguf" ]]; then
    printf 'Naudojimas: %s /kelias/iki/modelio.gguf\n' "$0" >&2
    exit 2
fi

DESTINATION="$HOME/Library/Application Support/KonkursuAI/Models"
mkdir -p "$DESTINATION"
MODEL="$DESTINATION/$(basename "$1")"
if [[ -e "$MODEL" ]]; then
    printf 'Modelis jau yra: %s\n' "$MODEL" >&2
    exit 1
fi
cp "$1" "$MODEL"
shasum -a 256 "$MODEL"
printf 'Modelis nukopijuotas į: %s\n' "$MODEL"
