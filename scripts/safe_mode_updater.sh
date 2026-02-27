#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
RUNTIME_DIR="${BASE_DIR}/runtime"
PID_FILE="${RUNTIME_DIR}/updater.pid"

mkdir -p "$RUNTIME_DIR"
echo $$ > "$PID_FILE"
trap 'rm -f "$PID_FILE"' EXIT

refresh_seconds="$(jq -r '.refresh_seconds // 60' "$CONFIG_PATH" 2>/dev/null || echo 60)"
if ! [[ "$refresh_seconds" =~ ^[0-9]+$ ]]; then
  refresh_seconds=60
fi
if (( refresh_seconds < 10 )); then
  refresh_seconds=10
fi

while true; do
  "${SCRIPT_DIR}/update_panel_snapshot.sh" "$CONFIG_PATH" >/dev/null 2>&1 || true
  sleep "$refresh_seconds"
done
