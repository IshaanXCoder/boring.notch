#!/bin/bash
# Package only personal, ad-hoc signed artifacts. No Apple signing secrets needed.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${DERIVED_DATA:?Set DERIVED_DATA to the Xcode derived-data directory}"
: "${SOURCE_SHA:?Set SOURCE_SHA to the source commit}"

output="$PWD/personal-release"
payload="$output/BoringNotch-Ishaan"
mkdir -p "$payload"
app="$payload/Boring Notch.app"
ditto "$DERIVED_DATA/Build/Products/Release/Boring Notch.app" "$app"

python3 - "$app/Contents/Info.plist" "$SOURCE_SHA" <<'PY'
import plistlib, sys
from pathlib import Path
path = Path(sys.argv[1])
info = plistlib.loads(path.read_bytes())
info['BNPersonalSourceSHA'] = sys.argv[2]
info['SUEnableAutomaticChecks'] = False
info['SUAutomaticallyUpdate'] = False
path.write_bytes(plistlib.dumps(info))
PY

# Sign dependencies from the inside out, retaining their own entitlements.
while IFS= read -r -d '' bundle; do
  codesign --force --deep --sign - --options runtime --preserve-metadata=entitlements "$bundle"
done < <(find "$app/Contents" -depth -type d \
  \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' \) -print0)
codesign --force --sign - --options runtime \
  --entitlements BoringNotchXPCHelper/BoringNotchXPCHelper.entitlements \
  "$app/Contents/XPCServices/BoringNotchXPCHelper.xpc"
codesign --force --sign - --options runtime \
  --entitlements boringNotch/boringNotch.entitlements "$app"
codesign --verify --deep --strict --all-architectures "$app"

cp extensions/ai-usage/dist/notch-usage "$payload/notch-usage"
cp extensions/ai-usage/dist/AIUsage-development.zip "$payload/AIUsage-development.zip"
cp extensions/ai-usage/README.md "$payload/Tracker-README.md"
printf '%s\n' "$SOURCE_SHA" > "$payload/SOURCE_COMMIT.txt"
cat > "$payload/START-HERE.txt" <<'TXT'
Boring Notch — Ishaan personal Release (Apple Silicon)

1. Quit the existing Boring Notch before using this build. Keep a backup if replacing it.
2. Move Boring Notch.app to a stable location and open it. This is locally/ad-hoc
   signed, not notarized; macOS may require Privacy & Security > Open Anyway.
3. Settings > Extensions: install AIUsage-development.zip and review its local
   extension approval. The personal build explicitly supports local extensions.
4. Run the included collector from Terminal:
   ./notch-usage --output "$HOME/Library/Application Support/NotchUsage/usage.json"
   For Claude Keychain consent, run manually with --allow-keychain-prompt.
5. AI Usage extension settings: choose ~/Library/Application Support/NotchUsage.

The collector runs once and exits. Tracker-README.md describes optional scheduling.
The app keeps its sandbox and original feature entitlements. Built-in upstream
updates are disabled for this personal build so they cannot replace your fork.
Quota access still depends on your CLI logins, network, and Claude Team usage scope.
SOURCE_COMMIT.txt records the exact source used for this build.
TXT

ditto -c -k --keepParent "$payload" "$output/BoringNotch-Ishaan-arm64.zip"
shasum -a 256 "$output/BoringNotch-Ishaan-arm64.zip"
