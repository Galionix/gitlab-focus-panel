#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
RUNTIME_DIR="${BASE_DIR}/runtime"
OUT_FILE="${RUNTIME_DIR}/panel.html"
TMP_FILE="${RUNTIME_DIR}/panel.html.tmp"

mkdir -p "$RUNTIME_DIR"
"${SCRIPT_DIR}/render_panel_payload.sh" "$CONFIG_PATH" > "$TMP_FILE"
mv "$TMP_FILE" "$OUT_FILE"
echo "$OUT_FILE"
