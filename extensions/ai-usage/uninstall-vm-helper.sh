#!/bin/bash
set -euo pipefail
agent="$HOME/Library/LaunchAgents/org.local.boringnotch.vm-helper.plist"
launchctl bootout "gui/$(id -u)" "$agent" 2>/dev/null || true
rm -f "$agent"
printf 'VM helper stopped and LaunchAgent removed. Status files remain at %s.\n' "$HOME/Library/Application Support/BoringNotchVM"
