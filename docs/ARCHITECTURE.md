# Architecture

faBolus is an iPhone app that owns a Tandem pump's Bluetooth link, and a phone host for remotes that
ask it to act. Everything that compiles is a Swift package under `Packages/`; the app target in `ios/`
is views and wiring, and so is the Mac app in `mac/`, a remote built on `RemoteClient`.

```text
ios/faBolus (SwiftUI views)          ios/faBolusWidgets (widgets, Live Activity)
        │                                     │
   PhoneApp ─ AppModel, settings, bolus flow  StatusContent (what the app publishes)
        │
  ┌─────┼──────────────┬──────────────┬───────────────┐
PumpSession          Alerts      GlucoseSources     WatchLink ─ RemoteHost, GarminTransport
  │  └ HistoryStore                └ DexcomBLE, ShareClient        └ RemoteProtocol
TandemKit (pinned)
        └──────────── faBolusCore: domain types, the dose composer, the access policy ───┘
```

## Packages

| Package | What it owns |
| --- | --- |
| `faBolusCore` | The domain types every other package is written against: `PumpState` (each value an `Observed<T>` with its measurement time), `PumpModel`, `PumpCapabilities` (what the app does with the pump, derived from its model, API version and feature bits, so no gate asks which model it is) and `PumpWording` (every phrase that sends the user to the pump, from those capabilities), `BolusOutcome` and the durable bolus ledger, `PumpAlert`, `GlucoseArbiter`, and the dose code: `DoseComposer` and `AccessPolicy`. No UI, no pump library. |
| `PumpSession` | The one owner of the pump. It runs TandemKit's link, keeps the pump's state, reads it on a priority queue, delivers boluses through the ledger, syncs and searches history, handles the pump's alerts and the remote-clear decision, and reports all of it as `PumpEvent`s. `PumpScript` is a scripted pump under the same session, for tests and the debug-only mock. |
| `HistoryStore` | The pump history and logbook on the phone (SwiftData). |
| `Alerts` | The alert pipeline: a pure engine turns the session's events, the ledger and the glucose state into the notifications that should be showing, and a coordinator posts and withdraws them, persisting what it owes the OS across a relaunch. It also gives the in-app banners and the alerts the watch mirrors. |
| `GlucoseSources` | The backup CGM sources (Dexcom Share, direct G6, direct G7), the registry that builds the selected one, their settings and credentials, and the CGM test. |
| `DexcomBLE` | The direct Dexcom readers, from LoopKit's CGMBLEKit (passive mode) and G7SensorKit. They listen alongside the Dexcom app and never write to a sensor. |
| `ShareClient` | The Dexcom Share client, vendored from LoopKit. |
| `RemoteProtocol` | The phone↔remote contract, version 2: typed messages, their wire form, and the contract files in `contract/`. It depends on nothing. |
| `WatchLink` | The phone's link to a remote as an explicit state machine (`WatchLink`), the host that answers the remote from the session, the ledger and the alerts (`RemoteHost`, one for each `RemotePeer`: the watch, each of up to four places for a Mac, and the Pebble), and the Connect IQ adapter (`GarminTransport`). |
| `PeerLink` | The private link between the phone and its paired Mac, with no radio in it: pairing by a six-digit code the user compares, the encrypted session (CryptoKit's HPKE, new keys for each connection, messages counted), and each end's state machine (`PhoneEnd`, `MacEnd`). `MacCentral` is the phone's Bluetooth end, one central shared by a `MacLink` for each Mac, a transport under its own `WatchLink`; the Mac's is `RemoteClient`'s `PhonePeripheral`. |
| `PebbleLink` | The private link between the phone and a Pebble that runs faBolus's firmware: `CFabolusLink`, the C state machine the firmware compiles too (pairing by a code typed in, the encrypted session, resends), and `PebbleLink`, the phone's end of it with its Bluetooth. Both are copied from faBolusPebble by `scripts/sync-pebble-link.sh` and changed there. `PebbleTransport` is a transport under `WatchLink`. `PebblePump` is `PumpSession`'s way to a pump whose pairing the watch holds (`PumpLink`): it carries reads and clearing an alert, and nothing that changes insulin or the pump's settings. |
| `RemoteClient` | A Swift remote's own side of the protocol (the Mac app's): what the phone last said and its age, the poll, the bolus being entered and the request sent, an unknown outcome's review and the alerts. `MacContent` is what the Mac app shows of it: the menu bar item, the Details rows, the words and the Mac's own settings. It shows doses by `faBolusCore`'s calculator and reaches no pump code. |
| `PhoneApp` | The app's state and wiring, tested with `swift test`: `AppModel` (the only app state; views read it and act through it), `AppSettings`, the bolus flow, the first-launch wipe, the diagnostics export and the status publisher. `StatusContent` is what the widgets, the Live Activity and the Siri and Shortcuts actions read. |
| `HueLights` | Philips Hue lights from the glucose band or the alert conditions (a `PhoneStatusReader`), over the bridge's local CLIP v2 API: the settings, the pure rule from glucose and alerts to a look, the pinned HTTPS client and the controller that takes and restores lights. Informational only; it depends on `faBolusCore` alone. |
| `GlucoseEffects` | LoopAlgorithm's glucose-effect math, copied and kept general: insulin effects from doses relative to the scheduled basal, the counteraction glucose shows against them, and carb absorption. No dose recommendation is in it. |
| `MealDetection` | Loop's missed meal detector and notification rules, and `MissedMealCheck`, which maps the pump's history, profile and the stored glucose to Loop's inputs and skips the check when one is missing or stale. Advice only: it depends on `GlucoseEffects` and `faBolusCore` and can't reach the pump. |
| `faBolusDesign` | Glucose-band colours and the other shared presentation tokens. |

