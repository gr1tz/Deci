#!/bin/bash
# Builds build/Deci.app
set -euo pipefail
cd "$(dirname "$0")"
root="build/Deci.app/Contents"
cache="${TMPDIR:-/tmp}/DeciModules"
icons=$(mktemp -d)
trap 'rm -rf "$icons"' EXIT
rm -rf build/Deci.app
mkdir -p "$root/MacOS" "$root/Resources"
cp Info.plist "$root/Info.plist"
swiftc -module-cache-path "$cache" -parse-as-library -target arm64-apple-macosx15.0 -O Sources/Deci.swift -o "$root/MacOS/Deci"
swift -module-cache-path "$cache" Sources/Icon.swift "$icons" "$root/Resources/App.icns"
codesign --force --sign "${CODESIGN_IDENTITY:--}" build/Deci.app
echo "Built build/Deci.app"
