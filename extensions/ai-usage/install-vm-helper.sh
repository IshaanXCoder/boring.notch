#!/bin/bash
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
support="$HOME/Library/Application Support/BoringNotchVM"
agent="$HOME/Library/LaunchAgents/org.local.boringnotch.vm-helper.plist"
mkdir -p "$support/bin" "$HOME/Library/LaunchAgents"
cp "$source_dir/notch-vm" "$support/bin/notch-vm"
chmod 755 "$support/bin/notch-vm"
python3 - "$support/bin/notch-vm" "$support" "$agent" <<'PY'
import plistlib, sys
from pathlib import Path
binary, folder, agent = map(Path, sys.argv[1:])
plist = {
    'Label': 'org.local.boringnotch.vm-helper',
    'ProgramArguments': [str(binary), '--once', '--directory', str(folder)],
    'RunAtLoad': True,
    'StartInterval': 60,
    'StandardOutPath': str(folder / 'helper.log'),
    'StandardErrorPath': str(folder / 'helper.log'),
}
agent.write_bytes(plistlib.dumps(plist))
PY
launchctl bootout "gui/$(id -u)" "$agent" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$agent"
launchctl kickstart -k "gui/$(id -u)/org.local.boringnotch.vm-helper"
printf 'VM helper installed. In Boring Notch, open Extensions → AI Usage → Settings and choose:\n%s\n' "$support"
