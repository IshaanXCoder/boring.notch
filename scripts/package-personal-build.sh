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
cp extensions/ai-usage/dist/notch-vm "$payload/notch-vm"
cp extensions/ai-usage/dist/AIUsageAndWorkspace-development.zip "$payload/AIUsageAndWorkspace-development.zip"
cp extensions/ai-usage/README.md "$payload/Tracker-README.md"
cp extensions/ai-usage/install-vm-helper.sh "$payload/install-vm-helper.sh"
cp extensions/ai-usage/uninstall-vm-helper.sh "$payload/uninstall-vm-helper.sh"
chmod +x "$payload/install-vm-helper.sh" "$payload/uninstall-vm-helper.sh"
printf '%s\n' "$SOURCE_SHA" > "$payload/SOURCE_COMMIT.txt"
cat > "$payload/START-HERE.txt" <<'TXT'
Boring Notch — Ishaan personal Release (Apple Silicon)

1. Quit the existing Boring Notch before using this build. Keep a backup if replacing it.
2. Move Boring Notch.app to a stable location and open it. This is locally/ad-hoc
   signed, not notarized; macOS may require Privacy & Security > Open Anyway.
3. AI Usage and Workspace are built into this personal app and appear as notch tabs.
   Uninstall the old AI Usage extension to avoid duplicate tabs. No extension install is needed.
4. Run the included collector from Terminal:
   ./notch-usage --output "$HOME/Library/Application Support/NotchUsage/usage.json"
   For Claude Keychain consent, run manually with --allow-keychain-prompt.
5. Open the AI Usage tab and choose ~/Library/Application Support/NotchUsage.
6. To show and control the GCE VM, run ./install-vm-helper.sh. In the extension
   tab, choose ~/Library/Application Support/BoringNotchVM for Workspace.
   CPU comes from Cloud Monitoring; guest disk free space requires the Ops Agent.

The gcloud helper runs briefly every minute and exits. The usage collector runs
when invoked; Tracker-README.md covers its optional schedule and VM requirements.
The app keeps its sandbox and original feature entitlements. Built-in upstream
updates are disabled for this personal build so they cannot replace your fork.
Quota access still depends on your CLI logins, network, and Claude Team usage scope.
SOURCE_COMMIT.txt records the exact source used for this build.
TXT

ditto -c -k --keepParent "$payload" "$output/BoringNotch-Ishaan-arm64.zip"
shasum -a 256 "$output/BoringNotch-Ishaan-arm64.zip"
