# Architecture

faBolus is an iPhone app that owns a Tandem pump's Bluetooth link, and a phone host for remotes that
ask it to act. Everything that compiles is a Swift package under `Packages/`; the app target in `ios/`
is views and wiring, and so are the Mac app in
`mac/` and the Apple Watch app in `watch/`, remotes built on `RemoteClient`.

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
| `WatchLink` | The phone's link to a remote as an explicit state machine (`WatchLink`), the host that answers the remote from the session, the ledger and the alerts (`RemoteHost`, one for each `RemotePeer`: the Garmin, the Apple Watch, and each of up to four places for a Mac), and the Connect IQ adapter (`GarminTransport`). |
| `PeerLink` | The private link between the phone and its paired Mac, with no radio in it: pairing by a six-digit code the user compares, the encrypted session (CryptoKit's HPKE, new keys for each connection, messages counted), and each end's state machine (`PhoneEnd`, `MacEnd`). `MacCentral` is the phone's Bluetooth end, one central shared by a `MacLink` for each Mac, a transport under its own `WatchLink`; the Mac's is `RemoteClient`'s `PhonePeripheral`. |
| `RemoteClient` | A Swift remote's own side of the protocol (the Mac's and the Apple Watch's): what the phone last said and its age, the poll, the bolus being entered and the request sent, an unknown outcome's review and the alerts. `RemoteContent` is what both show of it: the words, the Details rows, the values. `MacContent` adds the menu bar item and the Mac's own settings, and `WatchContent` the watch's screen flow (`WatchFlow`, the Garmin app's rules), its short words and its complications' timeline. It shows doses by `faBolusCore`'s calculator and reaches no pump code. |
| `WatchConnection` | The link between the phone and the Apple Watch: `Connectivity` (what is used of Apple's WatchConnectivity, behind a protocol), the phone's end (`AppleWatchTransport`, a transport under its own `WatchLink`) and the watch's (`PhoneConnection`, `RemoteClient`'s transport). `OwnGlucose` is the watch's own look at Dexcom Share. |
| `PhoneApp` | The app's state and wiring, tested with `swift test`: `AppModel` (the only app state; views read it and act through it), `AppSettings`, the bolus flow, the first-launch wipe, the diagnostics export and the status publisher. `StatusContent` is what the widgets, the Live Activity and the Siri and Shortcuts actions read. |
| `HueLights` | Philips Hue lights from the glucose band or the alert conditions (a `PhoneStatusReader`), over the bridge's local CLIP v2 API: the settings, the pure rule from glucose and alerts to a look, the pinned HTTPS client and the controller that takes and restores lights. Informational only; it depends on `faBolusCore` alone. |
| `NightscoutUpload` | What a user's Nightscout site should hold of the pump's own records: each record's fields and lasting name, basal as stretches at one rate, and the comparison with what the site has accepted, which says what is still to send, the client that adds it, and the saved connection. It depends on `faBolusCore` alone. |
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

## The Apple Watch

The Apple Watch app is a remote like the Garmin's: it holds no pump code, which the `watch` gate checks, and the phone
decides every dose. `WatchConnection` is its link, both ends, over a small protocol (`ConnectivitySession`) that tests
stand in for. No test reaches Apple's own session (`SystemConnectivity`), which calls back on a queue of its own: try a change
to it on a watch. What goes how:

- **Live messages only for whatever asks or answers.** A poll, bolus, cancel or alert answer is handed to WatchConnectivity
  while the other side can be reached, or not at all. Nothing that acts is ever put in one of its queues. A bolus request
  with no answer is sent again by the app itself, with the same ID, for as long as the phone would take it (2 minutes).
- **The latest status is also left for the watch** as the application context while its app is closed, and a few dozen times
  a day as a complication update. The last 3 hours of readings go with it, for the chart. `ComplicationBudget` decides when, and
  `WatchSendLog` keeps when each went, for the diagnostics file. It is *kept*, not received (`ClientTransportEvent.kept`): it shows with its age, but never
  counts as the phone answering, carries no alerts and starts no bolus.
- **There is no pairing.** iOS joins the app only to its own copy on the paired watch.
- **The Dexcom Share sign-in goes live only** (`DexcomAccess`), when the user lends it, and is never left in the application
  context. Its end is left there too, by its revision, so a closed watch app hears of it and no older message brings the
  sign-in back.

`OwnGlucose` holds the watch's own readings: from the sensor as they come (`SensorReader`, the phone's G7 reader at a watch's
pace, which only listens beside Dexcom's watch app), and the newest Share values while the phone's reading is old. `OwnReading.fill` puts it in what the glance
and the complications draw, marked with its source, and nowhere else: `ClientFacts`, which every dose is worked out from, never
holds it, and no bolus starts while the phone doesn't answer.

A dose is confirmed by one whole turn of the Crown (`WatchFlow.turnCrown`), as Loop's watch app does. The Crown must have
rested since the dose came up, since it set the amount just before.

With `WatchConfig.checkWearer` the watch asks watchOS who wears it before it sends a bolus request (`WearerCheck`). That guards
the watch, not the phone: the phone judges every request the same.

An iPhone notification reaches the watch by itself, so the watch app posts none. It is an optional part of the build
(`FABOLUS_APPLE_WATCH=1`).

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

## The Nightscout upload

A one-way copy of the pump's records on the user's own Nightscout site. `NightscoutModel` (`PhoneApp`) is told after each
history sync and each minute that there may be something to send, and returns at once. In a task of its own it reads the
records from `HistoryStore` off the main actor and hands them to `NightscoutUpload`, which builds what the site should
hold, compares that with a ledger of what the site accepted, and sends the rest, newest first.

- It compares rather than remembering the newest record sent, because history arrives newest first and older records
  come later.
- Each treatment's identifier is made from the pump record it came from (`RecordIdentity`), so one sent twice replaces
  itself. Nightscout honours that from 15.0.7 on, so an older site is refused.
- A reading's trend arrow is the pump's own, never worked out. The history has none, so `ReadingArrows` notes it when the
  home screen's mirror is read, for the reading that is current then. One that comes after its reading was sent is added
  to it in place, and never changed or taken away.
- The backup CGM's readings fill in where the pump has none (`BackupGlucose`). Nightscout tells readings apart by their
  exact time alone, and the two time the same one a little apart, so each time gets a reading from one of them only: the
  pump's is waited for, and once the backup's is on the site the pump's isn't sent as well.
- What Nightscout has no field for goes in fields of faBolus's own, never in text: `calculator` on a bolus, `pumpNotice` on
  an alarm, `filledUnits`, `movedBySeconds`, `rateSource` on a basal rate, `stopReason` on a stop or a bolus cut short, `modeStart` on Exercise or Sleep,
  `controlIQChange`, and `pumpSettings` on a profile. Nightscout keeps them and counts none of them.
- The status (`NightscoutStatus`) is one record of what is known now: the pump's, the sensor's (`NightscoutSensor`) and the
  phone's battery, each only with its own switch. The sensor's goes in the fields of Nightscout's `xdripjs`, and what the
  pump's box has no field for in its `extended` lines.
- The profile's record carries the pump's other profiles and settings (`NightscoutProfile.Settings`). No routine read brings
  most of them, so while their switch is on the app asks for them once a day, on a pump set from the phone, with faBolus on
  the screen and no bolus about (`readAllSettings`). What hasn't been read yet goes as it was last sent.
- Each upload and each history sync leaves a line in the event log (`EventLog`), a file a day for 14 days that the
  diagnostics export ends with. So do the pump, the remotes and the backup CGM coming and going, and what any package tells
  `AppErrors`, which is where an error is reported. Its lines are fixed words, counts, times and codes: never a glucose
  value, a dose, a token, an address or text from a pump or a site. A new kind of line keeps to that.
- A fill sends past days the site lacks (`NightscoutModel+Fill`). `PumpSession.readBack` reads the pump's log back to a date,
  in the same turns after a sync as the whole log's copy, into a file of its own (`PumpLogFile`) that is deleted after. The
  history store never gets it: a clock set since would date it wrong. `PumpReadBack` places each record at its real time by
  the clock changes the log names, and stops where a missing record could hide one.
- `FillPlan` decides what goes, from everything the site holds of those days. A dose there is this phone's only when its
  identifier is one `RecordIdentity` gives a record just read, or one in the ledger. Any other covers the time around it, and
  nothing is sent there. The plan is shown, made again from a new look at the site once the user says yes, and only what is in
  both is sent. It runs in the uploads' own task, so nothing else is sent meanwhile.
- Nothing the site answers is read but its version, whether a new record mutes its alarms, whether it shows the CGM box,
  whether it took the records, whether it is open to anyone, and before a fill the times and amounts it holds. None of it is
  shown as the user's, and no command can come back.
- A failure waits and shows on the settings page only. The debug mock never uploads.

## Backup and restore

A backup (`BackupFile`, in `PhoneApp`) is one JSON file: the app's settings (`AppSettingsBackup`) and what the pump last said
of its own (`PumpSettingsBackup`, faBolusCore).

- Each setting `AppSettings` stores has a rule for it (`AppSettings.Key.backup`, a switch with no default), so a new one can't
  be added undecided. Pairings, passwords, tokens, the bolus ledger and history aren't in the types a backup is made of, and a
  test looks for a marker from every store that has one.
- A file is opened whole or not at all. The app's own saved values fall back field by field, which is right at a launch and
  wrong for a file, so what was read is written again and must hold everything the file did (`JSONValue.whole`). The
  settings are tried on a store in memory before any is set.
- With a passphrase the contents are sealed with AES-256-GCM, under a key made by PBKDF2; the header is sealed with them.
- `AutomaticBackup` writes when something changed and the app is open, to the app's iCloud folder or one the user picked. It
  writes only over a file this phone wrote that day for the same pump, and deletes none.
- `PumpRestore` (faBolusCore) compares a backup with the pump and names the next write; it is pure. `restoreToPump`
  (`PhoneApp`) makes it for one group the user confirmed, through the same `save…` as that group's settings screen, and reads
  the group back before the next. It is no second way to the pump: the policy, the session's holds and TandemKit's grant are
  the ones of any save.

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
Mac app and the Apple Watch app are two.

## The three repositories

- **faBolus**: the app, the widgets, the Apple Watch app, the Mac app, the packages above and the contract.
- **[TandemKit](https://github.com/faBolus-app/TandemKit)**: the pump protocol (messages, pairing, signing,
  the link), MIT, usable by other apps.
- **[faBolusGarmin](https://github.com/faBolus-app/faBolusGarmin)**: the Garmin watch app, a remote built
  against the vendored contract.
