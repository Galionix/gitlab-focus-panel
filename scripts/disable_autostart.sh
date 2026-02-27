#!/usr/bin/env bash
set -euo pipefail

LABEL="com.user.gitlab-focus-panel.safe-mode"
PLIST_PATH="$HOME/Library/LaunchAgents/${LABEL}.plist"

launchctl bootout "gui/$(id -u)/${LABEL}" >/dev/null 2>&1 || true
rm -f "$PLIST_PATH"

"$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/panel_runtime_stop.sh" || true

echo "Autostart disabled: ${LABEL}"
