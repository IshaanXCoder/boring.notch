#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --jobs 2 "$@"
bin="$(swift build -c release --show-bin-path "$@")"
output="$PWD/dist"
bundle="$output/org.local.boringnotch.ai-usage.bnplugin"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp "$bin/libAIUsage.dylib" "$bundle/Contents/MacOS/AIUsage"
cp "$bin/notch-usage" "$output/notch-usage"
cp "$bin/notch-vm" "$output/notch-vm"
python3 - "$bundle" <<'PY'
import json, plistlib, sys
from pathlib import Path
bundle = Path(sys.argv[1])
identifier = 'org.local.boringnotch.ai-usage'
(bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': identifier, 'CFBundleName': 'AI Usage + Workspace',
    'CFBundleExecutable': 'AIUsage', 'CFBundlePackageType': 'BNDL',
    'CFBundleShortVersionString': '0.1.0', 'CFBundleVersion': '1',
    'LSMinimumSystemVersion': '14.0'
}))
(bundle / 'Contents/Resources/manifest.json').write_text(json.dumps({
    'id': identifier, 'name': 'AI Usage', 'version': '0.1.0',
    'apiVersion': 1, 'activation': 'always', 'capabilities': ['tabs']
}, indent=2) + '\n')
PY
codesign --force --sign - "$bundle"
codesign --force --sign - "$output/notch-usage"
codesign --force --sign - "$output/notch-vm"
codesign --verify --strict --all-architectures "$bundle"
ditto -c -k --keepParent "$bundle" "$output/AIUsageAndWorkspace-development.zip"
printf 'Built extension and collector in %s\n' "$output"
