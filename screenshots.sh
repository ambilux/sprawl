#!/bin/bash
# Makes the README screenshots with the real app code and made-up drawings (see Tests/Screenshots/main.swift).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build.noindex
SOURCES=$(ls Sources/*.swift | grep -v '/main.swift$')
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 -module-name SprawlShots \
  $SOURCES Tests/Screenshots/main.swift -o build.noindex/SprawlShots
build.noindex/SprawlShots "${1:-Resources}"
