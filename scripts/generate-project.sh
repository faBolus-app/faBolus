#!/usr/bin/env bash
# Generates faBolus.xcodeproj from project.yml (needs xcodegen). Writes a derived spec,
# project.generated.yml (gitignored), with the optional parts settled:
#
#   - Garmin: on when Garmin's iOS companion SDK is at ../../vendor/connectiq-companion-app-sdk-ios-1.8.0
#     (relative to the repository), otherwise off: the SDK package, the Connect IQ adapter and the GARMIN
#     compile flag are removed and the app builds without a watch. FABOLUS_GARMIN=0/1 overrides.
#   - Apple Watch: off unless FABOLUS_APPLE_WATCH=1, so nobody needs Xcode's watchOS parts. Off, the watch app, its
#     complications and the APPLE_WATCH compile flag are removed.
#   - FABOLUS_DATA_PROTECTION=1 and FABOLUS_TIME_SENSITIVE=1 keep entitlements that need the capability
#     provisioned on your App ID (a paid account). Off by default, so an unmodified clone signs.
#   - iCloud: the app's own iCloud Drive folder, for the automatic backups. On when this Mac has a provisioning profile
#     of a paid account for your DEVELOPMENT_TEAM, otherwise off, as a free account can't sign it. FABOLUS_ICLOUD=0/1
#     overrides.
#
# Also writes ios/faBolus/Generated/AppRevision.swift, the commit the build came from (gitignored).
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"

SDK_DIR="$REPO/../../vendor/connectiq-companion-app-sdk-ios-1.8.0"
GARMIN="${FABOLUS_GARMIN:-}"
if [ -z "$GARMIN" ]; then
  GARMIN=0
  [ -d "$SDK_DIR" ] && GARMIN=1
fi

SPEC="project.generated.yml"
cp project.yml "$SPEC"

# Removes the lines from "# >>> TAG" to "# <<< TAG", inclusive; the tag must match as a whole word.
strip_block() {
  awk -v tag="$1" '
    $0 ~ ("# >>> " tag "([^A-Za-z0-9_]|$)") { skip=1; next }
    $0 ~ ("# <<< " tag "([^A-Za-z0-9_]|$)") { skip=0; next }
    !skip { print }
  ' "$SPEC" >"$SPEC.tmp" && mv "$SPEC.tmp" "$SPEC"
}

# The team's profiles tell a paid account from a free one: a free account's last 7 days, a paid one's a year. Xcode writes
# one the first time it builds for a phone, so a first build with a new paid account counts as free. A team picked in Xcode
# instead of LocalConfig.xcconfig does too.
paid_team() {
  local team profile plist created expires
  [ -f LocalConfig.xcconfig ] || return 1
  team="$(sed -nE 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([A-Z0-9]{10}).*$/\1/p' LocalConfig.xcconfig | tail -1)"
  [ -n "$team" ] || return 1
  plist="$(mktemp)"
  for profile in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision \
    "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision; do
    [ -f "$profile" ] || continue
    security cms -D -i "$profile" -o "$plist" 2>/dev/null || continue
    [ "$(plutil -extract TeamIdentifier.0 raw "$plist" 2>/dev/null)" = "$team" ] || continue
    created="$(date -juf '%Y-%m-%dT%H:%M:%SZ' "$(plutil -extract CreationDate raw "$plist")" +%s 2>/dev/null)" || continue
    expires="$(date -juf '%Y-%m-%dT%H:%M:%SZ' "$(plutil -extract ExpirationDate raw "$plist")" +%s 2>/dev/null)" || continue
    if [ $((expires - created)) -gt $((30 * 86400)) ]; then
      rm -f "$plist"
      return 0
    fi
  done
  rm -f "$plist"
  return 1
}

ICLOUD="${FABOLUS_ICLOUD:-}"
if [ -z "$ICLOUD" ]; then
  ICLOUD=0
  if paid_team; then ICLOUD=1; fi
fi

if [ "$GARMIN" = 0 ]; then
  strip_block GARMIN
  sed -i '' '/SWIFT_ACTIVE_COMPILATION_CONDITIONS/ s/ GARMIN//' "$SPEC"
fi
APPLE_WATCH="${FABOLUS_APPLE_WATCH:-0}"
if [ "$APPLE_WATCH" != 1 ]; then
  strip_block APPLE_WATCH
  sed -i '' '/SWIFT_ACTIVE_COMPILATION_CONDITIONS/ s/ APPLE_WATCH//' "$SPEC"
fi
[ "${FABOLUS_DATA_PROTECTION:-0}" = 1 ] || strip_block DATA_PROTECTION
[ "${FABOLUS_TIME_SENSITIVE:-0}" = 1 ] || strip_block TIME_SENSITIVE
[ "$ICLOUD" = 1 ] || strip_block ICLOUD

./scripts/stamp-revision.sh
xcodegen generate --spec "$SPEC" --project . --quiet
echo "Generated faBolus.xcodeproj (Garmin: $([ "$GARMIN" = 1 ] && echo on || echo off), Apple Watch: $([ "$APPLE_WATCH" = 1 ] && echo on || echo off), iCloud: $([ "$ICLOUD" = 1 ] && echo on || echo off))"
