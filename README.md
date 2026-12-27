> [!CAUTION]
> faBolus is experimental, in-development software — not a medical device and not FDA-cleared. It is for
> experimental and demonstration use. Not medical advice — check every value against your pump and your
> clinician. If you build or use it, you assume all responsibility.

# faBolus

An iPhone app for the **Tandem t:slim X2** and **Tandem Mobi** insulin pumps. It shows your glucose and pump
status, delivers a bolus from the phone, and puts glucose on the Lock Screen, in widgets, in a Live Activity, in Siri
and Shortcuts, on a **Garmin Venu 3S** or **Apple Watch** and in a **Mac** menu bar app.

A Mobi has no screen of its own, so for a Mobi faBolus also manages the pump: temporary basal rates,
stopping and resuming insulin, loading a cartridge, Control-IQ's Exercise and Sleep and the sleep schedules,
personal profiles, delivery limits, Control-IQ settings, quick bolus, the pump's alerts, reminders and sounds, the
Dexcom sensor, and alarms that repeat on the phone until you acknowledge them. The Mobi support was built mostly against a
simulated pump and has been only partly tested on a real Mobi.

The iPhone is the only thing that talks to the pump. The watches, the Mac and the Live Activity are remotes: they ask,
and the phone checks every request against the same rules as its own bolus screen. Bolusing from a remote is off
until you allow it. The widgets and the Siri and Shortcuts status actions only show.

Glucose normally comes through the pump. As a backup, faBolus can read Dexcom Share, or a Dexcom G6 or
G7 directly alongside the Dexcom app, and uses it only while the pump's reading is old or missing. A
reading past its freshness window is shown marked, never as current.

_Built by Zev and Tia in tandem._

## Documentation

The full docs, with a step-by-step build guide that needs no programming, are at **<https://fabolus.org/>**
(source in [`website/`](website/)):

- [Safety](https://fabolus.org/safety/): read it first.
- [Build it yourself](https://fabolus.org/build/): Apple account, Xcode, then the app on your iPhone, and the
  [Garmin watch](https://fabolus.org/build/garmin-build/).
- [Pair your pump](https://fabolus.org/setup/pairing/), [using the app](https://fabolus.org/operate/status/),
  [managing a Mobi](https://fabolus.org/operate/mobi-settings/) and [settings](https://fabolus.org/customize/settings/).
- Remotes: the [Garmin watch](https://fabolus.org/remotes/garmin/), the
  [Apple Watch](https://fabolus.org/remotes/apple-watch/), the [Mac](https://fabolus.org/remotes/mac/),
  [widgets and the Live Activity](https://fabolus.org/remotes/iphone-widgets/) and [Siri and Shortcuts](https://fabolus.org/remotes/siri-shortcuts/).

## Build (quick reference)

You need a Mac with Xcode 27.2 or 26.6, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and an Apple account
(free works; paid lasts a year). The [build guide](https://fabolus.org/build/build-app/) has every step.

```sh
git clone https://github.com/faBolus-app/faBolus.git
cd faBolus
cp LocalConfig.xcconfig.example LocalConfig.xcconfig   # your bundle ID and Team ID
./scripts/generate-project.sh                          # makes faBolus.xcodeproj
open faBolus.xcodeproj                                 # then Run on your iPhone
```

Xcode fetches TandemKit, the pump library, at the release `Packages/PumpSession` pins. For the Garmin,
Garmin's iOS companion SDK 1.8.0 goes at `../../vendor/connectiq-companion-app-sdk-ios-1.8.0`; without it
the app builds with no Garmin support. The Garmin app itself is
[faBolusGarmin](https://github.com/faBolus-app/faBolusGarmin). `FABOLUS_APPLE_WATCH=1` on `generate-project.sh` adds the
[Apple Watch app](https://fabolus.org/build/apple-watch-build/). The Mac app is the `faBolusMac` scheme in the same
project ([Mac](https://fabolus.org/remotes/mac/)).

## Layout

```text
Packages/       everything that compiles: the pump session, the dose code, alerts, CGM sources,
                the phone↔remote protocol and links, the Mac's and the Apple Watch's client, the app's model, the design system
ios/            the app target, the widgets and Live Activity, and the app's snapshot tests
mac/            the Mac menu bar app and its screen tests
watch/          the Apple Watch app, its complications and the app that draws its screens
scripts/        project generation, the quality gates (check.sh), formatting
docs/           developer docs: architecture, assumptions about the pump, third-party code
website/        the documentation site (MkDocs Material), published at fabolus.org
```

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the packages and [CONTRIBUTING.md](CONTRIBUTING.md) how to work
on them. [CHANGELOG.md](CHANGELOG.md) lists what changed in each release.

## Feedback

A bug, something confusing or an idea: see [Send feedback](https://fabolus.org/feedback/), use the
[feedback form](https://github.com/faBolus-app/faBolus/issues/new?labels=feedback&template=feedback.md),
or email [feedback@fabolus.org](mailto:feedback@fabolus.org). For anything urgent about your therapy,
contact your healthcare provider.

## One app at a time

The pump pairs with one controller at a time. Switching between faBolus and another
app is a full pairing, with a new code on a t:slim X2 or the charging pad on a
Mobi. See [Pair your pump](https://fabolus.org/setup/pairing/#using-another-app).

## Acknowledgments

faBolus is built on **[pumpX2](https://github.com/jwoglom/pumpx2)** by **James Woglom
([@jwoglom](https://github.com/jwoglom))**. His reverse-engineering of the Tandem pump's Bluetooth
protocol is the foundation of this project. [TandemKit](https://github.com/faBolus-app/TandemKit) is a
Swift port of it, validated byte for byte against pumpX2's `cliparser` oracle. faBolus would not exist
without it. faBolus is an independent reimplementation, not a fork of, affiliated with, or endorsed by
pumpX2 or controlX2.

It also draws on **[LoopKit](https://github.com/LoopKit)** and **[Loop](https://github.com/LoopKit/Loop)**:
the Dexcom readers and the Dexcom Share client are copied from LoopKit's MIT code, and parts of the design
and the docs take inspiration from Loop and [LoopDocs](https://loopkit.github.io/loopdocs/). Full
attributions are in [NOTICE.md](NOTICE.md) and [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md).

> [!NOTE]
> faBolus is an independent, open-source project. It is not affiliated with Tandem Diabetes Care or
> Dexcom.

## License and trademark

The code is MIT-licensed (see [LICENSE](LICENSE)). **faBolus™** is a trademark of Zev Granowitz; the
license covers the source code, not the name, logo or branding. Forks are welcome under the MIT terms;
please don't use the faBolus name in a way that implies your fork is the official project. See
[NOTICE.md](NOTICE.md).
