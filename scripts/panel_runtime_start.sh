#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
DEFAULT_CONFIG_PATH="${BASE_DIR}/config/config.local.json"
CONFIG_PATH="${GITLAB_FOCUS_CONFIG:-${1:-$DEFAULT_CONFIG_PATH}}"
RUNTIME_DIR="${BASE_DIR}/runtime"
LOG_DIR="${RUNTIME_DIR}/logs"
SERVER_PID_FILE="${RUNTIME_DIR}/server.pid"
UPDATER_PID_FILE="${RUNTIME_DIR}/updater.pid"

mkdir -p "$RUNTIME_DIR" "$LOG_DIR"

is_expected_pid() {
  local pid="$1"
  local pattern="$2"
  [[ -n "$pid" ]] || return 1
  ps -p "$pid" -o command= 2>/dev/null | grep -q "$pattern"
}

port="$(jq -r '.ui.panel_runtime_port // .ui.safe_mode_port // 58119' "$CONFIG_PATH" 2>/dev/null || echo 58119)"
if ! [[ "$port" =~ ^[0-9]+$ ]]; then
  port=58119
fi

# initial render
"${SCRIPT_DIR}/update_panel_snapshot.sh" "$CONFIG_PATH" >/dev/null

if [[ -f "$SERVER_PID_FILE" ]] && is_expected_pid "$(cat "$SERVER_PID_FILE")" "panel_runtime_server.py"; then
  echo "safe-mode server already running on PID $(cat "$SERVER_PID_FILE")"
else
  rm -f "$SERVER_PID_FILE"
  nohup python3 "${SCRIPT_DIR}/panel_runtime_server.py" \
    --port "$port" \
    --runtime-dir "$RUNTIME_DIR" \
    --update-script "${SCRIPT_DIR}/update_panel_snapshot.sh" \
    --collect-script "${SCRIPT_DIR}/collect_standup_context.sh" \
    --pipeline-script "${SCRIPT_DIR}/run_standup_pipeline.sh" \
    --suggestions-pipeline-script "${SCRIPT_DIR}/run_suggestions_pipeline.sh" \
    --self-base-url "http://127.0.0.1:${port}" \
    --config-path "$CONFIG_PATH" >> "$LOG_DIR/server.log" 2>&1 < /dev/null &
  echo $! > "$SERVER_PID_FILE"
fi

if [[ -f "$UPDATER_PID_FILE" ]] && is_expected_pid "$(cat "$UPDATER_PID_FILE")" "panel_runtime_updater.sh"; then
  echo "safe-mode updater already running on PID $(cat "$UPDATER_PID_FILE")"
else
  rm -f "$UPDATER_PID_FILE"
  nohup "${SCRIPT_DIR}/panel_runtime_updater.sh" "$CONFIG_PATH" >> "$LOG_DIR/updater.log" 2>&1 < /dev/null &
  echo $! > "$UPDATER_PID_FILE"
fi

echo "Safe mode URL: http://127.0.0.1:${port}/panel.html"