TandemKit, the pump protocol, is a separate repository. `PumpSession` and `PhoneApp` pin the same
release of it.

## The dose path

Every bolus, from the phone's bolus screen or a remote, goes through one path:

1. **`DoseComposer`** (faBolusCore) decides from a snapshot of the pump's state, the access context and
   the ledger's block. It applies `AccessPolicy`, the pump's link, cartridge and bounds, the optional
   remote size limit, the calculator inputs' freshness, glucose freshness and, for a remote, the
   request's age and the recompute against the remote's estimate. It's pure: the caller reads the pump
   first and passes the result in.
2. **The bolus ledger** (`DurableBolusLedger`) records the request before anything is sent. It owns at most one
   delivery per request ID and the unknown-outcome block, which survives a restart until pump history settles it
   or the user confirms on the pump (on a Mobi, which has no screen, until the pump's records settle it or the
   user clears it beside a fresh read). A bolus runs alone, except that a Mobi takes a bolus all now during an
   extended bolus's later part.
3. **`PumpSession`** sends the bolus permission, the carb and BG entries and the initiate, follows the
   delivery, and settles an unknown outcome from history.
4. **TandemKit** grants write risk per call (`PumpConnection.send(_:allowing:)`), refuses any signed write
   outside its short allowed list, and signs the message. Every message's bytes are tested against the
   pumpX2 oracle.

The pump's own limits govern. The app adds two of its own that the user chooses: the optional remote size limit, and Tia
mode, which takes carbs only in odd grams. On a Mobi only, it also keeps these fixed limits:

- a 25 U bolus maximum;
- the extended-bolus limits (`ExtendedBolus`);
- for a temp rate, no 100 % and, apart from 0 %, no rate under 0.1 U/hr in any stretch it covers (`TempBasal`);
- the sleep-schedule checks, which carry a Sunday night into Monday when looking for an overlap (`SleepSchedules`).

