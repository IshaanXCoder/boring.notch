#!/bin/bash
# Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
# Attribution applies to the extension platform contributions.

# Stage3 ABI and Stage4 manager regressions. No host rendering integration.
set -euo pipefail
cd "$(dirname "$0")"
root="$(cd ../.. && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/peek-runtime-smoke.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
for variant in complete undeclared missing-snapshot missing-view manager-a manager-b; do
  bundle="$scratch/$variant.bnplugin"
  mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
  flags=()
  case "$variant" in
    missing-snapshot) flags=(-D MISSING_SNAPSHOT) ;;
    missing-view) flags=(-D MISSING_VIEW) ;;
    manager-a|manager-b) flags=(-D MANAGER_FIXTURE) ;;
  esac
  xcrun swiftc -swift-version 5 -emit-library ${flags[@]+"${flags[@]}"} \
    -module-name "PeekFixture${variant//-/}" Fixture.swift -o "$bundle/Contents/MacOS/Fixture"
  python3 - "$bundle" "$variant" <<'PY'
import json, plistlib, sys
from pathlib import Path
bundle, variant = Path(sys.argv[1]), sys.argv[2]
identifier = 'org.example.peek.' + variant
(bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({
    'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'Fixture',
    'CFBundlePackageType': 'BNDL', 'CFBundleShortVersionString': '1.0.0', 'CFBundleVersion': '1'
}))
(bundle / 'Contents/Resources/manifest.json').write_text(json.dumps({
    'id': identifier, 'name': 'Peek ABI fixture', 'version': '1.0.0', 'apiVersion': 1,
    'capabilities': [] if variant == 'undeclared' else ['sneakPeeks']
}))
PY
  codesign --force --sign - "$bundle"
done
source="$root/boringNotch/components/LiveActivities"
xcrun swiftc -swift-version 5 -strict-concurrency=complete -D DEBUG -parse-as-library \
  "$source/Core/"*.swift \
  "$source/Extensions/ExtensionPackage.swift" \
  "$source/Extensions/ExtensionActivityDescriptor.swift" \
  "$source/Extensions/ExtensionTabDescriptor.swift" \
  "$source/Extensions/ExtensionSneakPeekDescriptor.swift" \
  "$source/Extensions/ExtensionRuntime.swift" smoke.swift -o "$scratch/smoke"
BN_ALLOW_DEVELOPMENT_EXTENSIONS=1 "$scratch/smoke" "$scratch"

mkdir -p "$scratch/installed"
for variant in manager-a manager-b; do
  mv "$scratch/$variant.bnplugin" "$scratch/installed/org.example.peek.$variant.bnplugin"
done
xcrun swiftc -swift-version 5 -D DEBUG -parse-as-library \
  "$source/Core/"*.swift "$source/LiveActivityCenter.swift" \
  "$source/Extensions/"*.swift manager-smoke.swift -o "$scratch/manager-smoke"
# manager-smoke injects a fresh UUID defaults suite and removes it on exit.
# Development signatures bypass approval without writing to the real trust store.
BN_ALLOW_DEVELOPMENT_EXTENSIONS=1 \
BN_EXTENSION_TEST_DIRECTORY="$scratch/installed" "$scratch/manager-smoke"
