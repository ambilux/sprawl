#!/bin/bash
# Builds Sprawl and packs it as build.noindex/Sprawl-<version>.zip for a GitHub release.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh
APP="build.noindex/Sprawl.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="build.noindex/Sprawl-$VERSION.zip"

# Nothing from this Mac may end up in the download: no home folder paths in the app.
if strings -a "$APP/Contents/MacOS/Sprawl" | grep -q "$HOME"; then
  echo "The app contains a path from this Mac. Not packing it." >&2
  exit 1
fi

# Every file gets the time of the last commit (in UTC), not the time it was built.
STAMP=$(TZ=UTC git log -1 --format=%cd --date=format-local:%Y-%m-%dT%H:%M:%SZ)
find "$APP" -exec touch -h -d "$STAMP" {} +

# Without extended attributes, resource forks or quarantine flags, only the app itself.
rm -f "$ZIP"
TZ=UTC ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$APP" "$ZIP"
echo "Packed $ZIP"
