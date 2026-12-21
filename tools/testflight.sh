#!/bin/sh
# Archives a Release build. Pass --upload to also export and upload to App Store Connect (TestFlight).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
UPLOAD=0
[ "${1:-}" = "--upload" ] && UPLOAD=1

"$ROOT/tools/bump-build.sh"
rm -rf build/Travalo.xcarchive
xcodebuild archive \
  -project App/Travalo.xcodeproj -scheme Travalo -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/Travalo.xcarchive \
  -allowProvisioningUpdates

if [ "$UPLOAD" = 1 ]; then
  xcodebuild -exportArchive -archivePath build/Travalo.xcarchive \
    -exportOptionsPlist tools/ExportOptions.plist -exportPath build/export \
    -allowProvisioningUpdates
else
  echo "Archive done: build/Travalo.xcarchive (not uploaded; re-run with --upload)"
fi
