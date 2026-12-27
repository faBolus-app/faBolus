#!/usr/bin/env bash
# The quality gates. CI runs each one as its own step; with no argument this runs them all.
#
#   scripts/check.sh                 # every gate
#   scripts/check.sh build format    # just these
#
# Gates: traits, build, test, app, release, mac, watch, format, swiftlint, shell, actions, markdown, contract.
# The vendored ShareClient is compiled under the same rules but is not reformatted or linted, so drift
# against upstream stays visible.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/select-xcode.sh
. ./scripts/select-xcode.sh

PACKAGES=(faBolusCore faBolusDesign HistoryStore ShareClient DexcomBLE GlucoseSources GlucoseEffects MealDetection PumpSession Alerts RemoteProtocol WatchLink PeerLink HueLights NightscoutUpload PhoneApp RemoteClient WatchConnection)

swift_files() {
  git ls-files -z '*.swift' ':!:Packages/ShareClient/*'
}

# No app build may turn on a TandemKit package trait. BenchWrites adds two signed writes for TandemKit's
# bench only; the check covers the manifests, SwiftPM's resolved graph and TandemKit's default traits, and
# first proves each check fails on a package that enables the trait.
gate_traits() { python3 scripts/check-tandemkit-traits.py; }
gate_build() {
  for p in "${PACKAGES[@]}"; do
    echo "-- $p"
    swift build --package-path "Packages/$p" --build-tests -Xswiftc -warnings-as-errors
  done
}
# Same flags as gate_build, so running both doesn't compile everything twice.
gate_test() {
  for p in "${PACKAGES[@]}"; do
    [ -d "Packages/$p/Tests" ] || continue
    echo "-- $p"
    swift test --package-path "Packages/$p" -Xswiftc -warnings-as-errors
  done
}
# The app target: the project generated, the app and widgets built for the simulator with warnings as
# errors, and the app's tests run, the light and dark snapshots of every screen among them.
#
# The build log must also have no compiler warning at all. Warnings as errors isn't enough on its own:
# Swift leaves a diagnostic that `@preconcurrency` downgraded a warning under -warnings-as-errors and
# -Werror alike (a nonisolated test calling a SwiftUI view's static method, whose main-actor isolation
# comes from the View conformance). Only diagnostics count, with a location or the compiler's or linker's
# prefix, not a test's runtime log. CI builds from clean, so every file's warnings are in its log.
#
# Xcode 26's build system also warns that a package target "is missing a dependency on" another that its manifest
# does declare (TandemLink on TandemMessages, for one). It's no compiler warning and Xcode 27 doesn't give it, so
# it's left out on Xcode 26 only.
gate_app() {
  local log status=0 warnings ignored='^$'
  case "$(xcodebuild -version)" in "Xcode 26."*) ignored="^warning: '[^']*' is missing a dependency on '[^']*' because dependency scan of Swift module " ;; esac
  log="$(mktemp)"
  ./scripts/test-ios.sh -quiet 2>&1 | tee "$log" || status=$?
  # awk, not grep: it exits 0 with no match, so any failure to read the log fails the gate.
  warnings="$(awk -v ignored="$ignored" '$0 ~ ignored { next } /^([^ ].*:[0-9]+:[0-9]+: |macro expansion .*: |ld: |<unknown>:0: )?warning: /' "$log")" || status=$?
  rm -f "$log"
  [ "$status" -eq 0 ] || return "$status"
  if [ -n "$warnings" ]; then
    printf 'app gate: the build has warnings:\n%s\n' "$warnings" >&2
    return 1
  fi
}
# The app built for a device in the release configuration, where DEBUG is off: nothing else compiles it so, and a
# debug-only type used outside `#if DEBUG` breaks only there. No tests, and no signing.
gate_release() {
  ./scripts/generate-project.sh >/dev/null
  xcodebuild -project faBolus.xcodeproj -scheme faBolus -configuration Release -destination 'generic/platform=iOS' \
    CODE_SIGNING_ALLOWED=NO -quiet build
}
# The Mac app: its screens drawn and its tests run in Debug, then built in Release, where the link is checked. It is a
# remote, so nothing of the pump's may be in it: not TandemKit, not the pump session, not the phone's own model.
gate_mac() {
  local out="$PWD/.build/mac" binary symbols
  ./scripts/generate-project.sh >/dev/null
  xcodebuild -project faBolus.xcodeproj -scheme faBolusMac -destination 'platform=macOS' -configuration Debug \
    -derivedDataPath "$out" CODE_SIGNING_ALLOWED=NO -quiet test
  xcodebuild -project faBolus.xcodeproj -scheme faBolusMac -destination 'platform=macOS' -configuration Release \
    -derivedDataPath "$out" ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO -quiet build
  binary="$out/Build/Products/Release/faBolus.app/Contents/MacOS/faBolus"
  # Every symbol, of the packages linked into it and of the frameworks it loads.
  symbols="$(nm "$binary"; otool -L "$binary")"
  # The client's own symbols first, so a stripped or missing binary can't pass for a clean one.
  grep -q RemoteClient <<<"$symbols" || { echo "mac gate: no symbols to check in $binary" >&2; return 1; }
  if grep -E 'Tandem(Messages|Auth|Link|BLE|Kit)|PumpSession|8PhoneApp|10RemoteHost' <<<"$symbols" | head -5 | grep .; then
    echo "mac gate: the Mac app links pump code" >&2
    return 1
  fi
}
# The Apple Watch app and its complications, built in Release for a watch, where the link is checked as the Mac app's is.
# The iPhone app that carries it is built too, so the watch app is shown to be in it.
gate_watch() {
  local out="$PWD/.build/watch" products app binary symbols
  FABOLUS_APPLE_WATCH=1 ./scripts/generate-project.sh >/dev/null
  xcodebuild -project faBolus.xcodeproj -scheme faBolus -destination 'generic/platform=iOS' -configuration Release \
    -derivedDataPath "$out" CODE_SIGNING_ALLOWED=NO -quiet build
  products="$out/Build/Products/Release-iphoneos/faBolus.app/Watch"
  app="$products/faBolusWatch.app"
  for binary in "$app/faBolusWatch" "$app/PlugIns/faBolusWatchWidgets.appex/faBolusWatchWidgets"; do
    # Every symbol, of the packages linked into it and of the frameworks it loads. The app's own first, so a stripped
    # or missing binary can't pass for a clean one.
    symbols="$(nm "$binary"; otool -L "$binary")"
    grep -q faBolusCore <<<"$symbols" || { echo "watch gate: no symbols to check in $binary" >&2; return 1; }
    if grep -E 'Tandem(Messages|Auth|Link|BLE|Kit)|PumpSession|8PhoneApp|10RemoteHost' <<<"$symbols" | head -5 | grep .; then
      echo "watch gate: $(basename "$binary") links pump code" >&2
      return 1
    fi
  done
  # Leaves the project as every other gate expects it.
  ./scripts/generate-project.sh >/dev/null
}
gate_format() { swift_files | xargs -0 xcrun swift-format lint --strict; }
gate_swiftlint() { swiftlint lint --strict --quiet; }
gate_shell() { git ls-files -z '*.sh' | xargs -0 shellcheck; }
gate_actions() { actionlint; }
gate_markdown() { markdownlint-cli2; }
# The phone↔remote contract: the schema against its golden fixtures (the fixtures themselves are checked
# against the Swift types by RemoteProtocol's tests); and the provenance chain.
gate_contract() {
  python3 scripts/check-contract.py
  ./scripts/check-sbom.sh
}

gates=("$@")
[ "${#gates[@]}" -gt 0 ] || gates=(traits build test app release mac watch format swiftlint shell actions markdown contract)
for g in "${gates[@]}"; do
  echo "== $g"
  "gate_$g"
done
echo "all gates passed: ${gates[*]}"
