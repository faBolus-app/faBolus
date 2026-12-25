#!/usr/bin/env bash
# Photographs every screen of the Apple Watch app in the states that change what it says, on the smallest and the
# largest watch, and with large text on the smallest. The images are to look at, not compared. Needs a watchOS simulator.
#
#   scripts/watch-screens.sh OUT                # every state
#   scripts/watch-screens.sh OUT confirm entry  # just these
#
# WATCH_SMALL and WATCH_LARGE name other simulators, or part of their names.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/select-xcode.sh
. ./scripts/select-xcode.sh

[ $# -ge 1 ] || { echo "usage: $0 OUT [state ...]" >&2; exit 2; }
mkdir -p "$1"
out="$(cd "$1" && pwd)"
shift
# The names in watch/faBolusWatchScreens/ScreensApp.swift.
states=("$@")
[ "${#states[@]}" -gt 0 ] || states=(
  waiting kept glance glance-low glance-old glance-gone glance-suspended glance-off glance-readonly glance-away
  glance-dexcom glance-dexcom-old glance-dexcom-refused glance-delivering glance-review glucose bolus-only alerts-none alerts history history-day details card-alarm card-pump
  card-meal banner-note banner-warning intro entry-empty entry units entry-suspended question question-changed
  question-reduced question-old confirm confirm-turning confirm-units confirm-corrected confirm-extended confirm-asked extend expired
  checking not-you no-passcode sending delivered refused asks unknown review face-current face-old face-gone face-dexcom
)

device() {
  xcrun simctl list devices available -j | python3 -c '
import json, sys
found = [d["udid"] for r, ds in json.load(sys.stdin)["devices"].items() if "watchOS" in r for d in ds if sys.argv[1] in d["name"]]
print(found[-1] if found else "")' "$1"
}
small="$(device "${WATCH_SMALL:-(40mm)}")"
large="$(device "${WATCH_LARGE:-(49mm)}")"
[ -n "$small" ] && [ -n "$large" ] || { echo "no such watch simulator; see: xcrun simctl list devices" >&2; exit 1; }

build="$PWD/.build/watch-screens"
FABOLUS_APPLE_WATCH=1 ./scripts/generate-project.sh >/dev/null
xcodebuild -project faBolus.xcodeproj -scheme faBolusWatchScreens -destination 'generic/platform=watchOS Simulator' \
  -configuration Debug -derivedDataPath "$build" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO -quiet build
./scripts/generate-project.sh >/dev/null
app="$build/Build/Products/Debug-watchsimulator/faBolusWatchScreens.app"
bundle="$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")"

photograph() { # device suffix large-text
  local state
  xcrun simctl bootstatus "$1" -b >/dev/null
  xcrun simctl install "$1" "$app"
  for state in "${states[@]}"; do
    SIMCTL_CHILD_SCREEN="$state" SIMCTL_CHILD_LARGE_TEXT="$3" \
      xcrun simctl launch --terminate-running-process "$1" "$bundle" >/dev/null
    # The app's launch, and the slowest state's wait of a second before its last tap.
    sleep 4
    xcrun simctl io "$1" screenshot "$out/$state-$2.png" >/dev/null 2>&1
  done
}
photograph "$small" small "" &
photograph "$large" large "" &
status=0
wait %1 || status=1
wait %2 || status=1
[ "$status" -eq 0 ] || { echo "a screen could not be drawn" >&2; exit 1; }
photograph "$small" small-text yes
xcrun simctl shutdown "$small"
xcrun simctl shutdown "$large"
echo "$(find "$out" -name '*.png' | wc -l | tr -d ' ') images in $out"
