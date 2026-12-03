#!/bin/bash
# Builds and runs the automated checks (everything except the app's main.swift).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build.noindex
SOURCES=$(ls Sources/*.swift | grep -v '/main.swift$')
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 -module-name SprawlTests \
  $SOURCES Tests/main.swift -o build.noindex/SprawlTests
build.noindex/SprawlTests
