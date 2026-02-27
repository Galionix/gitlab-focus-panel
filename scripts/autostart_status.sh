#!/usr/bin/env bash
set -euo pipefail

LABEL="com.user.gitlab-focus-panel.safe-mode"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"

if [[ -f "$PLIST_PATH" ]]; then
  echo "plist: present ($PLIST_PATH)"
else
  echo "plist: missing ($PLIST_PATH)"
fi

launchctl print "gui/$(id -u)/${LABEL}" 2>/dev/null | rg -n "state =|last exit code =|path =|program =" || echo "launchctl: not loaded"

pgrep -fl 'panel_runtime_server.py|panel_runtime_updater.sh' || echo "runtime: not running"
