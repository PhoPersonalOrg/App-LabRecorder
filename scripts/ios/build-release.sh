#!/usr/bin/env bash
# Build LabRecorderiOS (Release) for iOS Simulator — stable side-by-side install.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: iOS builds require macOS" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DESTINATION="${IOS_SIM_DESTINATION:-platform=iOS Simulator,id=E884CA5F-6395-47DE-9E0D-FEC64F87C57D}"

echo "Building LabRecorderiOS (scheme LabRecorderiOS, Release)…"
xcodebuild \
  -workspace "$ROOT/ios/LabRecorderiOS.xcworkspace" \
  -scheme LabRecorderiOS \
  -configuration Release \
  -destination "$DESTINATION" \
  build
