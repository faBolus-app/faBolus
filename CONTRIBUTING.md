# Contributing to faBolus

Contributions are welcome by pull request into `main`, the only long-lived branch. Read
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) first.

faBolus is experimental, in-development software — not a medical device and not FDA-cleared, for
experimental and demonstration use.

## The three repositories

faBolus works with two sibling repositories, each with its own `main`:

- [TandemKit](https://github.com/faBolus-app/TandemKit), the pump protocol. faBolus pins one release of it (see
  [Building against a local TandemKit](#building-against-a-local-tandemkit)).
- [faBolusGarmin](https://github.com/faBolus-app/faBolusGarmin), the watch app. It vendors the phone↔remote contract
  from a pushed faBolus commit, recorded in its `contract/PIN` (see
  [Changing the phone↔remote contract](#changing-the-phoneremote-contract)).

Build faBolus and faBolusGarmin from `main`, or from the same release tag: a phone app and a watch app from different
releases may not talk to each other. Each repository's `CHANGELOG.md` lists its own releases.

## Setup

- Xcode 27.2 or 26.6 (CI runs both). Recording a snapshot needs 27.2.
- `brew install xcodegen swiftlint shellcheck actionlint` and `npm install --global markdownlint-cli2@0.24.0`.
  CI checks XcodeGen 2.46.0.
- `cp LocalConfig.xcconfig.example LocalConfig.xcconfig` and `./scripts/generate-project.sh` for the app
  target (the [build guide](website/docs/build/build-app.md) has the details). The packages need neither.
- For the Garmin adapter, Garmin's iOS companion SDK 1.8.0 at
  `../../vendor/connectiq-companion-app-sdk-ios-1.8.0`.

## The gates

`./scripts/check.sh` runs every gate. Name gates to run only those (`./scripts/check.sh build test`).

CI runs the same script, one gate per step, once a night on `main` if the newest commit hasn't passed yet. **It doesn't run
on a pull request or a merge**, so run every gate yourself before one. To run CI on a branch, choose **Run workflow** under
Actions, CI, or use `gh workflow run ci.yml --ref <branch>`. Run it before a release. CodeQL runs weekly, or by hand the same way.

| Gate | What fails it |
| --- | --- |
| `traits` | Any TandemKit package trait an app build would enable: one a package manifest names on its TandemKit dependency (conditional ones too), a trait a faBolus package declares of its own (through which a conditional trait could turn one on), one SwiftPM's resolved graph enables on TandemKit, a default trait TandemKit declares, or a traits key in `project.yml`, the generated project or a `Package.resolved`. `BenchWrites` adds two signed writes for TandemKit's bench only. The gate first runs each check on small packages that enable the trait, and fails if one passes. |
| `build` | A compiler warning in any package (Swift 6 language mode, warnings as errors). |
| `test` | A failing package test. |
| `app` | The app or widgets failing to build for the simulator, any compiler warning in that build (even one warnings as errors leaves a warning), or an app test failing, the light and dark snapshot of every screen among them. It runs on an "iPhone 17" simulator with iOS 27.2: another device or OS renders differently. With Xcode 26.6 it runs at iOS 26.5, where each screen must draw but isn't compared. |
| `release` | The app failing to build for a device in the release configuration, where the debug-only code is left out. |
| `mac` | The Mac app's screen tests failing, its Release build failing, or that build linking any pump code (TandemKit, `PumpSession`, `PhoneApp`, `RemoteHost`): the Mac is a remote. |
| `watch` | The iPhone app failing to build for a device with the Apple Watch app in it, or the watch app or its complications linking any pump code: the watch is a remote too. |
| `format` | `xcrun swift-format lint --strict`. `./scripts/format.sh` fixes it. |
| `swiftlint` | A rule in `.swiftlint.yml`. |
| `shell`, `actions`, `markdown` | ShellCheck, actionlint, markdownlint. |
| `contract` | A version 2 golden fixture that doesn't match the schema, a broken message the schema accepts, a poll fixture whose `appVersion` isn't `MARKETING_VERSION`, or a provenance row (`docs/SBOM.md`) that doesn't match its file. |

Nothing is grandfathered. A suppression is written inline, names the rule and gives a reason. Periphery
and CodeQL report but don't fail. `./scripts/format.sh` formats in place; the vendored `ShareClient` is never restyled.

The Connect IQ adapter (`Packages/WatchLink/Sources/GarminTransport`) compiles only against Garmin's SDK,
which isn't in the repository, so CI builds the app with Garmin off and no gate covers the adapter. After changing it or the link it drives, run
`CIQ_IOS_SDK=<path to the SDK> ./scripts/check-garmin-transport.sh`.

## Safety rules

These hold for every change. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#the-dose-path) explains the design behind them.

- Every dose takes one path: `DoseComposer` (which applies `AccessPolicy`), the durable bolus ledger, `PumpSession`, then
  TandemKit's per-call write grant and a signed message. Never add a delivery path that skips a layer.
- The pump's own limits govern. The app's few limits of its own are listed in the architecture document; don't add one
  without discussing it first.
- An unknown bolus outcome blocks new boluses, across restarts, until the pump's records settle it or the user confirms.
- Stale glucose is shown marked, never as current, and never fills a correction. Staleness counts from the measurement
  time, not from when a value was received.
- Never rename a wire field, settings key or message kind to satisfy a linter.

Most past bugs were in the phone↔pump and phone↔watch links: state kept outside a state machine, reconnect loops, stuck
states after a drop, suspension and relaunch, and messages lost, duplicated or reordered. Check those cases first.

## Code conventions

- Swift 6 with strict concurrency. No core protocol is `@MainActor`. CoreBluetooth callbacks are `nonisolated` and hop to
  their owner explicitly.
- Comments explain why: safety, hardware, failing closed. No ticket IDs or "moved from" notes.
- Each CoreBluetooth central has its own restore ID. The pump's is `com.fabolus.app.pump`.
- The App Group and the Connect IQ link derive from the bundle ID, `APP_BUNDLE_ID`. A self-builder sets their own in
  `LocalConfig.xcconfig`.

## Tests

Tests check behavior, never source text. A ported test keeps its expectations unless its commit names
the change. A new test for a fix should fail without the fix. The Mac app's tests draw every screen and compare none;
set `TEST_RUNNER_MAC_SCREENS` to a folder to keep the images.

`./scripts/watch-screens.sh <folder>` photographs every screen of the Apple Watch app in a watchOS simulator, on the smallest
and the largest watch and with large text. Look at them after changing one; no gate compares them. The logic under the
screens is `WatchFlow`, tested with `swift test`.

A changed screen needs its snapshots recorded again at iOS 27.2: with Xcode 27.2,
`TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all ./scripts/test-ios.sh`. Without it, run CI on your branch by hand and take the
failed run's `snapshots-ios-27.2` artifact, whose folders go into `ios/faBolusAppTests/__Snapshots__/`. Look at
every image before you commit it.

## Copy before writing

Existing MIT code beats new code: pumpX2, LoopKit, Loop and LoopAlgorithm. Record a copied third-party file in
`docs/THIRD_PARTY.md` and `docs/SBOM.md`, keeping its license header. controlX2 has no license: read it for structure,
copy nothing.

## Pump behavior

Message bytes live in TandemKit: change them there, with an oracle test. Don't invent pump behavior. A
field or behavior that isn't confirmed on hardware goes in
[`docs/ASSUMPTIONS.md`](docs/ASSUMPTIONS.md).

## Changing the phone↔remote contract

The contract is `Packages/RemoteProtocol`: its Swift types, and the files in `contract/` the watch is
built against.

1. Change the types, then rewrite the golden fixtures:
   `UPDATE_CONTRACT=1 swift test --package-path Packages/RemoteProtocol`. Update `schema.json` and the
   field reference in `contract/README.md` to match, and run `./scripts/check.sh contract test`.
2. Commit and push it.
3. In faBolusGarmin, run `./scripts/sync-contract.sh <that commit>`, update the Monkey C, and run its
   gates.

A change an older remote can't read is a new protocol version. Prefer an optional field an older remote
can ignore.

## Building against a local TandemKit

`Packages/PumpSession` and `Packages/PhoneApp` each pin the same TandemKit release, `exact:` its version
(SwiftPM refuses two different pins), and `docs/SBOM.md` records the release's commit, which the `traits`
gate checks against what SwiftPM resolved, so a moved tag fails. Change all three together. To build
against a TandemKit checkout that isn't on GitHub yet, point SwiftPM at it with a mirror, for each package
you build; the pins in `Package.swift` stay as they are, so the checkout needs the release's tag (for
commits after it, pin both packages by `revision:` while you work):

```sh
for p in PumpSession PhoneApp; do
  swift package --package-path "Packages/$p" config set-mirror \
    --original https://github.com/faBolus-app/TandemKit.git --mirror ../TandemKit
done
```

A mirror lives in that package's `.swiftpm/`, which git ignores, and applies when that package is the one
you build or test. `config unset-mirror` removes it. The Xcode project
still resolves TandemKit from GitHub, so the app target sees a TandemKit release only once it's pushed.

## Useful scripts

- `./scripts/build-sim.sh` builds the app for the simulator.
- `./scripts/pull-device-log.sh` saves a connected iPhone's log, filtered to faBolus.

## Before you open a pull request

- `./scripts/check.sh` passes.
- Every change is reviewed before it lands.
- Say what was tested on hardware and what only in tests.
