#!/usr/bin/env bash
# Runs the app's tests (the snapshot tests among them) on an iPhone simulator, with Xcode 27.2 or 26.6. The
# snapshots are recorded on FABOLUS_TEST_DEVICE (default "iPhone 17") at iOS 27.2; another device or OS renders
# differently. Xcode 26 has no iOS 27 simulator, so it uses its own SDK's iOS (26.5 for Xcode 26.6), where the
# screens are drawn but not compared (ios/faBolusAppTests/SnapshotCheck.swift). FABOLUS_TEST_OS picks another
# version, and FABOLUS_TEST_DEST overrides the whole destination. Extra arguments go to xcodebuild.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/select-xcode.sh
. ./scripts/select-xcode.sh
./scripts/generate-project.sh >/dev/null
OS="${FABOLUS_TEST_OS:-}"
if [ -z "$OS" ]; then
  OS="$(xcrun --sdk iphonesimulator --show-sdk-version)"
  # The version the snapshots are recorded on, whichever Xcode 27 this is.
  case "$OS" in 27 | 27.*) OS=27.2 ;; esac
fi
DEST="${FABOLUS_TEST_DEST:-platform=iOS Simulator,name=${FABOLUS_TEST_DEVICE:-iPhone 17},OS=$OS}"
xcodebuild -project faBolus.xcodeproj -scheme faBolus -destination "$DEST" -configuration Debug \
  CODE_SIGNING_ALLOWED=NO -parallel-testing-enabled NO test "$@"
