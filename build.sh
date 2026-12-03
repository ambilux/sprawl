#!/bin/bash
# Builds build.noindex/Sprawl.app using only the Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")"

APP="build.noindex/Sprawl.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -whole-module-optimization -swift-version 5 \
  -target arm64-apple-macosx26.0 -module-name Sprawl \
  Sources/*.swift -o "$APP/Contents/MacOS/Sprawl"

cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"
