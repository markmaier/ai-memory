#!/usr/bin/env bash
# Deterministic code-quality report for fork-owned code (see `make quality`).
# Output: reports/quality/{summary.md,functions.json}. No timestamps; sorted; pinned tool.
set -euo pipefail
cd "$(dirname "$0")/.."

LIZARD_VERSION="1.26.1"
OUT="reports/quality"
mkdir -p "$OUT"

# -l: languages; -x: exclusions; --csv: machine-readable. LC_ALL pins sort order.
export LC_ALL=C
uvx --quiet "lizard==${LIZARD_VERSION}" --csv -l python -l typescript -l tsx \
  -x "*/node_modules/*" -x "*/.next/*" -x "*/.venv/*" -x "*/__pycache__/*" \
  -x "*.d.ts" -x "*/.omc/*" -x "*/.omo/*" \
  server mcp/src > "$OUT/raw.csv"

python3 -I scripts/quality_report.py "$OUT/raw.csv" "$OUT" "$LIZARD_VERSION"
rm -f "$OUT/raw.csv"
echo "Report written to $OUT/summary.md and $OUT/functions.json"