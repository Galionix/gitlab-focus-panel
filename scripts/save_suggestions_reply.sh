#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${BASE_DIR}/sources/suggestions/replies"
INPUT_PATH="${1:-}"
CONTEXT_STEM="${2:-}"
TS="$(date +"%Y-%m-%d_%H-%M-%S")"

fail() {
  echo "save_suggestions_reply: $1" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "jq is required"
mkdir -p "$OUT_DIR"

tmp_json="$(mktemp)"
trap 'rm -f "$tmp_json"' EXIT

if [[ -n "$INPUT_PATH" && "$INPUT_PATH" != "-" ]]; then
  [[ -f "$INPUT_PATH" ]] || fail "input file not found: $INPUT_PATH"
  cp "$INPUT_PATH" "$tmp_json"
else
  cat > "$tmp_json"
fi

jq empty "$tmp_json" >/dev/null 2>&1 || fail "input is not valid JSON"

if [[ -n "$CONTEXT_STEM" ]]; then
  out_file="${OUT_DIR}/reply_${CONTEXT_STEM}_${TS}.json"
else
  out_file="${OUT_DIR}/reply_${TS}.json"
fi

jq '.' "$tmp_json" > "$out_file"
echo "reply_json=${out_file}"
