#!/usr/bin/env bash
# Build LabRecorder Dev (Debug) for iOS Simulator — does not overwrite the Release app.
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: iOS builds require macOS" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DESTINATION="${IOS_SIM_DESTINATION:-platform=iOS Simulator,id=E884CA5F-6395-47DE-9E0D-FEC64F87C57D}"

echo "Building LabRecorder Dev (scheme LabRecorderiOS, Debug)…"
xcodebuild \
  -workspace "$ROOT/ios/LabRecorderiOS.xcworkspace" \
  -scheme LabRecorderiOS \
  -configuration Debug \
  -destination "$DESTINATION" \
  build