Cancel is never gated. One pause applies to everything, a cancel included: when a Mobi's notice says its communications
are suspended (qualifying-event bit 19), TandemKit holds what isn't sent yet until the next notice without that bit. On a
t:slim the bit pauses nothing (`docs/ASSUMPTIONS.md` #22).

### While a watch holds the pump

A Pebble that runs faBolus's firmware can hold the pump's pairing in this phone's place. It then gives every bolus, its own
and this phone's, with its own checks, its own signing and its own durable record. Steps 1 and 2 above stay as they are for
a bolus from this phone. In place of steps 3 and 4, `PumpSession` hands the composed dose to the watch
(`runDeliveryThroughWatch`), under a name that the watch gives only once however often it's asked, and hears from it how it
went.

- What this phone doesn't hear is unknown and blocks here, until the watch says or, once the pump is back, its records do.
- The watch's "I never had it" counts only from the record of boluses that was asked, for the newest bolus, with nothing
  heard of it before (`RemoteBolusLedger.markNotInWatch`).
- A cancel goes to the watch, which keeps it when the pump is out of reach.
- When the pump moves, each side says which bolus it gave last, and whoever gets the pump gives none before the pump's own
  records reach that one.

The watch's code is C, in a repository of its own. It's held to this one by tests: the same checks give the same answers,
its record follows `DurableBolusLedger`, and this repository's own suites run with it between the session and a scripted
pump.

## The pump session

`PumpSession` is an actor and the only code that talks to TandemKit. TandemKit's link is a reducer
(`LinkReducer`) that owns every piece of link state: phases, the reconnect ladder, the one-in-flight
request queue, op-77 classification and probing. The session above it owns the pump's state, the reads,
the delivery and history, and records which commands this unit answers, so an unsupported read is sent
once and never again. One CoreBluetooth central per purpose, each with its own restore ID; the pump's is
`com.fabolus.app.pump`. A second central with the same ID crashes the app.

Freshness is a value the session is given (`FreshnessThresholds`): the glucose windows and the pump-status
window come from the user's settings; the IOB (5 min) and calculator (15 min) windows are fixed. Every
surface (phone, watch, widgets, Live Activity) judges age from the measurement time with the same
windows.

## The phone↔remote protocol

`Packages/RemoteProtocol/contract/` is the contract:

- `schema.json`, every message as JSON Schema;
- `fixtures/`, golden messages written by the Swift types (`GoldenFixtures`, checked by
  `GoldenFixtureTests`);
- `bolus_oracle_fixtures.jsonl`, the rows both calculators are tested against;
- `shared_constants.json`, the glucose bands and plausible range a remote keeps its own copy of.

An alert has no message of its own: it travels in the status, which always lists every alert showing, so a
later one makes up for any that was lost. `WatchLinkReducer` sends a status that brings the watch a new alert
ahead of routine traffic, with bounds that keep a slow Connect IQ from being handed a pile of sends, and never
at a bolus outcome's cost.

A message is `{ "version": 2, "kind": …, "payload": … }`, with no floating-point numbers. The phone sends
status, config (the watch's preferences, sent in full on connect and on change), history on request,
and bolus outcomes; the remote sends polls, bolus requests, cancels and alert clears. Authentication
belongs to the transport. A version 1 message gets one reply in version 1's form, so an old watch shows
"Update watch app"; its cancel is still acted on.

faBolusGarmin vendors these files at a pinned faBolus commit (`contract/PIN`, updated with
`scripts/sync-contract.sh`), and its tests read every fixture. A field's meaning can't drift between the
two without one side's tests failing.

## The app

`AppEnvironment` builds everything at launch, in the order it's needed: the first-launch wipe (the new app
keeps the earlier app's bundle ID and removes everything it stored), the ledger, the session, the alerts,
the backup source and the watch host. Tests and the debug mock build the same environment over
`PumpScript`. Widgets, the Live Activity and the Siri and Shortcuts actions read a `StatusSnapshot` the app
publishes to the App Group; they never reach the pump.

## Status readers

Something outside the alert and dose paths that reflects what the phone knows, such as the Hue lights, is
a `PhoneStatusReader` (`PhoneApp`). On every change and every minute the app hands each reader one
`PhoneStatus` (faBolusCore): the glucose the dashboard shows, the freshness windows, and every
`AlertCondition` the alert engine tracks, whatever the user's notification settings
(`AlertSnapshot.conditions`). A reader judges nothing a second way, is never waited on, and can't reach
back into the app. A new reader is its own package against faBolusCore, listed in
`AppModel.statusReaders`.

## One app, two pumps

A t:slim X2 has its own screen; a Mobi has none, so the phone is its display. Nothing asks which model it is
talking to: `PumpCapabilities` (faBolusCore), derived from the model, its API version and its feature bits, says
what the app does with the pump, and the screens and gates follow it. For a Mobi that means the Actions tab and the
pump-management writes (`PumpManagementAction`: the clock, the CGM session, the cartridge, stop and resume, temp
rates, Control-IQ's activities and settings, sleep schedules, profiles, alerts and sounds, delivery limits, quick
bolus), alerts acknowledged on the pump, alarms that repeat on the phone until acknowledged
(`AlertEscalation`), extended boluses, and settling an unknown outcome from the pump's own records. Every
consequential write is a `GatedPumpWrite` case with the gate it goes through, so `AccessPolicy` decides each
surface and action: the read-only switch stops the management writes, while cancelling, stopping insulin and
unpairing are never blocked by it. A t:slim gets none of these: its settings are changed on the pump.

Critical Alerts are wired through `AlertEscalation` but no build has Apple's entitlement yet. The protocol is
transport-independent, so another remote is a new transport and a new `RemoteHost` client, not a new format: the
Mac app is one.

## The three repositories

- **faBolus**: the app, the widgets, the Mac app, the packages above and the contract.
- **[TandemKit](https://github.com/faBolus-app/TandemKit)**: the pump protocol (messages, pairing, signing,
  the link), MIT, usable by other apps.
- **[faBolusGarmin](https://github.com/faBolus-app/faBolusGarmin)**: the Garmin watch app, a remote built
  against the vendored contract.
