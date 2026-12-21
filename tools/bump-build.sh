#!/bin/sh
# Sets CURRENT_PROJECT_VERSION in App/Config/Base.xcconfig to a UTC timestamp (YYYYMMDDHHMM),
# so every TestFlight upload has a higher CFBundleVersion without manual edits.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FILE="$ROOT/App/Config/Base.xcconfig"
BUILD="$(date -u +%Y%m%d%H%M)"
sed -i '' "s/^CURRENT_PROJECT_VERSION = .*/CURRENT_PROJECT_VERSION = $BUILD/" "$FILE"
echo "CURRENT_PROJECT_VERSION = $BUILD"
