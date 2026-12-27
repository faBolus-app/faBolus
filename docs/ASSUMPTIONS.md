# Assumptions

Values and behavior faBolus takes from pumpx2, captures or other references that haven't been confirmed
on a real pump or device. If something misbehaves, start here. Each entry gives the guess, where it lives,
what a wrong guess costs, and how to check it.

Three pumps are named: **P1**, a t:slim X2 at API 2.5 with the 16-character pairing code and no
cartridge, used on the bench; **P2**, a t:slim X2 at API 4.0 with the 6-digit code; and **P3**, a t:slim X2
at API 4.0 with the 6-digit code and a G6, benched with saline on 2026-11-14. What P3's bench confirmed
has been removed from here.

Entries keep their numbers: code, tests and notes cite them, and a number isn't reused when its entry is
resolved. Remove an entry once it's confirmed on hardware.

## 4. Bolus metadata: the type bits, the food and correction split, and the entries

faBolus builds a bolus's InitiateBolus and its entries the way pumpx2's captures show them
(`InitiateBolusRequestTest`, `RemoteCarbEntryRequestTest`, `RemoteBgEntryRequestTest`), byte for byte
(`BolusCommandsTests`). The delivered amount depends only on the total; everything here is the pump's record of
the bolus.

- **Captured, and matched:** a dose typed in units has type bits 8 and no food or correction volume
  (ID10650); carbs alone have bits 1 with the whole dose as food (ID10652, ID10653); carbs with a
  correction have bits 3 with the dose split into the carbs' part and the correction (ID10677, ID10678).
  The BG entry goes first, then the carb entry, then InitiateBolus, with the pump clock read again after
  permission. Both entries carry TimeSinceReset's seconds since boot and the bolus ID, and the BG entry is
  manual and remote (entry type 0, source 1).
- **Confirmed on P3:** bits 8, 1 (with both entries) and 10 (a correction with a BG entry) are taken and
  delivered, and the pump's history and screen record the entries. The carb entry's third byte has to be 1,
  as faBolus sends it: P3 answers 0 with status 1 and the bolus can't go.
- **Unverified:**
  - the split (bits 3) is in the captures only: no pump has been seen taking it from faBolus;
  - a calculator dose for a correction with no carbs goes as bits 8, like a dose typed in units; no capture shows
    that case;
  - a dose the user changed from the calculator's goes as all food (bits 1); no capture shows an edited dose;
  - the carbs' part is the calculator's, rounded to 0.01 U, and the correction is the rest of the dose.
- **Where:** `Packages/PumpSession/Sources/PumpSession/BolusCommands.swift`.
- **Verify:** on P2, deliver a carb bolus with a correction and confirm the pump's screen and its history show
  the food and correction parts as sent.

## 5. Direct G6: iOS shares the Dexcom app's link, and the pump doesn't block it

- **The guess:** `G6Observer` reads alongside the Dexcom app by connecting to the transmitter iOS is
  already linked to, as CGMBLEKit's passive mode does. It needs no transmitter slot of its own, and the
  pump's own G6 connection doesn't get in the way.
- **Where:** `Packages/DexcomBLE/G6/Sources/G6Observer.swift`,
  `Packages/DexcomBLE/Sources/DexcomBLE/DexcomCentral.swift`.
- **Risk:** availability only. If the link isn't shared, the source says why (`dexcomAppNotConnected`,
  `sensorNotFound` or the connection error) and never shows a reading.
- **Verify:** G6 reads for 24 h on a phone running the Dexcom app, with the pump connected.

## 8. Control-IQ's zone byte: not shown until verified

- **The guess, removed:** the earlier app turned `ControlIQInfoV2Response.controlStateType` (op-179) into
  Control-IQ's zone words by guessing that the raw values ascend with the zones. pumpx2 decodes it as an unnamed
  int, and controlX2 doesn't use it. faBolus doesn't decode or show it, and doesn't carry "suspended for low",
  which reads the same byte. Control-IQ on or off and its mode are shown.
- **A verifiable source:** op-57 `HomeScreenMirrorResponse.ApControlStateIcon` is named and mirrors the
  pump's own home-screen icon, if the pump answers op-57.
- **P3:** the mirror's Control-IQ state reads 0 (on and idle) and 200 (off); the other states are unseen.
- **Verify before showing a zone:** check op-57 on P1 and P2, and compare its icon with the pump's screen
  in each Control-IQ state.

## 9. G6 and G7: the Dexcom app's sign-in can finish before faBolus is listening

- **The guess:** control notifications go on only after the Dexcom app's authenticated, bonded challenge
  reply is seen on the authentication characteristic. This is CGMBLEKit's and G7SensorKit's rule;
  CGMBLEKit found that turning authentication off while the Dexcom app uses it breaks CoreBluetooth. If
  the Dexcom app signs in before faBolus's service discovery and notification setup finish, that cycle's
  reply is missed and no reading arrives. After two such cycles the status says the Dexcom app isn't
  connected.
- **How the others differ (protocol facts only; xDrip4iOS is GPL):** xDrip4iOS's G6 coexistence mode
  waits for the reply the same way, but counts the transmitter as bonded when the third byte is anything
  but 2 (CGMBLEKit requires 1) and doesn't check the authenticated byte. Its G7 mode turns on
  authentication, control and backfill notifications all at once on discovery, and when iOS answers
  "Encryption is insufficient" it disconnects and retries on the next cycle.
- **Where:** `G6Observer.received(_:on:from:now:)`, `G7Observer.received(_:on:from:now:)`,
  `AuthChallengeRxMessage`.
- **Risk:** availability only, plus a misleading status if it happens every cycle.
- **Verify:** the 24 h checks. If readings skip cycles, or the status blames the Dexcom app while it shows
  readings, record a session log (**Settings → About & help → Export Dexcom Bluetooth log**) and switch to
  xDrip4iOS's approach (G7) or its looser bonded check (G6).

## 10. G6: the transmitter's clock

- **The guess:** a G6 reading's time is relative to the transmitter's clock. `G6Observer` dates it from
  the clock start worked out from the latest `transmitterTimeRx` reply the Dexcom app asked for, as
  CGMBLEKit does. It keeps that clock start across launches, as CGMBLEKit stores it and xDrip4iOS dates
  its coexistence readings from it, and forgets it when another transmitter signs in. A reading with no
  known clock start isn't used, and the status says it's waiting for the clock.
- **Where:** `G6Observer.controlResponse(_:from:now:)`, `DexcomMemory.activationDate`.
- **Risk:** no reading from a new transmitter until the Dexcom app asks for the clock. A phone clock
  changed by hand shifts readings until the next clock reply.
- **Verify:** in the 24 h check, the first reading after setup arrives within one or two cycles.

## 11. G7: a reading's time is its arrival less the sensor's reported age

- **The guess:** as in G7SensorKit, a G7 glucose message carries the seconds since the sensor started
  and the age of its reading, so the reading was measured at arrival less that age, and backfill is
  dated from the latest message's sensor clock.
- **Where:** `Packages/DexcomBLE/G7/Sources/G7Observer.swift` (`glucose(_:from:now:)`,
  `flushBackfill()`).
- **Risk:** a notification delivered late (the app suspended past its background budget) would date the
  reading late, so it would look fresher than it is by the delay.
- **Verify:** in the G7 24 h check, compare faBolus's reading times with the Dexcom app's.

## 13. A bolus is absent from history only when no record shows the pump started it

An unknown outcome becomes "failed, never delivered" when a history search finds no record naming the
bolus among the initiate records (types 292, 293, 343, 298), requested (64–66), activated, delivery or
completed records, after reaching back past the moment the pump granted the permission (less 10 minutes),
with every record on the way received, no pump clock change in between, and the pump not reporting it
active. The permission records (338, 297) are ignored: the pump writes one when it grants permission,
which is exactly the bolus that never started.

- **Evidence:** the capture of bolus 3 in pumpx2's `btsnoop_hci.csv` has the initiate, requested,
  activated, delivery and completed records for a remote bolus, and a 297 record naming it before them.
- **Confirmed on P3 (API 4.0):** every bolus writes the requested and initiate records, a link dropped
  just after the request included. One cancelled before delivery starts writes no activated or delivery
  record, but its completed record names it.
- **Unverified:** that P1's older firmware writes them too, and the 10-minute margin.
- **Verify:** on P1, start a bolus and drop the link, and confirm a requested or activated record appears.

## 14. One pump clock for status, history and signing

The pump's TimeSinceReset `currentTime`, the CGM reading's timestamp, LastBolusStatusV2's timestamp and
the history records' times are read as one clock, the pump's own seconds since 2008. A time is placed on
the phone by the offset measured at the last TimeSinceReset, never by reading it as the phone's local
time.

- **Evidence:** in the bolus-3 capture TimeSinceReset reads 445539182 and the history records written
  13 s later read 445539195.
- **Known limit:** a history record from before the pump's clock was changed is placed by today's offset,
  so it is off by the change. A search for an absent bolus that crosses a clock change stays unknown
  (#13).

## 15. The pump session's timings

How often status is read while a bolus delivers (1 s), how long a delivering bolus may go without a status answer
before its outcome is unknown (90 s, one and a half request deadlines: two unanswered reads in a row, never one;
a poll on the wire gets its whole deadline, but one held in the queue behind other unanswered reads doesn't
stretch the 90 s), how long it's followed at most (30 min), when a history page counts as complete (2.5 s with no
frame), and how often an unknown outcome is searched for (every 2 minutes, 5 times a connection, and after a sync
that saved records; every 15 s while the pump still reports it active) are guesses, in
`PumpSession.Configuration`. How long the pump has to answer a request (60 s, `requestDeadline`) is one timer for
every request, reads and a bolus's writes alike, and is assumed too: how long a t:slim really takes to answer is
not measured. One request is on the wire at a time, so a cancel queued behind an InitiateBolus the pump doesn't
answer waits up to 60 s, and the phone says it can be stopped on the pump meanwhile. A routine read the pump
leaves unanswered twice in a row isn't asked again for one deadline, so a read it never answers can't hold the
wire for good and the alert reads and history searches still go; that gap is a guess too.

## 17. Which pump alert bits are CGM alerts

Pump notifications are posted under two switches, "Pump alerts & alarms" and "CGM alerts & errors". Every CGM
alert, and the alert bits pumpx2 names as CGM alerts or errors (19, 20, 22, 25, 27, 28, 29, 39–42, 44–46, 48), go
under CGM; every alarm, malfunction, other alert and reminder under the pump
(`NotificationRules.category(for:)`).

- **Unverified:** the firmware names of bits 19, 20 and 22 (`aaAlert_STUCK_BUTTON`,
  `aaAlert_CGM_SUPPORT_PACKAGE_ERROR`, `aaAlert_STK_CSP_REQ`) disagree with pumpx2's (low transmitter,
  transmitter alert, sensor expiring). A wrong bit only lands under the other switch; both are on by
  default.
- **Verify:** when the pump raises one of these, compare what it shows with the category the app posts it
  under.

## 18. Whether a t:slim acts on a remote clear (DismissNotification, op-184)

The earlier app never sent op-184 to a t:slim: its capability note said "t:slim X2 firmware silently
rejects a remote dismissal". op-184 is recorded as used in the field on P2, but no record shows a clear
that took effect. Each pump alert carries `remoteClear` (`available`, `tryable`, `unavailable`), decided in
one place, `RemoteClearing.decide`: the alert's own dismissable flag, then the class table
`RemoteClearing.knownClasses` (empty for the t:slim), then this unit's trial result. The phone and the
watch read it and nothing else; the watch clears only `available`.

While the class is unknown, the phone may try one clear (`tryable`). The pump's "cleared" (status 0) is
only a claim: the alert read that follows decides it for that unit and firmware. Gone, the unit clears.
Still showing is reported at once as `DismissOutcome.notCleared` ("clear it on the pump"), but recorded as
"doesn't clear" only if a routine read at least `PumpSession.trialSettle` (5 s) later still shows it, in
case the pump drops the alert a moment after answering; gone by then records nothing. Only an alert the
session held when the clear was sent counts, so one already cleared on the pump never reads as a clear
that worked.

- **P3 (API 4.0):** a clear of a CGM alert drew an op-77 and the pump's history logged a TIPS error for
  op-184 with error 6 (BAD_OPCODE); the pump then dropped the link, and the alert stayed. So a t:slim at
  API 4.0 refuses the opcode itself, whatever the alert, and `knownClasses` says so.
- **Unverified:** whether P1 (API 2.5) acts on op-184, and how soon after answering the pump's alert read
  reflects a clear.
- **Verify:** on P1 and P2, clear a real alert from the phone and confirm it goes from the pump's screen
  and from the next alert read.
- **Then finish it:** add a row per class to `RemoteClearing.knownClasses` (`PumpClass(model: .tslim,
  apiVersion: …)`: `.clears` or `.doesNotClear`), and delete the trial:
  - `RemoteClear.tryable`, `PumpSessionRecord.remoteClearTrials`, `PumpAlertLists.unitClears`;
  - in `PumpSession`: `remoteClearTrialResult`, `trialCheck` (with `statusRead(for:)`, `statusKind(of:)`,
    `isShowing`, `recordRemoteClearTrial`), `pendingTrial` with `PendingRemoteClearTrial`, `trialSettle`
    and `settleRemoteClearTrial`;
  - `DismissOutcome.notCleared`, and the `dismissLeavesAlert` knob in `ScriptedPump`;
  - the phone's "Try clearing from phone" action (`AppModel+Actions.swift`, `Presentation.swift`,
    `PumpAlertsList.swift`);
  - their tests: `theTrialDecidesFromTheReadsAfterTheClear`, `anAlertThatGoesLateRecordsNothing`,
    `aClearOfAnAlertNoLongerHeldIsNotATrial`, `aNewPairingDecidesAlertsFromItsOwnRecord`,
    `theTrialIsKeptPerUnitAndFirmware`, `anAlertClearedOnThePumpDoesntCount`,
    `anOlderRecordReadsAsUnknown`, and the trial cases in `PresentationTests`.

  The status format and the watch don't change, and `aClassKnownToClearIsAvailableWithNothingRecorded`
  and `aClassKnownNotToClearIsUnavailableAndNothingIsSent` keep passing.

## 19. A bolus that ends short is "stopped", and why

- **The guess:** pumpx2 doesn't name `BolusCompleted`'s completion status, so the outcome can't tell a cancel
  from an alarm or an interruption. A bolus whose authoritative delivered amount is below the request ends as
  `BolusOutcome.stopped(delivered:requested:)`, shown as "Bolus stopped" with both amounts. The cancel result
  the phone shows ("Bolus cancelled") comes from the pump's answer to the cancel, not from history. The logbook
  shows a bolus as stopped, with both amounts, when its completion status is one taken to mean cut short (0, 1,
  2, 4 or 6) and less was delivered than requested. It names the cause from the status, with these assumed
  meanings: 0 stopped on the pump, 1 by an alarm, 2 by a malfunction, 4 cancelled from a phone, 6 for a
  predicted low. Which status a t:slim records for each was unverified.
- **P3:** a cancel records 0, from the phone or the pump's screen alike, before delivery starts or part
  way. 4 was never seen, so the logbook can't tell the two apart and names 0 only as stopped. A dropped
  link doesn't stop a bolus, so there is no link-drop case. The alarm case is unverified.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/BolusOutcome.swift`,
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Delivery.swift`,
  `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`.
- **Verify:** let a bolus be stopped by an alarm and compare its completion status with the logbook's name.

## 20. The pump's CGM hardware string is the G6 transmitter ID

- **The guess:** `CGMHardwareInfoResponse.hardwareInfoString` (op-97) is the G6 transmitter ID. The earlier
  app used it that way. `G6TransmitterID.normalized` accepts it only if it's six letters and digits, and
  an ID typed in settings wins.
- **Evidence:** on P1, `CGMHardwareInfoRequest` (op-96) was answered with no sensor paired; with a sensor
  it's untested. Don't use `GetG6TransmitterHardwareInfo` instead: on P1 it draws op-77 and a dropped
  link. faBolus sends that read only on demand, for a Mobi's stored G7 pairing code (section 84).
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift`,
  `Packages/GlucoseSources/Sources/GlucoseSources/GlucoseSourceRegistry.swift`.
- **Verify:** with a G6 paired to the pump, compare **From the pump** in **Settings → CGM & backup** with
  the transmitter's printed ID.

## 21. The delivered amount after a mid-delivery cancel, and at a larger dose

- **The guess:** when a bolus ends, the amount the pump reports in `LastBolusStatusV2` (or, failing
  that, the history's completed record) is what went in: the partial amount when the bolus was cancelled
  or stopped partway, and the full amount at any size. Only a 0.10 U delivery has been checked on a pump
  (its screen agreed), and it finishes too fast to cancel partway.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Delivery.swift` (`settleFinished`),
  which sets the outcome the phone and the watch show.
- **Risk:** the bolus outcome shows the wrong amount ("Bolus stopped" with a partial amount, or
  "delivered").
- **P3:** cancelled part way, from the phone (219 of 1000 mU) and on the pump (89 mU), LastBolusStatus B
  and C and the history's completed record agree, and the pump's screen shows the amount cut to two
  decimals (0.08 U). A cancel in the ~15 s before delivery starts puts in 0, and LastBolusStatus then keeps
  the bolus before; the history's completed record settles it.
- **Verify:** deliver 1–2 U in full and compare the request, `LastBolusStatusV2` and the pump screen, and a
  cancel that arrives just as the bolus finishes.

## 22. The pump's comms-suspended notice (qualifying-event bit 19)

- **The guess:** the bit needs no action from the phone. pumpx2 names it `PUMP_COMMUNICATIONS_SUSPENDED` (524288)
  and gives it no handler. On a t:slim faBolus pauses nothing on it. On a Mobi, TandemKit holds every request not yet
  sent, a cancel included, until the next notice without the bit. controlX2 pauses every send for 5 s per notice.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession.swift` (`qualifyingEvents`).
- **Risk:** if the pump really stops answering while the bit is set, a request sent meanwhile waits for its
  60 s deadline (guess #15), and an InitiateBolus that times out is an unknown outcome, which blocks new
  boluses until history settles it. Nothing is sent that a pause would have kept back from the pump.
- **P3:** never seen, across boluses, cancels, a suspend and resume, a clock change and dropped links.
- **Verify:** on P1 and P2, record the qualifying events across a bolus, a cancel, a cartridge change and
  a suspend and resume, and note when bit 19 comes and whether a request sent just after it is answered.

## 25. When a t:slim says its CGM reading isn't one to dose from

- **The guess:** the pump's home screen (HomeScreenMirror) shows a CGM alert icon other than "no error"
  (255) whenever its reading shouldn't be used, a Libre's Check BG trend icons are 8-13, and an EGV status
  of 2 or 3 means LOW or HIGH. faBolus lets the pump's reading correct a dose only when the icon read for
  the attempt is 255, the trend isn't Check BG and the status isn't LOW or HIGH; otherwise the dose is for
  carbs only, or from a typed BG. No recording shows the icon in any state but no error, or a Libre, and
  nothing shows which icon a t:slim shows in which sensor state, or what number comes with LOW or HIGH.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/PumpState.swift` (`glucoseCaution`),
  `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (the mirror and EGV cases).
- **Risk:** fails closed for the dose. If a t:slim showed a non-255 icon in normal use, every CGM
  correction from the pump's reading would stop. The mirror has to be read for each dose: a pump that
  never answers it gets no CGM correction at all.
- **P3:** the icon stayed 255 through normal readings and through a CGM high alert. Later in the session
  CurrentEGVGuiData read 0 mg/dL with status 4 for at least two minutes; what the sensor was doing then
  isn't known.
- **Verify:** on P1 and P2, run the bench's `cgm` read through a sensor's warm-up, a normal reading and a
  sensor error, and note the alert icon, the trend icon and the EGV status with each.

## 27. The calculator snapshot's too-many-boluses bytes

- **The guess:** bytes 24 and 25 of the calculator snapshot are set when the pump says too many boluses
  were asked for (the hourly limit and IOB). The layout is pumpX2's; P3 never set either. Bytes 7-8 (the
  insulin left, whole units) and 20-23 (the bolus insulin delivered in the last 60 minutes, milliunits,
  partial amounts and the pump's own boluses included) are confirmed on P3. faBolus asks the user to confirm
  from them, on the phone and on a remote.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/DoseConfirmation.swift` (`confirmations`);
  `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift`.
- **Risk:** a wrong reading asks too often or not at all; no confirmation changes or blocks a dose, and
  the pump's own limits still apply.
- **Verify:** with saline, note bytes 24 and 25 when the pump refuses a bolus for its hourly limit.

## 29. Carbs off on the pump (the calculator snapshot's byte 13)

- **The guess:** byte 13 of the calculator snapshot is 0 when the active profile has carbs turned off. faBolus
  then takes the calculator's food entry as insulin units and sends the bolus as a dose with no carbs: no carb
  amount, no RemoteCarbEntry, and the same food and correction fields as any dose with no carbs (whether the pump
  expects something else in them with carbs off isn't known). It doesn't need the carb ratio then, since what the
  pump reports for it with carbs off isn't known.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/PumpState.swift` (`carbsOff`, `isUsable`);
  `Packages/faBolusCore/Sources/faBolusCore/DoseComposer.swift` (`CalculatorFood`);
  `Packages/PumpSession/Sources/PumpSession/BolusCommands.swift`.
- **Risk:** low. A dose with no carbs is what faBolus already sends for a correction or a dose in units;
  an entry typed before carbs were turned on or off is refused, never converted.
- **P3:** with carbs off, byte 13 is 0 and bytes 14-17 still carry the carb ratio. The pump's own
  calculator then sends the dose as bits 1 (food) with no carb entry.
- **Verify:** with saline and carbs off, a dose from faBolus's calculator: note that the pump takes it and
  what its history records.

## 30. Which bits a t:slim raises, and when

- **The guess:** a t:slim raises each qualifying-event bit when the thing it names changes, so the reads a notice
  brings keep the display current. faBolus reads what each bit names (limited to the reads it already sends), and
  syncs history after the notices that may add to the pump's log. TandemKit clears the bits when the link becomes
  ready and after every notice (a clear held back by a signed write goes when the wire frees). The bit values are
  confirmed; which bits a t:slim raises, how often, and whether it keeps a bit set, sending no new notice for it,
  until the phone clears it are not. The scripted pump can behave that way (`holdsNoticesUntilCleared`), so the
  clears are tested against the worst case.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Reads.swift` (`NoticeReads`);
  `Packages/PumpSession/Sources/PumpSession/PumpSession.swift` (`qualifyingEvents`).
- **Risk:** low for a dose, which reads its own inputs fresh. Alerts are read on no timer (only on connecting, a
  notice, a dismiss, the foreground, a notification record in the pump's log, and every 15 s while a bolus goes;
  the kinds showing are read with the status, guess 45), so a missed alert notice leaves a pump alert off the
  phone until the next alert read, about a minute when the log sync brings its record; the pump still sounds it.
  Status is read every 4 minutes (every minute while a bolus goes), and history after a bolus, basal, extended
  bolus, BG, CGM, clock, suspend or resume notice and every minute. Every read is an exchange the pump's battery
  pays for.
- **P3:** bits 5 and 10 come with a bolus, 11 about once a minute while IOB changes, 14 with a BG entry
  (remote or typed on the pump), 15 with a CGM reading, 16 with the battery, 31 with a revoked permission,
  and 8, 15 and 20 with a clock change. A cartridge change wasn't recorded, and no alert, alarm or
  reminder was raised.
- **Verify:** on P1 and P2, record the notices across a bolus, a cancel, a suspend and resume, a CGM
  reading, a cartridge change and a battery change, and raise an alert, an alarm and a reminder with
  saline: each should bring its bit. One that doesn't needs a timed alert read again.

## 31. The reconnect cooldown on iOS, and whether a t:slim says it is in pairing mode

- **The guess:** TandemKit waits before a reconnect by CoreBluetooth's error: 3 s after a supervision timeout
  (`CBError` 6), 10 s after a connect that failed, 1 s otherwise, doubled per failure in a row up to 30 s. It
  counts failures since the link last held, not since the last connect. That these waits suit a pump isn't
  confirmed. The pairing scan's 120 s timer stops early only when the strongest pump advertises that it is
  accepting connections, which a Mobi does; nothing shows a t:slim X2 advertises that state, so for a t:slim the
  timer runs until a pump is picked.
- **Where:** TandemKit's `LinkConfiguration` (`cooldown`, `cooldownAfterTimeout`,
  `cooldownAfterFailedConnect`, `pairingScanTimeout`) and `PumpRegistrationState`.
- **Risk:** low. Reconnecting never stops; a wrong base only makes a reconnect a few seconds early or late.
- **P3:** at the range edge the link dropped with `CBError` 6 after holding, and came back on the way back.
- **Verify:** at the range edge, record the drops' errors and how long each connection lasted (BAT-009's
  bench), and on P1 and P2 log the manufacturer data a pump in pairing mode advertises.

## 32. A pump's log can restart

A `HistoryLogRequest`'s start is the newest record wanted, and the pump streams from it down, newest first:
confirmed on P3 for a page below the newest record, and 250 and 255 come back whole. When the pump's newest
record is older than one the phone holds, faBolus takes the log as restarted: it drops what it holds and the
logbook, and fetches the log again. The boluses unknown then are from before the restart, and the new log can't
show they never started, so history never settles them as absent: they stay unknown until the pump confirms them.
No t:slim has been seen restarting its log.

- **Known limit:** a restarted log that has grown past the newest record the phone holds before the next sync
  isn't noticed: what the phone holds then hides the new records with the same numbers, and an unknown bolus from
  before the restart could be settled as absent.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+History.swift` (`fetchPage`,
  `runHistorySync`).

## 33. The chart's basal line comes from Basal Delivery records

- **The guess:** the chart draws the basal rate from the pump's Basal Delivery records (type 279), written
  every five minutes, as `commandedRate` in milliunits an hour while the source (bytes 10-11) is 1 to 4
  (profile, temp rate, Control-IQ, both), and from Basal Rate Change records (type 3, the commanded rate as
  a float in U/h) too. Suspended spans come from Pumping Suspended and Pumping Resumed (types 11 and 12),
  and a type 279 with source 0 (suspended) or a rate of 0xFFFF is skipped. The milliunit scale is from
  pumpX2's fixtures (a temp rate's 1600 beside a profile rate of 1000), not a capture of ours. Whether a
  type 279's time is the start or end of its five minutes isn't known, so a change may be drawn up to five
  minutes off.
- **Why:** with Control-IQ on, a t:slim drew no basal line at all over three hours after a
  re-pairing: it writes few Basal Rate Change records for Control-IQ's changes.
- **Where:** `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift` (`batch`, `deliveryRate`),
  `Packages/faBolusCore/Sources/faBolusCore/DeliveredBasal.swift`.
- **Risk:** display only. A wrong scale draws the line ten times too high or low; nothing a dose uses
  reads it.
- **Verify:** with Control-IQ on, compare the line over a few hours with the pump's own basal graph and the
  current rate on its home screen.

## 34. The home screen's basal icon and a temp rate's percent

- **The guess:** byte 5 of the pump's home screen (HomeScreenMirror) is its basal icon, with pumpX2's ids: 4
  while delivery is suspended, 5 while Basal-IQ has stopped basal for a predicted low, 2 while a temp rate runs
  and 3 for a zero temp rate. TempRate (op 43) says in byte 0 whether a temp rate runs and in byte 1 its percent.
  faBolus shows the basal as suspended, or as a temp rate with its percent, from them. P1 answered TempRate on
  the bench, but no recording has a suspension or a temp rate running.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (`PumpBasalParts`, and the
  mirror, CurrentBasalStatus and TempRate cases), `Packages/PumpSession/Sources/PumpSession/PumpSession.swift`
  (the TempRate read).
- **Risk:** no dose is sized from the basal state, but a recent read that says suspended holds a bolus until it is
  resumed (`DoseComposer.availability`, and again before a bolus is sent). A wrong byte would hold one that could go,
  until the pump next reports itself delivering, or let one be asked for that the pump itself then refuses: it is
  assumed to refuse a bolus while suspended. It would also show a suspension or a temp rate that isn't there, or miss one. A Basal-IQ
  suspension is shown apart from the pump's, since a bolus still goes.
- **P3:** a 150 % temp rate reads byte 5 = 2, and TempRate active, 150 %, 900 s. The suspended icon wasn't
  read.
- **Verify:** on P1 and P2, suspend the pump, check that faBolus holds a bolus and that the pump refuses one, and read the mirror and CurrentBasalStatus, resume and read
  them again; then set a 150 % temp rate and read the mirror and TempRate. On a Basal-IQ pump, read the
  mirror during a predicted-low suspension. On a Mobi, read the mirror suspended, resumed and with a zero
  temp rate, and note when its icon changes after a resume (#52).

## 35. The home screen's status and bolus icons, IOB time left, and the CGM session's times

- **The guess:**
  - Bytes 2, 3 and 4 of the pump's home screen (HomeScreenMirror) are its first status icon (1 the transmitter, 4
    the transmitter out of range), its second (1 a calibration's blood drop) and its bolus icon (0 a bolus
    running, 1 a Control-IQ automatic bolus running), with pumpX2's ids and offsets. A Mobi's reply is assumed to
    carry the same three icons at the same bytes, with the same values.
  - The IOB reply's byte 4 is the time left of insulin action. faBolus shows it only when byte 16 says the
    Mudaliar model (0).
  - The mirror's byte 7 is the "+" shown before the cartridge's units, and InsulinStatus's byte 3 the level below
    which the cartridge is marked low (both pumpX2's offsets).
  - CGMStatus (op 81) carries the last calibration (bytes 1 to 4) and the sensor start (5 to 8) in pump time,
    with 0 for unset. faBolus shows them while a session runs. With no CGM type read, a Libre's or a G7's last
    calibration is taken to be 0, so its row is left out.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (the mirror, ControlIQIOB and
  CGMStatus cases, `statusIcons`), `Packages/PhoneApp/Sources/PhoneApp/PumpDisplay.swift`.
- **Risk:** display only: no dose reads any of them. A wrong byte would show a mark, a time left or a time
  that isn't the pump's, or miss one.
- **P3:** the IOB time left resets to 5 h at each bolus and counts down; CGMStatus's session start and
  length match the pump's screen; status icon 1 reads 1 with a G6 running. The bolus icons, the calibration
  drop and the out-of-range icon weren't seen.
- **Verify:** on P1 and P2, read the mirror with a bolus running, with a calibration due and with the
  transmitter out of range; read ControlIQIOB on P1 (Control-IQ off) after a bolus and compare the time left
  with the pump's IOB screen; read CGMStatus during a G6 session and compare with the pump's CGM info screen.

## 37. Whether a granted bolus permission lapses

Bit 31 is the pump taking back a granted permission, confirmed on P3: it comes when the pump's own bolus
screen opens while the phone holds a permission, and a release after it answers status 1. A delivery that
has its permission and hasn't queued InitiateBolus then stops, releases the permission and sends nothing
more.

- **Unverified:** whether a permission lapses by itself. P3 kept one 120 s, and one 30 s right after its
  own bolus, without revoking. One held 600 s saw bit 31 0.5 s after the phone's release went out at 600 s,
  so a 10-minute lapse and a revoke raised by that release can't be told apart.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession.swift` (`qualifyingEvents`),
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Delivery.swift` (`DeliveryInProgress.stopReason`).
- **Risk:** fails closed: a stop before InitiateBolus delivers nothing.
- **Verify:** hold a permission past 600 s with the pump untouched.

## 39. CGM status B's grace period time left

- **The guess:** after CGM alert 32 (the G7 grace period ending soon), CGM status B (190 → 191) carries the time
  left at bytes 14 to 17 and the grace flag at byte 19, as pumpX2 lays it out. faBolus reads B for it below API
  4.1; at 4.1 or later form C is expected, which faBolus doesn't read for this, so the alert keeps its own text
  there. faBolus says about 2 hours from 2101 to 7500 s left and about 30 minutes from 1 to 2100 s, in alert 32's
  detail. Whether the time left is the session's or the grace period's own is unshown; the windows don't depend
  on it. Form C (204 → 205) has form B's bytes at form B's offsets (pumpX2), so a Mobi that answers C routinely
  gives the time left from it the same way.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession.swift` (`readGracePeriodIfRaised`),
  `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (`PumpAlertLists.graceDetail`).
- **Risk:** display only. A wrong byte would say the wrong time left, or none.
- **Verify:** on P2 with a G7, let a session run into its grace period and compare B with the pump's screen.

## 42. A history record is a bolus's only when it is no older than the bolus's acceptance

- **The guess:** a completed-bolus record settles an unknown outcome only when it carries the bolus's ID,
  states the requested amount (when it states one), is no older than the moment the pump granted the
  bolus's permission less 10 minutes, and comes from the log the bolus was recorded in (not one that
  restarted since). With no pump clock recorded at the acceptance, the earliest time is worked out by the
  clock anchor: 40 minutes (the longest a bolus is followed, plus the margin) before the outcome became
  unknown, or 10 minutes before the entry's last move. With neither, no record settles it.
- **Unverified:** whether a pump's bolus IDs restart after a reset, a software update or a pump replaced
  under the same serial; if they do, an old record with the same ID and a common amount would otherwise
  read as this bolus's. The 10-minute margin is a guess too.
- **Where:** `names` and `earliestRecordTime` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession+History.swift`, and `settleFinished` in
  `PumpSession+Delivery.swift`.
- **Risk:** a pump clock set back by more than the margin, or a phone clock set while the outcome was
  unknown with no pump clock recorded, can make the bolus's own record look too old. The outcome then stays
  unknown until the user confirms it on the pump: that fails closed.
- **Verify:** note the bolus IDs before and after a pump reset on P1 and P2.

## 43. How long a bolus started on the pump reads as going

- **The guess:** CurrentBolusStatus reports a bolus started on the pump as going only while it delivers, a
  few minutes at most. While it does, faBolus reads alerts every 15 s and status every minute, and its
  Live Activity shows the bolus.
- **Unverified:** how a t:slim reports an extended bolus there: for its whole length, its first part, or
  not at all.
- **Where:** `bolusUnderway` and `intervalWhileBolusing` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Reads.swift`.
- **Risk:** if an extended bolus reads as going for its whole length, faBolus reads alerts every 15 s for
  hours, which costs the pump's battery; no dose depends on it.
- **Verify:** with saline, start an extended bolus on the pump and record CurrentBolusStatus through it.
  If it stays active, limit the faster reads to a normal bolus's length or to boluses the phone tracks.

## 44. Whether Control-IQ's automatic boluses are in the last bolus

- **The guess:** the last bolus shown on the dashboard, the Live Activity, the watch and in Siri is the
  newer of the pump's LastBolusStatus (read after a bolus the phone delivered) and the newest Bolus Completed
  record in the pump's history (`LastBolus`). A Bolus Completed record carries a bolus ID but no source.
  pumpx2's Bolus Delivery record does carry one, and source 7 is a Control-IQ automatic bolus.
- **Unverified:** whether a t:slim writes a Bolus Completed record for a Control-IQ automatic bolus. If it
  does, the last bolus can be an automatic one rather than the last one a person gave.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/LastBolus.swift`, fed from `HistoryProjection`'s
  bolus markers in `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`.
- **Risk:** display only; no dose reads it. Someone could take an automatic correction for their own last
  bolus, or the reverse.
- **Verify:** on a pump with Control-IQ on, after an automatic correction, read the history and look for a
  Bolus Completed record whose bolus ID matches a Bolus Delivery record with source 7. If there is one, mark
  automatic boluses (by joining the two records on the bolus ID) and say so where the last bolus is shown.

## 45. Whether a notification clearing on the pump raises its bit

- **The guess:** none is made. Clearing an alert, alarm, reminder, CGM alert or malfunction on the pump (the user
  dismissing it there, or its condition ending) may raise its qualifying-event bit, as raising one is assumed to
  (guess 30). Nothing on record says so, and pumpX2 names no bit for a clear. The pump's log records each clear
  (Alert Cleared 26, Alarm Cleared 28, Reminder Dismissed 29, the CGM alert clears, and each acknowledgement),
  but only when the phone asks for it.
- **What faBolus does:** it reads a kind's status on its bit, and adds three reads that hold without the bit: the
  alert lists when a synced page of the log (every minute) holds a notification record from this connection, the
  kinds showing with the status every 4 minutes while one shows, and all of them on coming to the foreground.
  Nothing is read on a timer while none shows. A clear from the phone or a remote reads the lists again at the
  session's next tick, seconds after the pump confirms it.
- **Where:** `notificationRecordsSeen` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession+History.swift`, `readShowingAlerts` in
  `PumpSession+Reads.swift`, `setAppActive` in `PumpSession.swift`, `isNotificationRecord` in
  `HistoryProjection.swift`.
- **Risk:** without the bit, a notification cleared on the pump stays on the phone, the watch and the Live
  Activity for about a minute (the log sync), at most 4 minutes (the status read) while the phone is
  connected; with no connection it stays until the phone reconnects, which reads every list. Showing an
  alert after it cleared fails safe. The added reads are a few exchanges an hour while an alert shows.
- **Verify:** with saline, raise an alert, an alarm and a reminder, clear each on the pump, and record the
  notices and how soon the phone's list follows. If each clear brings its bit, the status-read and log
  backstops can go.

## 46. The bedtime check's pump facts and assumptions

- **The guess:**
  - The low-insulin alert comes at PumpSettings byte 0 (`lowInsulinThreshold`, units). Before PumpSettings is
    read, InsulinStatus byte 3 (#35) stands in for it.
  - The low-power alert is assumed to come at about 25% (nothing on record ties a percent to alert ids 2 and 3),
    the default of a setting. The overnight drain is measured from the battery readings faBolus records, plus
    25%; with too little recorded it is taken as 1.5% an hour (a charge is stated to last up to 7 days; 1.5% an
    hour is under 3 days, to allow for the phone's link and a CGM).
  - PumpSettings bytes 2 to 4 are Auto-Off on and its time in hours (5 to 24 h), and Auto-Off alarms after that
    long with no button pressed on the pump. Whether the phone's UserInteraction resets it is unconfirmed.
  - CGM status B (op 190 → 191) answers on a t:slim from API 3.2 to 4.0, where faBolus reads it in place of
    form A, with the time left at bytes 14 to 17 for the session (a G7's including its 12-hour grace period,
    which faBolus takes off outside the grace period), the sensor type at byte 18 and the transmitter battery
    at byte 9. Above 4.0, form C (op 204 → 205) is expected when the pump reports dynamic CGM warm-up;
    TandemKit 0.16 has it, but faBolus doesn't read it on a t:slim yet, so form A stays there.
  - A G6's session is taken as 10 days from the start the pump reports, here and for the phone's "about" time left. The
    time left form B gives for a G6 isn't used: it is unconfirmed.
  - The Control-IQ Sleep schedules are op 106 → 107, four of 6 bytes (on, days with Monday bit 0, start and end
    in minutes after midnight), read hourly and on the Control-IQ notices.
  - The overnight insulin is the higher of the rate the pump delivers now and what it delivered over the same
    hours last night (basal from Basal Delivery records, #33, and every completed bolus), plus 25%.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/BedtimeCheck.swift`,
  `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (CgmStatusV2, PumpSettings, ControlIQSleepSchedule),
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Reads.swift` (`onThisPump`, the `userSettings` group).
- **Risk:** advice only: nothing doses from any of it. A wrong level or rate warns too late, too early or not at
  all; a pump that refuses one of the reads is handled like any other refused read (it goes last, then rests).
- **Verify:** on P2 and P3, read PumpSettings and compare with the pump's Low Insulin and Auto-Off screens; read
  the Sleep schedules after setting one; read CGM status B during a G6 and a G7 session and compare the time left
  with the pump's CGM info screen; note the battery percent at bedtime and wake over a week; and read form A's
  byte 0 during a running session.

## 47. The insulin delivery profile reads

- **The guess:** ProfileStatus (62), IDPSettings (64, the profile's ID) and IDPSegment (66, the ID and a segment
  index from 0) read the active profile as pumpX2 decodes them, with IDPSegment's last byte a bitmask of the
  fields set (1 basal, 2 carb ratio, 4 target, 8 correction factor, 16 start time). Every t:slim and every Mobi
  is assumed to answer all three, with no API check; the T-1 sweep's op-77 for both on P1 came from requests sent
  with no cargo.
- **Unverified:** that P1 (API 2.5) and P2 answer them; that a t:slim sets the status bits (a segment whose
  bits are all clear reads as having no values, so the missed-meal check doesn't run); whether IDPSettings'
  insulin duration is the stored one or Control-IQ's 5 h; which of the notice bits 8192 and 1048576 a t:slim
  raises for an edit, a profile switch or a segment boundary.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Profile.swift`.
- **Risk:** a pump that rejects a read draws op-77 (on API 2.5 also a dropped link) and the read ends; it is
  asked again after 30 minutes, on the next connection or from the missed-meal setting's "Try again". No
  dose reads the profile.
- **Verify:** on P1 and P2, read the three and compare each segment with the pump's Personal Profiles
  screen; edit a segment on the pump and record which notice bits arrive.

## 48. The pump's day for a profile segment

- **The guess:** a segment's start minute is by the pump's own wall clock, so faBolus places it with the
  measured offset between the pump's clock and the phone's (TimeSinceReset), not the phone's time zone.
- **Where:** `InsulinDeliveryProfile.pumpMinuteOfDay(at:)` in
  `Packages/faBolusCore/Sources/faBolusCore/InsulinDeliveryProfile.swift`.
- **Risk:** a wrong boundary uses the next or previous segment's ISF and carb ratio for part of the missed-meal
  lookback; the calculator snapshot's mismatch check re-reads the profile at most every 30 minutes.
- **Verify:** with the pump's clock set an hour off the phone's, check that the profile segment the app
  places for now matches the calculator's current carb ratio.

## 49. What the history says about a bolus, for the missed-meal check

- **The guess:** BolusDelivery's source 7 is a Control-IQ bolus (pumpX2's CONTROL_IQ_AUTO_BOLUS); its
  requestedLater or type bit 2, or a Bolex record, marks a bolus extended; BolusRequestedMsg1's carb amount
  is the grams entered with it; a CarbEntered record is a carb entry the user made, at its time; a
  BasalRateChange or BasalDelivery rate is the rate delivered from its time on.
- **Unverified:** whether the pump writes a CarbEntered record for carbs whose bolus was cancelled before any
  insulin went in; whether BolusRequestedMsg1 reports 0 carbs with carb entry off.
- **Where:** `bolusDetail(_:)` in `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`;
  `MissedMealCheck` in `Packages/MealDetection/Sources/MealDetection/MissedMealCheck.swift`.
- **Risk:** a bolus taken for automatic suppresses nothing, so a meal bolused without carbs could still be
  announced; a bolus with no detail at all is taken as one without carbs and suppresses the alert. A carb
  entry with no insulin still counts as eaten, so the rise it explains isn't announced. No dose reads any of
  it.
- **Verify:** with saline, give a calculator bolus with carbs, one with carbs then cancelled at the
  confirmation, an extended bolus and a correction, and read the records each writes.

## 50. The missed-meal check's inputs on a t:slim

- **The guess:** Loop's detector, run on faBolus's inputs, finds the meals Loop's would: the insulin model is
  Loop's rapid-acting adult preset (the pump's own curve isn't one Loop's math takes), carb entries use Loop's
  default absorption time (the pump keeps none), a bolus is timed at its completion record, and the profile's
  basal rates are the scheduled basal (as Loop uses its current basal schedule).
- **Where:** `Packages/MealDetection/Sources/MealDetection/MissedMealCheck.swift`.
- **Risk:** advice only: a meal announced that wasn't one, or one missed. It never doses or fills a bolus by
  itself.
- **Verify:** compare its announcements with real meals over a few days of a user's history, carb entry on
  and off.

## 51. What the scripted Mobi does where no record says

- **The guess:** the test pump's Mobi profile fills what no real Mobi is on record doing with stated defaults:
  its fixed code and name suffix; no Device Information model number; LastBolusStatus C's type bits are the
  request's (the one capture shows 9); ChargingStarted and ChargingStopped records have an empty body and
  raise no notice; the request records written on accepting a bolus stay after a cancel during `requesting`
  (the record says only that the pump keeps no completed record and LastBolusStatus names the bolus before);
  a granted permission refuses another for 60 s; bit 19's clearing notice carries the heartbeat bit; a Mobi
  not yet ready for its code doesn't answer J-PAKE round 1. Signatures verify, no other app answers and no
  read draws an op-77 unless a test sets those knobs.
- **Where:** `Packages/PumpSession/Sources/PumpScript/ScriptedPump.swift` (`Profile.mobi` and the Mobi knobs).
- **Risk:** tests only: a Mobi path that passes against the script may meet another answer on a real Mobi. No
  app code reads these values.
- **Verify:** on the Mobi bench, read LastBolusStatus C after a bolus, the history after charging and after a
  cancel during `requesting`, a second BolusPermission a minute after an unused one, and the notices around a
  suspension.

## 52. The Mobi monitor's reads and what their fields mean

- **The guess:** a Mobi answers these reads with these fields, which no faBolus-driven Mobi has done yet.
  CurrentBasalStatus byte 8: bit 0 suspended by the user, bit 1 a temp rate, bit 2 the algorithm; the temp rate's
  percent and end come from TempRateStatus. InsulinStatus byte 2 is the gauge's status (0 normal, 1 plus, 2 low,
  3 empty), and "low" and "empty" come from it. Any nonzero charging byte is charging. The secondary feature
  set's bit 9 turns the CGM status read to form C. PumpStatus (op 110) is read on its notice bit (26), and a
  change in its delivering, basal, bolus, cartridge-installed or ready bits reads the basal status, the bolus
  status and the load state, which faBolus shows from their own reads. The snooze settings (op 116 on a Mobi) are
  read on bit 25 and once a connection; no real Mobi is on record answering them. The basal status is also read
  on a suspend or resume notice, the last bolus (form C) with the status reads and on a bolus notice, and the
  home-screen mirror after the new reading on a CGM notice.
  The home-screen mirror gives the trend, the CGM state and the status icons. The suspended state is the basal
  status's bit 0 first, then the mirror's basal icon (#34's ids), which alone shows Basal-IQ's suspension or a
  zero temp rate; that order is assumed, not confirmed on a Mobi. After a suspend or resume the pump took, or its
  resume notice, faBolus drops the icon until the mirror is read again, so an icon left from before doesn't hold
  a suspension the bit says has ended; that is faBolus's own rule. A new CGM reading keeps no arrow from an older
  one, and the mirror is read after it, whatever brought the reading, so it gets its own arrow at once. On a new
  connection that one read goes with the essential reads, ahead of the 20 s hold.
  A gap, not a guess: only the bit and the icon show delivery stopped. An occlusion, a malfunction or the
  cartridge mode shows as delivering at its rate (its alarm or malfunction shows on its own). faBolus uses
  PumpStatus to refuse a resume (cartridge installed, ready for therapy), not to show delivery stopped: it
  doesn't read "not delivering" from PumpStatus's bit 0 or 5, whose meaning isn't confirmed on a Mobi.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/PumpReadPlan.swift`,
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Reads.swift` (`ReadGroup`, `NoticeReads`),
  `PumpReadings.swift`, `PumpSession+Monitor.swift`.
- **Risk:** display only in this release: a wrong field shows a wrong state (a temp rate's percent, the
  cartridge marked low or not), never a dose. A read a Mobi refuses costs a link drop until the support matrix
  rests it.
- **Verify:** on the Mobi bench, read each with a temp rate running, suspended, a low and an empty cartridge,
  on and off the charger, and with a G7 (the CGM status form); raise each notice and record what follows.

## 53. When a Mobi's bolus should have ended

- **The guess:** a bolus first seen requesting ends 15 s plus its delivery time after that read, and one
  first seen delivering ends its whole delivery time after; delivery takes 28.75 s a unit below 10 U and
  11.2 s a unit from 10 U. The bolus status is read again 30 s after that. The timing is a Mobi's own logs'
  (on record); timing one first seen while delivering from that read is faBolus's, and reads late, never
  early.
- **Where:** `PumpReadPlan.mobi.bolusTiming`, `PumpSession+Monitor.swift` (`planBolusEndReread`).
- **Risk:** a late read leaves a finished bolus shown as running a little longer; the timed reads and the
  read on every reconnect still catch it.
- **Verify:** on the Mobi bench, time a bolus of 2 U and one of 12 U from the first `requesting` reply to the
  status reading no bolus.

## 54. A Mobi's malfunction twins, codes and support number

- **The guess:** a malfunction bit equal to the id of any alarm, alert, reminder or CGM alert showing is that
  notification's twin, and is left out (jwoglom's driver's rule, which matches HighestAAM's id against the other
  notifications'); any other is the pump's own. Its code is HighestAAM's id and fault, shown "id-0xfault", and
  the pairs (0, 0), (3, 0x2026), (18, 0x2077) and (26, 0x2082) are no malfunction. The names are from the table
  jwoglom's driver carries. The support number (1-877-801-6901) is Tandem Diabetes Care's US technical support
  line, written from Tandem's own pages, not from a document in this project.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpReadings.swift` (`PumpAlertLists`),
  `Packages/faBolusCore/Sources/faBolusCore/PumpMalfunctionCopy.swift`.
- **Risk:** a real malfunction that happens to share a showing notification's id would be hidden while that
  notification shows; the notification itself still shows and notifies. A wrong number sends the user to
  the wrong line.
- **Verify:** on the Mobi bench, raise an alarm and a reminder and read the malfunction status beside them; check
  the number against Tandem's support page as it is then, before a Mobi release.

## 55. The Mobi pairing steps

- **The guess:** the manufacturer data's type-and-state byte is the pairing step (0x11 on the charging pad, 0x12
  ready for the code after the button is pressed twice), as real Mobis advertise it in jwoglom's field logs;
  TandemKit decodes it and the session passes it on with each pump found. The words give the steps (on the pad,
  pick it up and press its button twice, the 6-digit code from inside the cartridge area) and say nothing more
  about the button.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/PumpPairingStep.swift`, `PumpWording.swift`
  (`pairingSteps`, `pumpNotFoundHelp`), `ios/faBolus/Views/Pairing/PairingSheet.swift`.
- **Risk:** pairing words only.
- **Verify:** on the Mobi bench, log the manufacturer data on the pad, after the double press and after
  pairing.

## 56. The pump's clock on the dashboard

- **The guess:** TimeSinceReset's current time is the pump's local time in seconds since 2008-01-01, with no
  time zone, so the dashboard shows it as that wall time, and how far it is from the phone's local time.
- **Where:** `Packages/PhoneApp/Sources/PhoneApp/PumpDisplay.swift` (`pumpClock`).
- **Risk:** display only.
- **Verify:** on the Mobi bench, compare the shown time with the time on a history record the pump writes at that
  moment.

## 57. The FDA recall list is a copy

- **The guess:** the bundled list is jwoglom's copy (his file of 2026-12-03) of the device list the FDA
  published with its Class 1 recall of Tandem Mobi pumps, and a serial is the PumpVersion serial the pairing
  trusts. The FDA's list may grow.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/Resources/fda_recalled_devices.tsv`, `RecalledPumps.swift`.
- **Risk:** a pump recalled after the copy isn't warned about; one on the list is warned about and the user may
  go on, by design.
- **Verify:** compare the list with the FDA's page before each Mobi release.

## 58. Settling a Mobi's unknown bolus from its status records

- **The guess:** on a Mobi, an unknown outcome is settled from the pump's status records, as jwoglom's driver
  settles an unanswered bolus: CurrentBolusStatus naming the bolus means it runs; LastBolusStatus C's standard
  half, finished (4) and naming it with the requested amount, gives what went in; with no bolus running
  (CurrentBolusStatus status 0 exactly: any other, on record or not, may be a bolus going on) and a finished
  record dated no later than this bolus's acceptance whose bolus ID comes before this one on the 16-bit counter
  (wrapping), it never started.
  That needs the pump to assign bolus IDs in order at each permission, to write LastBolusStatus C for every
  standard bolus that delivered anything (stopped ones too), and to keep no record only for one cancelled while
  `requesting`, which nothing delivered (on record: jwoglom 870b5bda). Not applied past a history-log restart
  (a pump reset may restart the counter), nor to an extended bolus, which settles only once both halves name
  it finished; history never settles one, as it holds a record per part. The in-app clear is refused while
  CurrentBolusStatus or ExtendedBolusStatus names the bolus.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+History.swift` (`settleFromPumpRecords`,
  `pumpRecordsVerdict`, `precedes`), `RemoteBolusLedger.markNeverStarted`.
- **Risk:** **dose path.** A bolus that delivered but left the record naming an earlier one would be settled as
  never started, freeing a new bolus while insulin went in.
- **Verify:** BENCH-MOBI C7: an unknown outcome made on purpose (link cut before InitiateBolus's reply, the
  pump acted and didn't), with the reads on reconnect recorded; a Control-IQ automatic bolus in between.

## 59. How a Mobi runs an extended bolus

- **The guess:** faBolus's extended InitiateBolus matches the two captured ones byte for byte (no carbs); with
  carbs, the food and correction volumes split the whole dose (now and later) and the type bits add food and
  correction, which no capture shows. While it runs, ExtendedBolusStatus (op 46/47, the form pumpX2 calls V1)
  reports it with any non-zero status and its bolus ID; when it ends, LastBolusStatus C's extended half (laid out
  as pumpX2 parses it) reads finished (4) with what went in, and the standard half the now part. "Running" is
  believed only until the bolus's acceptance plus its duration plus the longest a bolus is followed (30 minutes)
  for settling; a cancel goes to whatever it names, and the in-app clear stays refused while it names the bolus.
  The scripted Mobi starts the later part when the now part's time is up, delivers it evenly, and stops both
  parts on a cancel naming the bolus.
- **Where:** `Packages/PumpSession/Sources/PumpSession/BolusCommands.swift`, `PumpSession+Delivery.swift`
  (`followLaterPart`, `extendedRunning`, `lastExtendedBolusDelivered`),
  `Packages/PumpSession/Sources/PumpScript/ScriptedPump.swift` (`ExtendedPart`).
- **Risk:** **dose path.** A status that reads as not running while the later part goes on settles the bolus
  early (as stopped, or unknown when the record doesn't name it yet), freeing a new bolus; an extended status
  read the pump doesn't answer draws op-77 and can drop the link.
- **Verify:** BENCH-MOBI C6: the cargo sent, CurrentBolusStatus and ExtendedBolusStatus during both parts,
  LastBolusStatus C after, and a cancel in each part.

## 60. The extended bolus's longest duration with Control-IQ

- **The guess:** a Mobi is assumed to take 8 hours with Control-IQ off or at its later version and 2 hours at its
  first version; neither is confirmed on a Mobi. The version shows in a feature bit faBolus can't name yet, so
  faBolus allows 8 hours only with Control-IQ read as off, and 2 hours with it on or not read.
- **Where:** `Packages/faBolusCore/Sources/faBolusCore/ExtendedBolus.swift` (`longestDuration`).
- **Risk:** a Mobi user with the later Control-IQ is offered less than the pump is expected to take; never more.
- **Verify:** find the feature bit, or check on the bench with Control-IQ on.

## 61. A Mobi takes the acknowledgement of every kind of notification

- **The guess:** dismissing a Mobi's reminder, alert, alarm or CGM alert in faBolus, on the phone or the watch,
  sends DismissNotification (op 184) with its kind (0 to 3) and id and the last byte 0, and the pump clears it.
  On record for reminders and alerts only (captures, status 0, and a third-party iOS app's field reports); that
  alarms and CGM alerts take it too is assumed, not confirmed on a Mobi. After the pump's status 0, faBolus reads
  that kind again at once and calls the alert cleared only if the read no longer lists it; still listed is "not
  cleared", nothing is recorded against the pump, and the user may dismiss it again. A malfunction gets its own
  acknowledgement (guess 63).
- **Where:** `PumpCapabilities.acknowledgesAlertsOnDismiss` in
  `Packages/faBolusCore/Sources/faBolusCore/PumpModel.swift`; `refreshRemoteClear` and `acknowledgementCheck`
  in `Packages/PumpSession/Sources/PumpSession/PumpSession+Alerts.swift`; `dismiss` in
  `Packages/WatchLink/Sources/RemoteHost/RemoteHost.swift`.
- **Risk:** a Mobi that refuses an alarm's or a CGM alert's acknowledgement may answer op-77 and drop the link,
  as P3 did for op 184; the alert then stays listed and faBolus says it wasn't cleared. Dismissing still stops
  faBolus's repeat and alarm, as the user has seen it. A malfunction the pump keeps alarming for can't be
  silenced from faBolus.
- **Verify:** Mobi bench D1 (an alarm, from the phone and the watch), D3 (a CGM alert) and D4 (whether each
  clear raises its bit).

## 62. UserInteraction and Auto-Off on a Mobi

- **The guess:** a Mobi takes UserInteraction, which resets its Auto-Off timer. faBolus sends it each time the
  app comes to the foreground with the pump connected (not again on a reconnect while it stays there), and after
  a success acknowledges an Auto-Off alert that is showing (alert 5, `AUTO_OFF_ALERT` in pumpX2's table, taken to
  be the Mobi's too). A deliberate action on the watch (opening the app, a tap, a swipe or a button press,
  reported with its next poll) sends one too, at most once a minute, and never acknowledges Auto-Off: the watch
  clears that alert only when the user dismisses it there. UserInteraction is on no Mobi record;
  it goes as an untested write.
- **Where:** `foregroundInteraction`, `remoteUserInteraction` and `sendUserInteraction` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession+Reads.swift`; `Link.userActed` and `FaDelegate` in
  faBolusGarmin.
- **Risk:** a Mobi that ignores it runs its Auto-Off timer down while the user is plainly using faBolus, and
  alarms or stops insulin (the bedtime check, guess 46, still warns at bedtime). One that refuses it may answer
  op-77; faBolus then stops sending it to that pump's class until retested.
- **Verify:** Mobi bench D5: Auto-Off at 5 hours, the alert cleared by bringing faBolus forward, the timer
  restarted by opening the watch app at 4 h 30, and no UserInteraction from a watch left open and idle.

## 63. A Mobi takes the acknowledgement of a malfunction

- **The guess:** closing a Mobi's malfunction screen sends DismissNotification with kind 4 (malfunction), the
  malfunction's bit as its id and the last byte 0 (`DismissNotificationRequest(acknowledging:)`, TandemKit
  0.20.0), and the pump clears the malfunction's bit in its unacknowledged mask (ActiveAamBits read for kind 4,
  its first eight bytes). The id comes from a HighestAAM read made just before, and nothing is sent unless
  HighestAAM's byte 8 says malfunction and its id is the malfunction on the screen. The screen closes whatever
  the pump answers; the Alerts tab shows how it went and offers the acknowledgement again until the pump's read
  no longer has the bit. The screen isn't shown again meanwhile, so a pump that never takes it can't hold the app
  behind a screen. faBolus remembers neither a closed screen nor an acknowledgement across launches, so after a
  relaunch the screen comes up again while the pump reports the malfunction, and closing it sends the
  acknowledgement again. No real Mobi is on record taking it.
- **Where:** `acknowledgeMalfunction` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Alerts.swift`;
  `closeMalfunctionScreen` and `acknowledgeMalfunction` in
  `Packages/PhoneApp/Sources/PhoneApp/AppModel+Mobi.swift`.
- **Risk:** a Mobi that refuses it keeps the malfunction unacknowledged and, presumably, keeps alarming; faBolus
  says so in the Alerts tab. One that answers op-77 may drop the link, after which it reconnects.
- **Verify:** Mobi bench D2, only if a malfunction can be raised safely; otherwise left open.

## 64. Find My Pump on a Mobi

- **The guess:** PlaySound (op 244, no cargo, signed) makes a Mobi beep and vibrate, and its one-byte reply is 0
  when it does. faBolus shows the button on every Mobi, locks it for 10 s once the pump answers 0, and shows an
  error, with no lock, on anything else. The one capture of it is tied to a Mobi only by its time stamp, so
  TandemKit sends it as an untested write, after the link has held for 20 s. An untested write waits while a
  bolus is followed, an extended bolus's later part included, so faBolus doesn't send it then and shows the
  error. faBolus checks again when the press's turn comes, and drops one that has waited 30 s, so the pump never
  beeps long after the press.
- **Where:** `findMyPump` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Management.swift` and
  `Packages/PhoneApp/Sources/PhoneApp/AppModel+Mobi.swift`; `PumpSettingsView`.
- **Risk:** a Mobi that refuses it answers op-77 and may drop the link; the button shows the error.
- **Verify:** Mobi bench: press it, hear the pump, and press again within 10 s (locked).

## 65. Unpairing a Mobi with DisconnectPump

- **The guess:** DisconnectPump (op 190, signed, no cargo) makes a Mobi forget the phone (a capture shows it
  answered with status 0). faBolus asks twice, waits up to 10 s for the answer and forgets the pump whatever it
  is, or if none comes. Pairing again needs the pump on its charging pad. faBolus doesn't unpair a Mobi while a
  bolus is being prepared, goes or is in flight, an extended bolus's later part included, or while one's outcome
  is unknown and unsettled: only the app can stop it, and only the pump's own records, read from it, can settle
  it. No bolus may start from that check until the pump is forgotten. Another pump isn't paired in its place then
  either (the same pump with a new code is). A Mobi that can't be reached, dead or lost, may be unpaired or
  replaced after a warning: it can't stop or settle the bolus either, and the ledger keeps the bolus blocking new
  ones.
- **Pairing another pump in its place** unpairs the Mobi the same way first. The pairing scan has closed its
  link, so a Mobi heard from in the last 5 minutes is reconnected for up to 35 s (the time allowed for a
  connection and its authentication) and told only once that connection has read CurrentBolusStatus (and, where
  it applies, ExtendedBolusStatus) naming no bolus: until then nothing tells faBolus of a bolus started on the
  pump or from another app. A bolus either read finds, an extended bolus's later part included, refuses the
  replace. A Mobi out of reach, not back in time or not read is forgotten with nothing sent, then the new pump is
  paired, so a new pump that then fails to pair leaves none, which the replace question says.
- **Where:** `unpair` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Management.swift`;
  `reconnectToPairedPump` in `Packages/PumpSession/Sources/PumpSession/PumpSession.swift`;
  `forgetPump`, `pair` and `leaveForAnotherPump` in `Packages/PhoneApp/Sources/PhoneApp/AppModel+Actions.swift`.
- **Risk:** a Mobi that didn't take it still holds the pairing, and may refuse another phone's or the next
  pairing until it is unpaired some other way.
- **Verify:** Mobi bench: unpair, then pair again from the charging pad.

## 66. A Mobi runs a bolus all now during an extended bolus's later part

- **The guess:** while ExtendedBolusStatus names an extended bolus's later part, a Mobi is assumed to grant
  BolusPermission and take an InitiateBolus all now with a new bolus ID; no record shows a pump doing it.
  CurrentBolusStatus then names the new bolus and ExtendedBolusStatus goes on naming the extended one.
  LastBolusStatus C's standard half names the extended bolus's now part, finished, as soon as that part ends
  (faBolus reads its amount then, and lets a bolus start alongside only once it has), and the new bolus takes
  that half's place when it ends, while the extended half keeps the extended bolus. The pump's IOB counts what
  the later part delivers as it goes, so the IOB check after permission allows for that rise since each reading.
  faBolus adds nothing for the later part to the calculator's IOB. The scripted Mobi runs both this way.
- **Where:** `RemoteBolusLedger.markLaterPart` and `block(for:)` in
  `Packages/faBolusCore/Sources/faBolusCore/RemoteBolusLedger.swift`; `recordLaterPart`, `iobSizedFrom` and
  `lastExtendedBolusDelivered` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Delivery.swift`;
  `pumpRecordsVerdict` in `PumpSession+History.swift`; `ScriptedPump.swift`.
- **Risk:** **dose path.** A pump that refuses the permission or the bolus delivers nothing, and faBolus says
  so. One that doesn't write the standard half when the now part ends leaves no bolus allowed alongside (fails
  closed). One whose IOB leaves out the later part makes the IOB check looser by what the later part delivers
  between a reading and the check, at most its rate times the reading's age. One that keeps the now part's record
  after a bolus all now ends would read, on a reconnect, as that bolus never having started; so a standard half
  naming an extended bolus whose later part ran never settles a bolus as never started (`pumpRecordsVerdict`), and
  history or the in-app review settles it instead.
- **Verify:** BENCH-MOBI C6 step 3: the reads during both boluses (CurrentBolusStatus, ExtendedBolusStatus,
  LastBolusStatus C at the now part's end and after each bolus), IOB during the later part, and both outcomes.

## 67. Cancelling one of two running boluses by its ID

- **The guess:** with a bolus all now running during an extended bolus's later part, CancelBolus naming the
  extended bolus stops only its later part, and naming the bolus all now stops only that one. faBolus gives each
  its own Cancel. Nothing on record shows a Mobi cancelling one of two, and it may refuse to, possibly with a
  status of its own for that. faBolus then shows the cancel as not done and keeps the button.
- **Where:** `runCancel` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Delivery.swift`;
  `AppModel.cancellableBoluses` and `cancelBolus(bolusId:)`; the dashboard's cancel buttons.
- **Risk:** **dose path (cancel).** A pump that refuses the extended bolus's cancel while the other runs leaves
  the later part running until the bolus all now ends; one that stops both on either cancel stops more than
  asked, which delivers less, not more.
- **Verify:** BENCH-MOBI C6 step 3: cancel the extended bolus while the bolus all now runs, and in another run
  the bolus all now; record each reply's status and what each part delivered.

## 68. When an extended bolus's later part ends, as the watch shows it

- **The guess:** a Mobi runs an extended bolus's later part from when the bolus starts, for its duration, beside
  the now part, so it ends at the start plus the duration. The watch shows the time left from that, and the phone
  sends as the start the pump's bolus status for the now part, or, once only the later part runs, when the ledger
  saw the bolus delivering. Display only: no dose, cancel or settling decision reads it.
- **Where:** `StatusComposer.extendedBolus` in `Packages/WatchLink/Sources/RemoteHost/StatusComposer.swift`;
  `BolusFlow.extendedLeft` in faBolusGarmin.
- **Risk:** a pump that starts the later part when the now part ends shows the bolus ending earlier than it does;
  the watch keeps its Cancel all the same, as long as the status names the bolus going.
- **Verify:** Mobi bench C6, with guess 59: note ExtendedBolusStatus's start and the last-bolus record's times for
  an extended bolus, and compare them with the watch's time left.

## 69. A Mobi's clock follows the phone's

- **The guess:** ChangeTimeDate (op 214, signed) with the phone's local time in seconds since 2008-01-01 (UTC
  plus the phone's zone offset) sets a Mobi's clock, and its one-byte reply is 0 when it does (a capture: status
  0, the reply's trailer time the new clock). faBolus does it on its own whenever the pump's clock is a minute or
  more off the phone's local time, time zone and daylight-saving changes included (by design: a Mobi observes no
  daylight saving). It waits while a bolus goes or is being prepared, an extended bolus's later part included,
  and while the ledger blocks a bolus (one in flight, or an unknown outcome not cleared in the app); it syncs the
  pump's log first and goes only if that sync finished, so no record from before the change is dated by the clock
  after it; it reads the clock again just before and just after, and announces and logs what moved. A write whose
  outcome is unknown makes the session read the clock before anything signed. The phone's read-only switch stops
  it. The 1-minute threshold is faBolus's own.
- **Where:** `followPhoneTime` and `clockTick` in `Packages/PumpSession/Sources/PumpSession/PumpSession+Clock.swift`;
  `runQueue` in `PumpSession.swift`; `PumpClockChange` in `Packages/faBolusCore/Sources/faBolusCore/PumpManagement.swift`.
- **Risk:** a Mobi that refuses it answers op-77 or status 1, and faBolus tries again after 5 minutes. One that
  takes it while TandemKit's link doesn't follow would make signed replies read as stale until the clock is read
  again. A record the pump wrote just before the change and that a sync didn't fetch would be dated by the new
  clock. Trio's beta saw a daylight-saving fall-back misdate a temp rate and a clock write after shelf mode
  inflate IOB; faBolus places pump times by a measured clock offset, not by reading them as the phone's time.
- **Verify:** Mobi bench: the clock an hour off, set on connecting; a time zone change on the phone, followed;
  history and IOB read before and after, with no record moved.

## 70. A Mobi's Dexcom sensor managed from the phone

- **The guess:** a Mobi takes SetG6TransmitterId (op 176, the 6-character ID and 10 zero bytes),
  StartDexcomG6SensorSession (op 178, the 4-digit sensor code as a 16-bit number, 0 for none),
  StopDexcomCGMSensorSession (op 180, no cargo) and the G7 pairing code (op 252, the code as a 16-bit number and
  6 zero bytes), each answering 0 when it does. Captures show each taken with status 0 (G6 start with code 9311).
  faBolus checks what is typed by rules assumed to be the pump's: the transmitter ID 6 characters, starting with
  8, with no I, O, V or Z, entered twice; the sensor code 4 digits or none; the G7 code 4 digits, entered twice,
  not one of 240 refused codes. A G7 pairing counts only when the reply's status is 0 and its second byte (the
  pairing status) is 0. The G7 request's bytes are pumpX2's and the captures'. Starting a sensor follows the type
  the pump reports; the type itself is set separately (section 84). A G6's Start is offered only with a
  transmitter set, judged from the CGM hardware string the pump reports, itself taken to be the transmitter ID
  (unverified). A G7's grace period runs within the session, so there the old sensor is stopped before a new one
  is paired. The transmitter ID can't be changed while the pump reports a session running, and Stop Sensor is
  offered only then. A G6 start and a G7 pairing are offered only with no session running either, and faBolus
  asks the pump right before each of them and the transmitter ID, sending nothing unless it answers that none
  runs, a pending start counting as running, a pending stop as stopped and an unknown state as not known: what a
  Mobi does with any of the three during a session is unknown. The app's offers follow the same reading: during a
  pending start it offers Stop and not Start, so a start left pending can be stopped and tried again. None of the
  four goes while a bolus is being prepared or goes, checked again when its turn comes. One whose answer doesn't
  come is shown as not known yet, never as a failure, and nothing more is offered until the pump's sensor status
  has been read again. The 240 refused G7 codes are computed by faBolus: the codes of 0, 6, 8 and 9 that read as
  another code upside down. Whether a pump refuses exactly this set isn't known: it hasn't been checked against
  one.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+CGM.swift`;
  `Packages/faBolusCore/Sources/faBolusCore/DexcomSensorEntry.swift`; `PumpDexcomSection`.
- **Risk:** a Mobi that refuses one answers status 1 or op-77, and faBolus says it didn't take. A G7 code sent
  with a leading zero goes as the number.
- **Verify:** Mobi bench with a G6 and a G7: set the transmitter ID, start with and without a code, pair a G7
  with a right and a wrong code, stop a session. Whether a stop or start changes Control-IQ's mode is not traced.

## 71. Stopping and resuming insulin and loading a cartridge on a Mobi

- **The guess:** a Mobi takes SuspendPumping (op 156) and ResumePumping (op 154), and the cartridge procedure by
  TandemKit's EnterChangeCartridgeMode (op 144), ExitChangeCartridgeMode (146), EnterFillTubingMode (148),
  ExitFillTubingMode (150) and FillCannula (152, 100 to 1000 mU), each answering 0 when it does. A real Mobi's
  history logs show suspend, resume and the cartridge, tubing and cannula sequence under a third-party iOS app,
  and captures show each answered with status 0. faBolus follows the pump's control-stream messages: 225 state 2
  (ready for the old cartridge to come out), 227's percent (100: the new one detected), 229 (the pump button
  held, 1, or let go, 0), 231 state 2 (cannula filled); a stream message whose signature doesn't verify is
  ignored. faBolus refuses a resume itself only for PumpStatus bits 14 (cartridge in) and 15 (ready for therapy),
  and sends no cartridge step while bit 0 (delivering therapy) is set. A tubing fill isn't sent between the old
  cartridge coming out and the new one going in, and is otherwise the pump's to refuse: on 2026-12-25 a real Mobi
  took ops 144 and 146 and logged the cartridge inserted, and faBolus's check for bit 4 (change completed) then most
  likely held the fill back (it was never sent; the bits themselves weren't recorded). A cannula fill needs bit 4, or
  14 and 15. A step held back is in a debug build's control message log with the bits. After a refusal faBolus reads
  AlarmStatus and names a very low battery (bits 12 and 33), a temperature (10, 11 and 15), a stuck button (22) or a
  wrong date (14) as what the pump also reports, never as the pump's own reason. Other reasons to refuse (no profile, battery, temperature, a stuck button, an invalid date) would
  need alarm bits whose numbering faBolus can't confirm, so the pump's own refusal stands for them. A change
  reads LoadStatus first and, with a tubing fill under way (byte 1 = 2), sends PrimeTubingSuspend (op 238, empty
  cargo) unless the fill is already paused (byte 2 = 4), then SuspendPumping, then the change. No capture shows a
  Mobi answering op 238: TandemKit allows it as an untested write, so it waits for the link to hold. The fill's
  two pump alerts get modals: one for alert 49 (the prime-limit pause) and one for alert 14 (an incomplete tubing
  fill), each acknowledged by its OK as an ordinary alert dismissal (kind 1, the alert's id); faBolus times no
  incomplete step itself. Nothing records these writes beyond the pump's own history: faBolus's durable ledger is
  for boluses. A procedure left part way (a cancel, a drop, a relaunch) carries on from where LoadStatus says the
  pump is, by a mapping that is assumed and not confirmed on a Mobi: load state 0 (change cartridge) at swapping
  the cartridge, 1 (load cartridge) at attaching the tubing, 2 (prime tubing) at the fill's button, or "is
  insulin dripping?" when the fill status is 0 (stopped); any other state starts from the beginning. That the
  pump reports none of 0 to 2 when no procedure is under way is assumed with that mapping, not taken from a
  capture. A cancel sends no exit (whether the pump expects one isn't known): faBolus says the pump stays where
  it is. A step whose answer doesn't come is never offered again: the pump's stream messages or its LoadStatus
  say where it is, and a cannula fill, which neither tells apart, is only finished.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Therapy.swift`; `PumpTherapy.swift` in
  faBolusCore; `LoadCartridgeView` and `InsulinSection`.
- **Risk:** a Mobi that refuses a step answers status 1 or op-77, and faBolus says the step didn't take. Stream
  messages that never come leave the step waiting; the user can cancel it. What a suspend does to a running bolus
  or temp rate is the pump's, and isn't confirmed: faBolus sends the stop during an extended bolus's later part
  too, and the scripted pump guesses that it ends every bolus running, which faBolus then settles with what it
  delivered. A cartridge step waits for therapy to stop, so none goes while a later part runs. The stop takes its
  turn like the user's other writes: while a bolus's own steps hold the link, it goes once they are answered (a
  cancel goes first).
- **Verify:** Mobi bench (saline): stop and resume; change a cartridge, fill the tubing and a 0.3 U cannula,
  watching each stream message; a resume with no cartridge; a cartridge change while a tubing fill is under way
  (op 238 and its reply); hold the button until the prime-limit pause and acknowledge it; LoadStatus with no
  procedure under way, and after leaving each step part way.

## 72. A temp rate set and stopped on a Mobi from the phone

- **The guess:** a Mobi takes SetTempRate (op 164: duration in milliseconds, u32, then the percent, u16) and
  StopTempRate (op 166, empty) from faBolus. A real Mobi's history logs show 14 of each under a third-party iOS
  app (Control-IQ off), and captures show each answered with status 0, in the same bytes. SetTempRate's reply
  byte 3 is read as 0 set, 1 a value out of range, 2 the pump can't now, 3 one already running; those meanings
  are assumed: no reply on record has a value other than 0. faBolus counts a temp rate as started only on status
  0 and result 0, takes only codes 1 to 3 as refusals (status 0 with no byte 3, or another code, is unconfirmed),
  and after every write reads CurrentBasalStatus, then TempRateStatus when its flags show a temp rate.
- **Control-IQ on:** pumpX2 and TandemKit say the pump wants Control-IQ off for a temp rate. That a Mobi takes
  one with it on is assumed, not confirmed on hardware: faBolus sends it and shows the pump's refusal if it comes
  (most likely as result 2).
- **The screen's limits:** 0–250 % in steps of 1, 15 minutes to 72 hours, never 100 %, and every covered stretch
  of the active profile kept between 0.1 U/hr and the basal limit. The 0.1 U/hr floor and the 100 % refusal are
  kept by design; whether the pump itself takes less than 0.1 U/hr isn't known.
- **Over the basal limit:** what a Mobi does with a temp rate that would pass its basal limit (refuse it, most
  likely as result 1, or deliver it capped) isn't known. faBolus never sends one: Start stays closed until a
  basal limit read within the settings window is in, and the percent is kept under it.
- **During a bolus:** faBolus sends neither write while a bolus goes or is followed (an extended bolus's later
  part included), since an untested write would wait behind it for hours. One already waiting for its turn when
  a bolus begins is answered as not sent, and the read-back after a write waits for its turn no longer than a
  management write does. The pump's clock is read before each signed write, and that read is held to the same two
  rules: a write it held up too long isn't sent.
- **During a profile write:** no temp rate starts, as its percent was checked against the profile from before. One
  running can be ended: that checks nothing against the profile.
- **A short basal reply:** CurrentBasalStatus without its flags says nothing about a temp rate, so faBolus dates the
  state by the last flags read. Whether a Mobi ever sends one isn't known.
- **The percent not read:** when fresh flags show a temp rate but TempRateStatus hasn't answered since, faBolus
  shows the last percent marked as old, keeps Start closed and still offers End. A StopTempRate sent when none
  runs is guessed to be refused or to do nothing.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+TempBasal.swift`; `TempBasal.swift` in
  faBolusCore; `AppModel+TempBasal.swift`; `TempBasalView` and `ActionsView`.
- **Risk:** a refusal or op-77 shows as not started, and the basal read shows what runs. An unanswered write
  shows as unconfirmed until the read says what the pump did. A pump that refuses a temp rate while suspended or
  during a bolus answers for itself (faBolus closes the entry while insulin is stopped).
- **Verify:** Mobi bench (saline): a temp rate with Control-IQ off and on; one while another runs; one that
  would pass the basal limit; a stop; the reply's byte 3 and its length in each case.

## 73. Exercise, Sleep and sleep schedules set on a Mobi from the phone

- **The guess:** a Mobi takes SetModes (op 204, one byte: 1 sleep on, 2 sleep off, 3 exercise on, 4 exercise off)
  and SetSleepSchedule (op 206, 8 bytes: slot, on, days with Monday at bit 0, start and end as u16 minutes after
  midnight, then the changed fields: 1 always, 2 on, 4 days, 8 start, 16 end) from faBolus. Captures show a real
  Mobi answering each with status 0, in the same bytes. Both replies carry only a status; faBolus counts a write
  as done only on status 0, then reads Control-IQ (and, after a schedule, the schedules) at once, and says what
  that read shows.
- **One activity ending the other:** starting Sleep is assumed to end Exercise, and the other way round, with one
  command sent. No record shows the pump doing so. faBolus words the result from the pump's next ControlIQInfo
  read, which reports one activity, so it shows whatever the pump did.
- **The change mask:** faBolus marks only the fields that differ from the slot last read. What the pump does with
  a field whose bit is clear, and what bit 0 means to it, isn't known. Turning a slot off sends its days and
  times as they were, marked unchanged.
- **The screen's limits:** slots 0 and 1 only (the pump reports four), start and end never the same minute (even
  when turning a slot off), a day picked when on, and no overlap with the other slot while both are on. The
  overlap test is one night's stretch containing the other's start, ends included, and faBolus also carries a
  Sunday night into Monday: a Sunday night running past midnight is refused beside a Monday schedule it would
  meet. That carry is by design and is listed with the Mobi's limits in ARCHITECTURE.md; whether the pump itself
  runs a Sunday night into Monday this way isn't known. A slot the pump reports at midnight to midnight is taken
  as never set: faBolus shows those times, offers none of its own, and keeps Save closed until the user has
  picked a start and an end.
- **Enable rules:** the switches need Control-IQ on, a CGM session active (one starting doesn't count) and no
  malfunction; the schedules need Control-IQ on and no malfunction. Whether the pump refuses either outside those
  isn't known. faBolus judges them on Control-IQ and the CGM session read within their window, and adds that
  neither write goes while a bolus is going, followed or being prepared, one at a time with its read-back, and
  none until a read after the last one has come in.
- **What the pump does around them, on no record:** whether editing or turning off a schedule while its Sleep
  runs ends that Sleep at once, or only at the schedule's end; whether a Sleep turned off by hand inside a
  scheduled night is started again by the schedule; and whether SetModes is taken or refused while insulin is
  stopped (faBolus doesn't close the switches then). A schedule save returns before the Control-IQ read it
  queues, so the switches show the activity from before until that read comes in.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+ControlIQActivities.swift`;
  `ControlIQActivities.swift` in faBolusCore; `AppModel+ControlIQActivities.swift`; `ActionsView`,
  `SleepSchedulesView` and `PumpSettingsReadOnlyView`.
- **Risk:** a refusal or op-77 shows as not done, and the read after shows what the pump runs. An unanswered
  write shows as unconfirmed with the read's report. A schedule the pump keeps differently from what was asked is
  said so, and the screen shows the pump's. When the read after a write is lost, the same read is queued again
  and the next write waits for it; until it comes in, the screen shows the pump's last report.
- **Verify:** Mobi bench: Sleep started while Exercise runs, and Exercise while Sleep runs, with ControlIQInfo
  read after each; a stop of an activity that isn't on; a schedule save with only one bit set and the schedule
  read back; a schedule turned off; a Sunday night schedule beside a Monday one; a schedule edited, then turned
  off, while its Sleep runs, with ControlIQInfo read after each; Sleep turned off by hand inside a scheduled
  night, and ControlIQInfo read over the next minutes; Exercise and Sleep started with insulin stopped.

## 74. Exercise and Sleep following an iPhone Focus on a Mobi

- **The guess:** the writes are section 73's SetModes, sent with no tap: the faBolus Focus filter's "Control-IQ
  Sleep" or "Control-IQ Exercise" switch asks for one while its Focus is on, and only once the user has turned on
  Focus and Shortcuts in faBolus's Actions (off by default; turning it off forgets what waits and leaves whatever
  runs). No record shows a Mobi taking SetModes this way, and none shows how the pump treats a Focus-started
  activity beside its own sleep schedule. faBolus sends only what the Actions switch would send, after the same
  checks (connected, Control-IQ on, a CGM session active, no malfunction, the phone not read-only).
- **A schedule ending it:** whether the pump ends a Sleep faBolus started when one of its sleep schedules reaches its
  end time isn't known. The started entry says it may when a schedule is on. If the pump reports Sleep off after that,
  faBolus counts it as ended elsewhere: it doesn't start it again, and doesn't send a stop when the Focus ends. A
  Focus ending while one of the pump's schedules runs, by the pump's own clock read recently, sends no stop either:
  the Sleep is left to the schedule and logged so. Whether the pump would start Sleep again for the rest of that night
  after a stop isn't known. Without a recent read of the pump's clock, the stop goes.
- **One activity ending the other:** a Focus asking for both is refused: nothing is sent, and a notice and a logbook
  entry say why. Moving from a Focus that started Exercise to one that asks for Sleep stops Exercise first, then
  starts Sleep, so whether starting one ends the other (section 73) doesn't matter here. A Focus asking for one while
  the other runs and isn't faBolus's (started by hand, or Sleep from a schedule) sends nothing and says so, rather
  than ending the user's with no tap.
- **Which Focus is on:** iOS runs the filter in the app's process as the Focus turns on and off, with no promise of
  order or timing, and a suspended process may miss a run. A start goes only within 5 minutes of iOS last saying which
  Focus is on: a process that starts in the background reads the filter back before sending a start saved by an
  earlier one, and a start that waited longer for the pump reads it again first. If iOS doesn't answer, the start
  waits until it does (asked again at most once a minute), or until the filter runs again, and the user is told once:
  a start waits, or what faBolus started may run on past a Focus that ended unseen. What
  `SetFocusFilterIntent.current` returns with no Focus on, or in a launch with no view, isn't recorded. A start still
  waiting when the Focus ends is dropped and said so; a stop waits for the pump like a start, and a notice says so if
  it still waits 15 minutes after the Focus ended (faBolus's own figure). A notice the OS holds for that time covers a
  suspended faBolus; a running faBolus posts its own under the same identifier a minute before (faBolus's own figure),
  and one that looks only after that time writes the logbook alone. That iOS shows the held notice on time with no
  process running, and that a request replacing one still pending alerts once, not beside it or twice, is iOS's
  documented behaviour, not tried on a device; that a minute is enough for faBolus's to reach iOS first is a guess.
- **Settled by the pump's report:** a write is counted only when a ControlIQInfo read after its answer shows the
  activity. A write the pump didn't answer, or took while the next read disagrees, is sent once more after a read says
  it didn't take, then given up and said so; a later read showing a given-up start on makes it faBolus's after all. A
  write asks again whether it is still wanted just before it goes, so a start waiting its turn when the Focus ends
  isn't sent; one already sent is stopped if it took. A bolus holds a write back, and so does the last change until
  a read settles it. Unpairing, or pairing another pump, forgets what faBolus started; pairing the same pump again
  doesn't. A write still out as Focus and Shortcuts is turned off is logged with how it ended, and nothing follows
  it. A write is asked last whether it is still wanted when its turn in the session's queue comes, so a start whose
  Focus ends while it waits there isn't sent. One already on its way when the Focus ends can still go, and is then
  stopped.
- **Where:** `ControlIQFocus.swift` in faBolusCore; `AppModel+ControlIQFocus.swift` and `NightFocus.swift` in
  PhoneApp; `NightFocusFilter` in the app target; `PumpSession.logFocusActivity`; the alerts' `controlIQFocus` notice.
- **Risk:** a Sleep or Exercise the user didn't expect, from a Focus they set up: every start and stop is a logbook
  entry, anything that didn't go as asked is a notice too (on by default, and it can be turned off), the Actions tab
  says what faBolus started or waits to send, and the user can stop it there or turn off Focus and Shortcuts or the
  filter's switch. A stop that can't be sent leaves the activity running until the user stops it.
- **Verify:** Mobi bench: a Focus starting Sleep and ending it; a Focus starting Sleep while a sleep schedule runs and
  past the schedule's end; a Focus ending inside a scheduled night, with ControlIQInfo read over the next minutes and again past the
  schedule's end (whether the pump ends, at that end, a Sleep that SetModes started; faBolus no longer stops it and
  posts a notice instead); a
  Focus ending while the pump is out of range, then the pump coming back; Exercise from one Focus, then Sleep from
  another; a Sleep Focus while Exercise started by hand runs. iPhone: what `SetFocusFilterIntent.current` returns with
  no Focus on, and in a Bluetooth relaunch with no view.

## 75. Exercise and Sleep from a Shortcut on a Mobi

- **The guess:** the writes are section 73's SetModes, sent by a Shortcuts action (Start or Stop Control-IQ
  Activity) with no tap: from Siri, or an iOS personal automation such as an Apple Watch workout starting and
  ending. No record shows a Mobi taking SetModes this way. faBolus sends only what the Actions switch would send,
  after the same checks (connected, Control-IQ on, a CGM session active, no malfunction, the phone not
  read-only), once, and keeps nothing to send later.
- **Already on:** a run reads Control-IQ just before it would write, and an activity that read shows as asked gets
  no write, so whether a Mobi takes "Sleep on" while Sleep runs, or "Sleep off" while it doesn't, never comes up
  from a Shortcut. With no answer to that read nothing is sent. The Actions switch can't send either.
- **A locked iPhone:** the actions run while the iPhone is locked (`.alwaysAllowed`), so a workout automation in a
  pocket isn't held for an unlock and run late. That iOS then runs a personal automation's faBolus action at once in
  the background, with faBolus's files and its Bluetooth link usable before the first unlock after a restart or
  only after it, isn't checked. Neither action has a Siri phrase. By design a run counts as the phone's own, as a
  tap does: making the phone read-only stops it, and making remotes read-only doesn't.
- **A Focus, a schedule and a Shortcut together:** a Shortcut's start is the user's own, as a tap is: a Focus
  ending later doesn't stop it. A Shortcut's stop ends what a Focus started, and the Focus doesn't start it again:
  a write that may have reached the pump drops what the Focus still meant to do with that activity, retries
  included, until the Focus's next edge.
  Whichever acts last is what the pump runs, and each is in the logbook; a failure's notice shares one identifier
  per activity with a Focus's, so the notice showing is the last failure. A Shortcut run while a Focus's write is out goes through the session's queue
  behind it; the order the pump applies them in isn't checked.
- **How late a write can go:** nothing is sent once a minute has passed since the run began, or once the run was
  cancelled, asked last when the write's turn in the session's queue comes, whatever it waited behind.
- **Whose activity it is:** the dashboard and the Live Activity mark what a Shortcut started until a read shows
  another activity. After an hour with no read of Control-IQ (faBolus's own figure) one still on may be another, a
  schedule's say, so it is marked as one faBolus didn't start.
- **Waiting for the pump:** a run that launched faBolus waits up to 20 seconds for the pump, and one while the link is
  reconnecting waits as long; a pump out of reach is not waited for. Once connected the run asks for the reads it
  needs (the notifications, the CGM session, Control-IQ) one after another, ahead of the timed ones, which wait for
  the connection to hold (20 s on a Mobi). That a Mobi takes them this soon after connecting isn't checked. The first
  Exercise or Sleep a pump is ever sent still waits for the hold. Whether 20 seconds is long enough for a background
  launch to connect to a Mobi isn't measured; iOS gives an action about 30 seconds by Apple's documentation.
- **Where:** `ControlIQShortcut.swift` in faBolusCore; `AppModel+ControlIQShortcut.swift` in PhoneApp;
  `ControlIQShortcutIntents.swift` and `ShortcutsGuideView` in the app target; the alerts' `controlIQFocus` notice
  and `PumpSession.logFocusActivity`, shared with section 74.
- **Risk:** a Sleep or Exercise started by an automation the user made: every run is a logbook entry and a spoken
  answer, a failed one a notice too, and the user can stop it in the Actions tab. An automation that doesn't run
  leaves the activity as it was, and the logbook entry is missing rather than wrong.
- **Verify:** Mobi bench: Start and Stop from the Shortcuts app; an Apple Watch workout automation with the iPhone
  unlocked and locked, the locked one running as the workout starts rather than at the next unlock; a Shortcut start while a Focus has Sleep on, and the Focus ending after; a run that launches
  faBolus from not running.

## 76. Personal profiles read and edited on a Mobi from the phone

- **The guess:** a Mobi takes CreateIDP (op 230, 35 bytes), DeleteIDP (op 174), RenameIDP (op 168), SetActiveIDP
  (op 236), SetIDPSegment (op 170) and SetIDPSettings (op 172) from faBolus. Captures show all but SetIDPSettings
  sent in the same bytes with a status-0 reply; SetIDPSettings has pumpX2 captures of the request but no reply on
  record. Byte 1 of each IDP reply is read as 0 an invalid operation, 1 a value out of range, 2 done; the first
  two are assumed, since every reply on record reads `00 02`. faBolus counts a write done only on status 0 and
  status type 2 (activating's reply is the status alone), and reads every profile slot again after every write
  either way.
- **What faBolus sends:** a new profile is one CreateIDP with its name, its first segment (at midnight), an insulin
  duration of 5 hours unless changed and carbs as the active profile has them, the segment's set fields and its
  start marked (start time at bit 4) and both bolus settings marked (5); a copy is one CreateIDP with the source's
  ID and every other field zero and unmarked. A segment change marks only the fields that differ from the pump's
  read; an add sends segment index 0; a delete sends the segment's values with nothing marked. What the pump does
  with a delete's values and mask, and with a value sent unmarked, isn't known.
- **Unset fields:** whether the pump uses a value set in one segment for every segment that lacks it isn't known.
  faBolus shows what the pump's next read reports; the scripted pump fills nothing.
- **Start times:** faBolus offers any minute; whether the pump holds start times to a coarser grid isn't known.
- **Bolus settings' duration:** SetIDPSettings' u16 is assumed to be minutes, as IDPSettings reports the
  duration. With Control-IQ on, faBolus saves no bolus settings and shows a fixed target of 110 mg/dL. It sends a
  new segment (a new profile's first included) 110 marked as set; that is faBolus's choice, by design, and that a
  Mobi takes it isn't confirmed. A change to an existing segment whose target is unset leaves it unset and
  unmarked, so a save never writes a target the user didn't touch.
- **Activating:** with Control-IQ on, only a profile with carbs on, at least one segment and every segment's four
  values set. A running bolus or temp rate isn't checked: the pump answers for itself. The order of the other
  slots after an activation isn't known; faBolus shows the order the next read reports.
- **Values:** basal 0 or 0.1 to 15 U/hr to three decimals and not over the basal limit, carb ratio 1 to 300 (one
  decimal below 10), correction factor 1 to 600 mg/dL per unit, target 70 to 250 mg/dL, insulin duration 2 to 8
  hours, up to 16 segments, up to 6 profiles, names of up to 16 ASCII letters, digits and single spaces, each
  unique. Whether the pump enforces the same limits isn't known. faBolus converts typed values on their digits,
  so 0.251 U/hr is sent as 251 mU/hr, never 250.
- **During a bolus:** no profile write goes while a bolus is followed or being prepared, nor beside another
  profile write or a temp rate write, as for a temp rate: activating a profile or changing the active one's basal
  changes delivery at once. It is checked again after the clock read and when its turn comes. The other way
  round, no bolus starts and no temp rate is sent while a profile write is out, and a dose's inputs are read only
  once a queued write has ended, so no dose is composed from the profile of before a write and delivered under
  the one after. Nor does one go while a pump limits save (section 80), a Control-IQ save (section 81) or a quick
  bolus save (section 82) is out, whose basal limit, turn-on or carb ratio was checked against the profiles of
  before it. The pump may refuse such a write itself.
- **Checked against a fresh read:** a write goes only against a whole read of every slot on this connection since
  the last profile write and notice (read first when there is none), with the profile it names in the slot it
  names. When the read after a write the pump took doesn't come in whole, the list is dropped until it is read
  again, and the calculator side's active profile is taken from that read, or dropped and read again at once.
  Control-IQ's rules and the basal limit are checked only against a recent read of each; without one, faBolus
  sends nothing they govern.
- **Checked against the read:** each write is checked against every slot as just read, not the screen's list: the
  profile where the write says it is, no name another profile has, 16 segments at most and no two starting together,
  and a segment change only over the segment it was made from.
- **The replies' framing:** the scripted pump answers every profile write as one that affects delivery, as its request
  is. TandemKit and pumpX2 mark SetIDPSegment and SetIDPSettings as not affecting it, and no capture settles what a
  Mobi's replies to them carry.
- **TandemKit's limits:** TandemKit builds no CreateIDP or SetIDPSegment with a basal over 15000 mU/hr (15 U/hr),
  nor a value past its field. faBolus's own ranges refuse those first; a request TandemKit won't build is sent
  nowhere and the user is told nothing was sent.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Profiles.swift`; `PersonalProfiles.swift` in
  faBolusCore; `AppModel+Profiles.swift`; the views in `ios/faBolus/Views/Settings/Profiles`.
- **Risk:** a refusal or op-77 shows as not saved, and the read after it shows what the pump has. An unanswered
  write shows as unconfirmed until the read says what happened; a new profile the read finds counts as created.
  Editing the active profile's basal changes delivery at once; activating changes it whatever the profile holds,
  so both go through the read-only switch.
- **Verify:** Mobi bench (saline): create, copy, rename, activate and delete a profile; add, change and delete a
  segment, including one with an unset field in another segment; change the insulin duration and carbs
  (SetIDPSettings); each with Control-IQ off and on, and the reply's byte 1 in each case.

## 77. A Mobi's alerts and reminders set from the phone

- **The guess:** a Mobi takes the low-insulin alert (op 222, one byte of units), Auto-Off (op 224: on, the time
  in hours as a u16, mask 3), the glucose reminders (op 216: type 0 high, 1 low, 2 after bolus; on; the level in
  mg/dL, u16; minutes, u32; a mask of what changed), the four meal-bolus reminders (op 218: index 0-3, on, start
  and end in minutes after midnight, the days with Monday at bit 0, a mask) and the site change reminder (op 220:
  on, 1-3 days, the time of day as minutes, u32, mask 7) from faBolus. Every byte is assumed and not confirmed on
  hardware: no real Mobi is on record answering any of these writes, and TandemKit lists all five as untested.
  faBolus counts each as saved only on a reply with status 0 (and, for the low insulin level and Auto-Off,
  TandemKit's `accepted`), and never counts an empty reply to any of the five as saved: TandemKit fails it
  closed, so it ends refused or unconfirmed.
- **Auto-Off in hours:** TandemKit and pumpX2 call the duration minutes; faBolus writes and reads it as hours
  (5-24). That is assumed, not confirmed on a Mobi.
- **The reads:** the reminders come from the Reminders reply's nine blocks (op 89), in an assumed layout. The
  glucose reminders' minutes and the site change's time of day are each read from a block's u32 frequency field;
  the after-bolus reminder's minutes are assumed to be there too. A meal-bolus reminder whose times aren't a
  5-minute to 4-hour window is offered at 12:00 for 2 hours; when the pump reports it on, it shows as on with its
  time not read, and its screen says the time shown isn't the pump's. A site change time of 0 with the reminder
  off is taken as never set, and the screen starts at the pump's clock rounded up to the half hour (the reply may
  carry a validity bit for this, which faBolus doesn't decode).
- **The masks:** the low and high reminders mark only what changed from the pump's last report (all three bits
  when nothing has been read); the after-bolus one always marks 5; a meal-bolus reminder marks the start and the
  end together whenever either the start or the length changed. What the pump does with an unmarked field isn't
  known.
- **What a save waits for:** a meal-bolus reminder turned on with no day isn't sent. Nothing is saved from a
  reading older than the screen, or than its last save: each screen waits for its own read. The reminders are
  read again after every reminder write, the low and high ones included. None of these writes is sent while a
  bolus is being prepared or followed, nor beside another save of its kind (the low insulin level and Auto-Off as
  a pair, or a reminder), and Auto-Off is held again after the level goes.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+PumpAlerts.swift`; `PumpAlerts.swift` in
  faBolusCore; `AppModel+PumpAlerts.swift`; `PumpAlertsView`, and in `LoadCartridgeView` the site reminder row
  after the fills and the step after the cannula fill.
- **Risk:** a refusal or op-77 shows as not saved, and the read shows what the pump holds. A pump that reads the
  Auto-Off value as minutes would alarm after 5-24 minutes with no interaction. The read after the save can't tell: it
  shows the number the pump keeps, whatever its unit, so only the bench check below settles it. Auto-Off stops insulin,
  so this is the one write here that touches delivery.
- **Values outside faBolus's ranges:** one the pump reports for an alert or reminder that is on shows as it is, and
  nothing is saved over it until the user picks another. For one that is off it is taken as never set.
- **Verify:** Mobi bench (saline): each write with status and the reread; Auto-Off set to 5, then the pump left alone
  for more than 5 minutes with no command from the phone, expecting no alert (one would mean minutes);
  a meal-bolus window across midnight; a site change reminder from the end of a cartridge load; an empty reply.

## 78. A history page read while a bolus is followed, before the pump has answered one

- **The guess:** every pump faBolus pairs with answers HistoryLogRequest, so a search settling a bolus may send
  it while another bolus is followed even before this pump has answered one. faBolus otherwise holds back any
  request a pump hasn't answered while a bolus is followed, because an op-77 to one can drop the link; a sync's
  pages still are.
- **Where:** `PumpSession.isSettlingSearchPage` and `nextJobIndex` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession.swift`; `historyPagesHeld` in `PumpSession+History.swift`.
- **Risk:** **dose path (settling).** A pump that can't page its log answers op-77 and may drop the link while
  an extended bolus's later part is followed. The followed boluses are then unknown, blocking new boluses until
  the pump's records settle them on the next connection, or the user clears them after a fresh read. A pump that
  stays silent on it holds a cancel queued behind it (one of the later part, say) for up to 5 s, the request's
  shortened deadline. A page request this pump's class is suspected of rejecting isn't sent then.
- **Verify:** on a fresh pairing of each model, before any history sync, start an extended bolus, give a bolus
  all now during its later part and cancel it: the search's page request is answered and the bolus is settled
  stopped, with the link held.

## 79. A Mobi's CGM alerts set from the phone

- **The guess:** a Mobi takes its high and low glucose alerts (op 194: the level in mg/dL, u16; the repeat in
  minutes, u16, 0 for never; type 0 high, 1 low; on; a mask with bit 0 on or off, bit 1 the level, bit 2 the
  repeat), its rise and fall alerts (op 196: type 0 rise, 1 fall; on; the rate in mg/dL a minute, one byte; a
  mask with bit 0 on or off, bit 1 the rate) and its out-of-range alert (op 198: on; the wait in minutes, one
  byte; a mask with bit 0 on or off, bit 1 the wait) from faBolus. Every byte matches TandemKit's; no real Mobi
  is on record answering any of the three, and TandemKit lists them as untested. faBolus counts each as saved
  only on a reply with status 0; an empty reply never counts (TandemKit fails it closed).
- **The reads:** the settings come from CGMGlucoseAlertSettings (op 91, 12 bytes), CGMRateAlertSettings (op 93, 6
  bytes) and CGMOORAlertSettings (op 95, 3 bytes), in layouts not confirmed on a Mobi. Each reply's last byte per
  alert, taken to be a default bitmask, isn't decoded. A reply shorter than its layout is ignored, since
  TandemKit decodes it as zeros, which would read as every alert off.
- **The masks:** each write marks only what changed from the pump's last report (every field when nothing has
  been read). A level, repeat, rate or wait the pump holds that isn't on faBolus's lists (a repeat of 90 minutes,
  which the pump's list has and faBolus doesn't offer) is sent back as it is, unmarked. What the pump does with
  an unmarked field, and whether its own checks refuse the out-of-list value it already holds, isn't known.
- **A held 90-minute repeat:** faBolus shows 90, and a save of another field sends 90 back with the repeat bit
  (0x04) clear, so the pump keeps 90 whichever way it treats the field. Picking an hour from a held 90 sends 60
  with the bit set. Open: does the pump ignore the repeat field when bit 0x04 is clear? No record settles it.
- **Reads before and after:** faBolus keeps no store of these values, so it reads all three when any of the
  screens opens. After a save it reads that setting again whatever the answer. Each screen saves only from a read
  that came after it opened or after its last save, never from one kept from before.
- **Choices:** the repeat list leaves out 90 minutes; the rates 2 and 3; the out-of-range wait every minute over
  20 to 200 minutes, on hour and minute wheels. Turning the out-of-range alert off asks first; turning the others
  off doesn't.
- **During a bolus, and after a save:** none of these writes is sent while a bolus is followed. The pump's answer
  is shown after every save, a failure included.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+CGMAlerts.swift`; `PumpCGMAlerts.swift` in
  faBolusCore; `AppModel+CGMAlerts.swift`; `PumpCGMAlertsView`, reached from `PumpAlertsView`.
- **Risk:** a refusal or op-77 shows as not saved, and the read shows what the pump holds. A pump that took a level
  or rate in other units would alert at the wrong glucose: the read after the save shows the number the pump keeps.
  Apart from the backup CGM's urgent low, faBolus has no high, low, rise, fall or no-readings alert of its own:
  the phone's notification for each is the pump's alert, mirrored under "CGM alerts & errors", and faBolus's CGM
  data lost notice shows only in the app. So an alert turned off here is off on the phone too, and the screen says
  so.
- **Verify:** Mobi bench (saline, a sensor running or not): each write with status and the reread; a high alert at
  250 with a 2-hour repeat read back as 250 and 120; the out-of-range alert turned off and on; a held 90-minute
  repeat left as it is when only the switch changes; a held 90 written with 60 in the repeat field and bit 0x04
  clear, then read back (90 if the pump ignores the field, 60 if not); an empty reply.

## 80. The delivery limits set on a Mobi from the phone

- **The guess:** a Mobi takes SetMaxBasalLimit (op 136: milliunits an hour, u32) and SetMaxBolusLimit (op 134:
  milliunits, u16) from faBolus. The bytes match TandemKit's; no real Mobi is on record answering either. Neither
  reply has a result field, so faBolus counts a write done only on its `accepted` (status 0); a short or empty
  reply never counts as done. After every answer, a refusal or none included, faBolus reads BasalLimitSettings or
  GlobalMaxBolusSettings, and shows the value that read reports; until one comes, the limit counts as not read.
- **The order:** the basal limit goes first and the max bolus only once the pump has taken it; faBolus also holds
  the max bolus back after an unanswered basal limit. When the basal limit is taken and the max bolus isn't,
  faBolus says so.
- **The floor:** no basal limit below the highest basal of any segment of any profile is sent. faBolus reads
  every profile again just before sending; a read that doesn't come back whole sends nothing. A rate the pump sends for
  a segment it marks as having no basal counts too, as what it does with one isn't known. Whether the pump itself refuses a limit below a profile's rate isn't
  known; the scripted pump takes it.
- **Values:** a max bolus of 1 to 25 whole units, and a basal limit of 0.2 to 15 U/hr to three decimals. Whether
  the pump takes other values (a max bolus with a fraction, a basal limit below 0.2), or a basal limit as low as
  0.2, isn't known; TandemKit's floor for the basal limit is 0.2, below pumpX2's 1.0, and a value TandemKit won't
  build is not sent. faBolus converts a typed limit on its digits, so 0.251 U/hr is sent as 251, never 250. A
  pump max bolus that isn't a whole number of units shows unpicked, and none is sent until the user picks one.
- **When a save is held back:** neither write is sent while a bolus is followed or a dose is being prepared,
  beside another limits save, or while a profile write or the slot read after it is out (the floor is checked
  against the profiles); such a save is answered as busy, and the user is told nothing was sent. The other way
  round, no profile write goes while a limits save is out.
- **The calculator's max bolus:** faBolus reads the calculator's settings again after a max bolus write, taking
  them to carry the same max bolus (on the scripted pump they do). A dose reads them fresh in any case.
- **A short reply:** BasalLimitSettings is now read only from a whole reply with a limit above 0; a short one read
  as a 0 limit before.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+DeliveryLimits.swift`; `DeliveryLimits.swift`
  in faBolusCore; `AppModel+DeliveryLimits.swift`; `DeliveryLimitsView`, reached from `PumpSettingsReadOnlyView`.
- **Risk:** a refusal or op-77 shows as not saved, and the read after it shows what the pump has. An unanswered
  write shows as unconfirmed until the read says what the pump has. Both limits bound every later bolus and basal
  rate, so both go through the read-only switch. The Mobi's 25 U ceiling here is the pump's own setting's range,
  the same number as the Mobi bolus maximum faBolus already follows.
- **Verify:** Mobi bench (saline): each limit alone and both together, with status and the reread; a basal limit
  below 1.0 U/hr; a basal limit below a profile's rate sent anyway from a test build, to see whether the pump
  refuses it; the calculator settings' max bolus after a max bolus write; an empty reply.

## 81. Control-IQ settings saved on a Mobi from the phone

- **The guess:** a Mobi takes ChangeControlIQSettings (op 202: on or off, the weight as u16, its unit 1 for
  pounds, the total daily insulin as one byte, then a change mask) from faBolus. Captures record the write
  answered with status 0, in the same bytes, but not which masks were sent. The mask names only the settings that
  differ from the pump's last ControlIQInfo read (switch 1, weight 2, total 4), and every value goes with it;
  whether the pump applies a mask without the switch bit, or ignores the values a mask leaves out, isn't on
  record.
- **Unnamed values:** TandemKit wants a value the mask names in its range, and one it doesn't name either in range or
  0, and faBolus checks the same first. Turning Control-IQ off names only the switch and sends the weight and total as
  the pump last reported them, 0 for one it doesn't hold, so a pump with neither set can still be turned off: a turn-off
  with zeros is faBolus's own, on no record from a Mobi. Turning on needs both in range whatever
  the mask names. An unnamed value the pump reported that is neither 0 nor in range isn't sent back or replaced:
  TandemKit won't build it, and faBolus refuses the save first, saying nothing was sent (no Mobi is on record
  reporting one). Nothing is turned off before the pump's settings have been read whole.
- **The reply's reasons:** bytes 1 and 2 are read as bits with assumed meanings (a profile's basal, carb ratio,
  target or correction factor missing, the bolus entry type, no weight, no total daily insulin, a temp rate
  running, an extended bolus running). Success follows the status byte alone: status 0 is saved whatever bits
  come beside it, and anything else (a short or empty reply included, which TandemKit fails closed) is not. The
  bits are shown only beside a status that isn't 0. No reply on record has any bit set, and whether a real Mobi
  ever sends status 0 with bits set is unrecorded. The read after the save shows what the pump has either way.
  The words for the bolus entry type bit are a guess at its meaning (most likely carbs off in the active
  profile).
- **Turning on:** never sent unless the active profile has carbs on and a basal rate, carb ratio, correction
  factor and target in every segment. faBolus reads every profile again just before sending; a read that doesn't
  come back whole sends nothing. Turning off or changing a value while Control-IQ stays on checks no profile.
- **Values:** weight 20 to 440 whole pounds and total daily insulin 5 to 200 whole units, as TandemKit enforces;
  a value TandemKit won't build is not sent. Kilograms are shown beside the weight, converted at 2.2046 lb/kg to
  one decimal, and never sent. A weight the pump reports with unit byte 2 is taken as kilograms and shown in
  pounds; no Mobi is on record reporting one.
- **When a save is held back:** nothing is sent while a bolus is followed or a dose is being prepared, beside
  another Control-IQ save, or while a profile write or the slot read after it is out (turning on is checked
  against the profiles); such a save is answered as busy, and the user is told nothing was sent. The other way
  round, no profile write goes while a Control-IQ save is out.
- **After the write:** ControlIQInfo is read at once and waited for, and the screen and its words show that read.
  The scripted pump ends Sleep or Exercise when Control-IQ goes off; what a real Mobi reports for the activity
  then isn't on record. faBolus asks before turning off a Control-IQ the pump reports on, and holds the switch
  off when the profiles read shows the active one incomplete.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+ControlIQSettings.swift`;
  `ControlIQSettings.swift` in faBolusCore; `AppModel+ControlIQSettings.swift`; `ControlIQSettingsView`, reached
  from `PumpSettingsReadOnlyView`. ControlIQInfo's weight and total are taken only from a whole 19-byte reply.
- **Risk:** turning Control-IQ on or off changes delivery at once, so the write goes through the read-only
  switch and TandemKit's delivery grant. A refusal or op-77 shows as not saved with the pump's reasons where it
  gave any; an unanswered write shows as unconfirmed until the read says what the pump has.
- **Verify:** Mobi bench (saline): turn Control-IQ on and off; change the weight alone and the total alone
  (masks 2 and 4); turn it off on a pump with no weight or total set; turn it on with carbs off in the active
  profile and with a temp rate running, from a test build that skips faBolus's check, and record the reply's
  bytes 1 and 2; turn it off during Sleep and read ControlIQInfo after; an empty reply.

## 82. The quick bolus settings saved on a Mobi from the phone

- **The guess:** a Mobi takes SetQuickBolusSettings (op 210: on or off, the step type 0 units or 1 grams, the
  units step in milliunits as u16, the carbs step in milligrams as u16, then a change mask) from faBolus.
  Captures show it answered with a status-0 reply, in the same bytes. The mask names each setting that differs
  from the pump's last PumpGlobals read (switch 1, type 2, units step 4, carbs step 8), and both steps go with
  every save, the one not in use included. pumpX2 marks only the step in use, and ignores the type and steps when
  turning off; which a Mobi expects isn't confirmed.
- **The reply:** status alone, as TandemKit reads it (an empty reply fails closed). faBolus counts a save done
  only on status 0 and a whole PumpGlobals read after it; a status-0 save whose read fails shows as unconfirmed.
  The screen and its words show that read.
- **PumpGlobals:** bytes 0 to 5 are read as TandemKit reads them (on, units step, carbs step, step type). No Mobi
  reply is on record; TandemKit's only evidence for the read is a t:slim answering it. A step type other than 0
  or 1, or a short reply, shows nothing. Byte 6 (pumpX2's `quickBolusStatus`), whose meaning isn't known, is ignored.
  faBolus reads it when the pump's settings screen opens, so the quick
  bolus row shows a value at once, when the quick bolus screen opens, after each save, and on the global settings
  notice, as pumpX2 reads it on that bit. Whether a Mobi raises that notice for a quick bolus change isn't on
  record. A report that comes while the screen is being edited leaves the values the user changed as they are and
  moves only the others; a save names whatever differs from the latest report.
- **Grams:** never sent unless the segment of the active profile running now, by the pump's clock, has a carb
  ratio. faBolus reads every profile again just before sending, and takes the minute from its last read of the
  pump's clock; a read that doesn't come back whole, or no clock read, sends nothing. With no active profile or
  segment found, faBolus refuses. Whether the pump itself refuses grams without a carb ratio, or what its button
  does then, isn't known.
- **Values:** 0.5, 1, 2 or 5 U and 2, 5, 10 or 15 g, the only steps TandemKit builds the write with. A step the
  pump reports outside those shows as the pump has it, marked as its own, and is listed beside the choices only
  while the pump holds it. A save that leaves it alone isn't sent, since every save sends both steps and
  TandemKit sends no other step back; the screen says to set it to a listed one first. faBolus never swaps it for
  a listed step itself. Whether a Mobi ever reports one isn't known. faBolus checks no max bolus here.
- **When a save is held back:** nothing is sent while a bolus is followed or a dose is being prepared, beside
  another quick bolus save, or beside a profile write and the read of every slot after it (grams are checked
  against the profiles); the last two are answered as busy, and no profile write goes while a quick bolus save is
  out either (section 76). A request TandemKit won't build is not sent.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+QuickBolus.swift`; `QuickBolus.swift` in
  faBolusCore; `AppModel+QuickBolus.swift`; `QuickBolusView`, reached from `PumpSettingsReadOnlyView`.
- **Risk:** the settings turn on a bolus given from the pump's button and set its size, so the write is on the dose
  path: it goes through the read-only switch and TandemKit's delivery grant. A refusal or op-77 shows as not saved,
  and an unanswered write as unconfirmed; either way the read after it shows what the pump has.
- **Verify:** Mobi bench (saline): turn quick bolus on in units and in grams; change each step alone (masks 4 and
  8); turn it off; read PumpGlobals after each and record its bytes; grams with no carb ratio in the segment
  running now, from a test build that skips faBolus's check; a press of the button in each mode; an empty reply.

## 83. A Mobi's sounds and alert snooze set from the phone

- **The guess:** a Mobi takes its alert snooze (op 212: on, then the minutes, one byte each; off sent as `[0,
  0]`) and its sounds (op 228: nine bytes, the button, quick bolus, bolus, reminder, alert, alarm and fill-tubing
  sounds, the CGM alerts' sound, then a mask with bit 0 the button through bit 6 fill tubing and bit 7 the CGM
  sound) from faBolus. pumpX2's captures show both answered with status 0, and the sounds' bit 7 for the CGM
  sound (pumpX2's own enum says 0x40, which is fill tubing's bit).
- **What the snooze does:** Tandem's support article for the Mobi (ZD-000319_A, 2024-02-13) says three quick presses of the
  pump's button silence an active alert or alarm for the time set, and the screen says only that. It doesn't say whether
  the alert sounds again after it, nor name a kind it leaves alone.
- **The reply:** status alone for the snooze, status and `accepted` for the sounds; a short or empty reply to
  either never counts as saved (TandemKit fails it closed). faBolus counts each as saved only on status 0 and a whole read of
  what it changed after it; a status-0 write whose read fails shows as unconfirmed. The words and the screen show
  that read.
- **The button and fill-tubing bytes:** faBolus sends 4, an unknown option, with their bits clear
  (`PumpSoundRules.unofferedSound`, one value to change). The captures with a status-0 reply send 0 there;
  whether a Mobi takes 4 isn't on record. If it refuses, every sounds save fails as not saved and the pump keeps
  its sounds.
- **The reads:** the sounds come from PumpGlobals (op 87, bytes 8-12) and the CGM alerts' sound from
  CGMHardwareInfo's byte 16 (0 vibrate, 1 soft, 2 normal, 3 repeating lows), both assumed and both taken only
  from a Mobi and only from a whole reply. A CGM sound past 3 is ignored, so the screen can't save until a read
  names one. The snooze comes from its op 116 read, as before. No Mobi reply to any of the three is on record.
  PumpGlobals also has a status byte (byte 6, pumpX2's `quickBolusStatus`) whose meaning isn't known: faBolus
  ignores it, so it wouldn't notice a pump saying there that its sounds aren't valid.
- **The volumes:** by design, faBolus offers the pump's medium and low beeps (1 and 2) for every kind of sound
  beside the loudest beep (0) and vibrate (3), and the soft CGM profile (1) beside the other three. pumpX2 names
  the values (`AnnunciationEnum`) and has a PumpGlobals reply holding low, but no capture sends medium, low or
  soft to a Mobi. Whether a Mobi takes them, and whether it then beeps more quietly, at full volume or not at
  all, isn't known; the read after a save shows only what it stored. The screen says they are untested.
- **The order and the masks:** the snooze goes first, only when it changed, and the sounds only once the snooze
  is taken, only when they changed, marking only the kinds that differ from the pump's last report. A sound the
  pump holds past its named ones is sent back as it is, unmarked. What the pump does with an unmarked byte isn't
  known.
- **What a save waits for:** the sounds aren't sent until both the sounds and the CGM sound have been read, since
  every byte goes each time. All three are read again after every save. Nothing is sent while a bolus is followed
  or beside another sounds save, and a request TandemKit won't build is not sent: both are built before the first
  is sent. If any part of a save can't be sent, none of it is.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+PumpSounds.swift`; `PumpSounds.swift` in
  faBolusCore; `AppModel+PumpSounds.swift`; `PumpSoundsView`, reached from
  `AlertsSoundsSettingsView`. That screen shows the snooze read-only only on a pump whose sounds aren't set here.
- **Risk:** a refusal or op-77 shows as not saved, and the reads show what the pump holds. Alarms set to vibrate
  or a quieter beep are easier to miss on the pump; faBolus's own alerts on the phone keep their sounds, and the screen says so.
- **Verify:** Mobi bench (saline): the snooze off and at 10, 20 and 30 minutes, read back; the alarms to vibrate
  and back; the CGM sound to each of its four choices, read back from CGMHardwareInfo; an alert
  heard at each of the three beeps and the soft CGM sound; whether bytes 0 and 6 at
  4 are taken; an empty reply; PumpGlobals byte 6 beside sounds the pump is known to hold.

## 84. A Mobi's sensor type set from the phone, and Rejoin G7

- **The guess:** a Mobi takes SetSensorType (op 192, one byte: 1 G6, 3 G7) from faBolus, sent on a tap, while no
  sensor session runs. No real Mobi is on record taking it, from any app. Its reply's byte 1 is read with assumed
  meanings (0 taken, 1 a session running, 2 an invalid type, 3 a malfunction, 4 no CGM support package, 5 the
  wrong screen state, 6 unknown). TandemKit reads a short or empty reply as status 1, refused.
- **The read after:** faBolus reads the CGM status (form B or C) after every write either way, and counts the
  type as taken only on status 0, byte 1 of 0 and that read naming the type asked for; a status-0 write whose
  read fails or names another type shows as unconfirmed. The words and where the screen goes next come from that
  read. The stored G7 code is read only for Rejoin G7.
- **When a write is held back:** nothing is sent while a bolus is followed or a dose is being prepared, beside
  another Dexcom write, or unless a CGM status read made just before says no session runs, and a request
  TandemKit won't build is not sent. A pending start counts as running and a stopping session as stopped (section
  70). A state the pump calls unknown, or one not read recently, offers and sends nothing.
- **The cards:** faBolus shows a G6 card and a G7 card by the pump's Dexcom feature bits: it reads PumpFeaturesV2
  with index 4 when Select Sensor opens, and offers G6 for bit 0x02 and G7 for 0x04 of a status-0 reply whose
  index is 4 (the bits as pumpX2 counts them; TandemKit has no named accessors yet, so faBolus names them in
  `DexcomFeatureSet`). No Mobi reply to index 4 is on record. A read that doesn't come back offers no card. If a
  Mobi answered index 4 with an error, faBolus's support record could hold back the secondary feature set's read
  (index 6) on that pump too, since both are the same request.
- **Rejoin G7:** it sends the pump the G7 pairing code it has stored, never a typed one, and is never offered
  while a session runs or its start is pending. faBolus reads the code from GetG6TransmitterHardwareInfo (current
  status op 196; the code is assumed to be its fifth 16-byte string) only while the pump reports a G7 with no
  session running, offers Rejoin G7 only when that read comes back whole with a code faBolus would take typed,
  shows the code, and on Pair reads it again and sends it only if it is still the code shown. With no stored
  code, Select Sensor is the way in. No Mobi reply to op 196 is on record; on P1 (a t:slim with no sensor) it
  drew op-77 and a dropped link. faBolus sends it as an untested read, never among the routine reads, and any
  failure counts as no code, so Rejoin isn't offered. An unknown session state offers nothing.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+CGM.swift`; `CGMSensorType.swift` in
  faBolusCore; `AppModel+CGMSensorType.swift`; `PumpCGMSensorTypeSection`, `SelectCGMSensorView` and
  `RejoinG7View`, under the pump's Dexcom section in the CGM settings, where the sensor the pump reads is shown.
- **Risk:** a refusal shows as not changed with its reason, and the CGM status read shows the sensor the pump
  has. An unanswered write shows as unconfirmed until the read says what the pump did. The pump's CGM feeds
  Control-IQ, so the write goes through the read-only switch like the other Dexcom writes.
- **Verify:** Mobi bench (saline): G6 and G7 with no session; each with a session running (expect byte 1 of 1);
  the Dexcom feature set's reply (index 4); op 196 with no sensor, a G7 running and a G7 stopped, and where the
  stored code sits in its reply; when the pump clears that code.

## 85. The Debug menu's developer writes and reads on a Mobi (DEBUG builds only)

- **The guess:** a Mobi takes these developer writes from faBolus: FactoryResetB (op 124: the reset key, the
  pump's serial, shelf mode off) and ActivateShelfMode (op 186, empty). None is on any Mobi's record, from any
  app. Each reply is assumed to be a status response, a status byte first; pumpX2 gives replies 125 and 187 no
  field at all. faBolus counts a first byte of 0 as taken, any other as a refusal, and a reply with no byte as
  unconfirmed, never as taken. A factory reset's API is compared as a version (3.3 or later, so 4.0 passes), as
  TandemKit does.
- **The read after:** nothing is read after either write. After a reset faBolus forgets the pump, only once the
  reset is taken; an unconfirmed one leaves the pump paired, and the next connection shows whether it reset.
- **The test request:** TipsControlGenericTest (op 118) goes only when the pump's control features report the
  test: bit 30 (0x40000000) of feature set 2, the control set, where pumpX2 places it. faBolus reads that set
  fresh before each one and sends nothing when the bit is clear. Which pumps set it isn't on record; a production
  Mobi presumably doesn't, so only test firmware would take one. Its reply is read from its first byte too, as
  TandemKit's field reads status 0 from an empty reply.
- **When a write is held back:** nothing is sent while a bolus is followed or a dose is being prepared, or beside
  another developer write; a reset types the pump's serial as well as checking insulin is stopped; a test request
  is offered only in the form TandemKit sends (a test type from 1 to 4, a battery override no higher than 101 %),
  and a request TandemKit wouldn't send in its form is refused before it is queued.
- **Fill the pump's history log:** CreateHistoryLog is never sent. No record shows its framing, so the Debug menu
  shows it as not offered.
- **Pump info:** each MCU's software comes from op 142 asked for MCU types 0, 1 and 2 (assumed to be ARM, BLE and
  MSP), and each reply's own MCU byte is shown rather than a name. The SoftDevice's version comes from
  BleSoftwareInfo (op 136), which drew an op-77 from a t:slim at API 2.5; faBolus asks a Mobi only. A read the
  pump refuses stops the connection's untested reads, as any probe does.
- **The request delay:** it runs inside the chosen request's own deadline, and what is left of the deadline goes
  with the send. The other choice, the deadline and a second more, ends the request as timed out before any byte
  goes; faBolus reports that as unanswered, so a delayed signed write reads as unconfirmed though the pump never
  saw it.
- **The API window override:** the highest version picked is taken as included, which is faBolus's own choice.
  The override reaches both faBolus's capabilities and TandemKit's link policy, and takes effect when the app is
  reopened.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+Developer.swift`; `DeveloperMenu.swift` in
  faBolusCore; `AppModel+Developer.swift`; `DebugMenuSections.swift`, in the Debug menu under About.
- **Risk:** DEBUG builds only, with a switch that is off by default and a Mobi connected. A reply read as taken
  when the pump refused (or the reverse) only changes what the Debug menu says, apart from a reset, which faBolus
  forgets the pump after; it needs a status byte of 0 for that.
- **Verify:** Mobi bench on a spare pump: FactoryResetB's and ActivateShelfMode's reply bytes; how a Mobi leaves
  shelf mode; op 136; feature set 2's bit 30 on a production Mobi (expect clear).

## 86. A Mobi's CGM calibrated from the phone, its CGM history and its CGM details

- **The guess:** a Mobi takes a fingerstick from faBolus as a calibration: RemoteBgEntry (op 182, 11 bytes) with
  the calibrate flag on, the BG in mg/dL, entry type 0 (manual), the pump's seconds since boot and bolus ID 0. A
  real Mobi's history log records one sent from a phone as a G7 calibration; its bytes and its reply aren't on
  record, so the reading source, the bolus ID and the entry type a calibration needs aren't known. faBolus sends
  source 1 (remote, the source its BG entry before a bolus carries), one named value
  (`BolusCommands.calibrationSourceId`), and bolus 0. The bench must settle the source, the type and the bolus
  ID.
- **The reply:** taken on a status byte of 0, the reply's only field. TandemKit reads a short or empty reply as 1,
  refused. Whether a status of 0 means the sensor took the value, or only that the pump passed it on, isn't known.
- **The read after:** faBolus reads the CGM status again and names its last calibration time. Whether the pump
  moves that time when it takes the entry, or only once the sensor takes it, isn't known, so a calibration counts
  as taken from its status alone and the time is only shown.
- **When it is offered:** connected, a session running, out of warm-up. Running is the one decoded flag every
  Dexcom offer takes (`cgmSessionRunning`): active or a start pending, with a stop pending as stopped. A state
  faBolus doesn't know, or a read too old, offers nothing. CGM status C carries the warm-up's time left, counted
  down from its read. Status B carries none. There faBolus counts the sensor as warmed up only once the pump has
  a CGM reading measured after the sensor started. With a start pending it offers nothing from status B: whether the
  pump moves the start time then isn't known, and the last reading may be the old sensor's. The status is read again
  just before the write, and nothing is sent unless that read still offers it.
- **The range:** 20 to 600 mg/dL, the range a typed BG takes. Whether the pump limits this entry further isn't
  known. The sensor's own range still applies, and the pump says no past it.
- **What follows:** under 70 mg/dL a low notice, unless the CGM is asking for its start-up calibration; at 70 or
  more a correction offer only when every condition holds. faBolus takes the target and correction factor from
  the pump's calculator settings, the active insulin, Control-IQ, the bolus state and the basal state, each only
  while current. Anything not current offers nothing. faBolus takes the start-up calibration from the pump's CGM
  alerts 16 and 17 (pumpX2's first and second start calibration) as they stood before the write, which the pump may
  clear as it takes it, and unread alerts offer no correction. The
  offer closes after 3 minutes. Its Yes opens the normal bolus screen with the fingerstick as the typed glucose,
  taken once while the offer is open; left there unedited, it counts only as long as a CGM reading would, then is
  cleared. A bolus from it sends the pump its own BG entry for the same fingerstick, with the calibrate flag off, so the
  pump holds two; what it makes of the second isn't known. The offer sends nothing, and asks for no bolus permission of its own: the
  bolus screen asks for it when the user confirms a dose.
- **CGM history:** from the pump history faBolus already syncs, with no new read. The CGM alerts are records 171
  and 369. Sessions are records 212 (started), 213 and 394 (joined), and 214 and 447 (stopped). Calibrations are
  records 160, 210 and 438, and 439 (the sensor took it or not). The calibration records' values are read as
  mg/dL, as pumpX2 names them, and a value outside 20 to 600 shows none. The logbook shows a CGM alert with the
  pump's alerts as before, now record 369 too, and leaves the sessions and calibrations to the CGM history.
  Events saved before this keep their old category, so the CGM history starts with the next sync.
- **CGM details:** only what faBolus already reads: the sensor type, the session's state (with its age once that read is
  too old to count as current), status C's warm-up, when the sensor started, its time left, the last calibration, and a
  G6's transmitter ID and battery. The
  transmitter strings (op 196) aren't read for it: that read drew an op-77 and a dropped link from a t:slim.
- **Where:** `Packages/PumpSession/Sources/PumpSession/PumpSession+CGM.swift` (`calibrateCGM`), `BolusCommands.swift`,
  `HistoryProjection.swift`; `CGMCalibration.swift` and `CGMInfo.swift` in faBolusCore; `AppModel+CGMCalibration.swift`,
  `AppModel+CGMInfo.swift`; `PumpCGMToolsSection.swift`, under the pump's CGM in Settings.
- **Risk:** a calibration shifts every later reading Control-IQ and the bolus calculator dose from. It goes only from
  the phone, through the read-only switch, never while a bolus is followed or a dose is being prepared, nor beside
  another Dexcom write. A wrong source byte could leave the entry recorded as a plain BG, which calibrates nothing;
  the pump's status and the sensor's readings would show it.
- **Verify:** Mobi bench (saline) with a G7 and a G6 session: faBolus's calibration's reply, the CGM status's
  last calibration after it, and whether the pump's history records the entry as a calibration (which settles the
  source, type and bolus bytes); a calibration during warm-up and with no session (expect a refusal); the history
  records written for each.

## 87. A Mobi's pump information, its user guide link, the chart's CGM alert levels and its full-screen alarm

- **The guess:** the pump information screen shows a Mobi's serial, part number, model number and its ARM and MSP
  software versions from one PumpVersion read (op 85), sent as the screen opens. A real Mobi is on record
  answering PumpVersion, and faBolus reads it in every handshake, so a release build sends it. Which processor
  PumpVersion's ARM and MSP numbers name on a Mobi isn't known, so the rows keep the reply's own names. The part
  number's place in the reply (bytes 20 to 23) is pumpX2's; no Mobi capture with a part number is on record.
- **Processor software:** each processor's software comes from op 142, sent on every Mobi connection in every
  build, once the settings have been read, for processor types 0, 1 and 2, assumed to be ARM, BLE and MSP. A real
  Mobi is on record answering op 142, but not for each of the three types. Each reply is read in the 51-byte Mobi
  layout pumpX2 decodes from captured replies, for the processor its first byte names; the app version string
  (bytes 1 to 17) is shown, and a reply too short, with no version or naming another type shows nothing for it.
  Each connection shows only its own answers: the versions held are cleared as its reads are scheduled. A refusal
  (op-77 BAD_OPCODE) is recorded by TandemKit, as for any read, per opcode and not per type: one refusal of any
  type stops all three reads for that unit and firmware, on this connection and every later one, until the
  firmware changes or the command is retested from the developer settings. Two reads left unanswered likewise
  rest op 142, and the type still waiting isn't sent. The other reads go on. Whether a Mobi drops the link after
  such a refusal isn't on record: if one does, the link reconnects as after any refused read. A t:slim is never
  asked.
- **The user guide:** the link opens the Mobi user guide's page on Tandem's support site
  (`PumpUserGuide.mobiAddress`), shown on a paired Mobi only. Whether that page stays at the same address isn't
  known. faBolus copies nothing from the guide.
- **Graph display:** faBolus keeps its fixed time-in-range band, by design, and adds only the alert levels, off
  by default: dashed lines at the pump's high and low CGM alerts while each is on, as the pump last reported
  them, colored by which alert each is. They are read once when the setting is on and none has been read, and again by the CGM alert screens and
  after each save.
- **The full-screen alarm:** faBolus shows the first unacknowledged pump alarm full screen, on a pump whose
  alarms the phone sounds, while the app is in front. Its Acknowledge is the alert pipeline's acknowledgement
  (faBolus's repeat and alarm sound stop), then the pump dismissal the Alerts tab's Dismiss sends:
  DismissNotification (op 184) with the alarm type and its id, through the same path, which a bolus doesn't hold
  back. The local acknowledgement stays whatever the pump answers; an alarm the pump keeps stays in the Alerts
  tab and its notification stays while the pump reports it. This dismissal is on record for reminders and alerts,
  not for an alarm: whether a Mobi takes an alarm-type dismissal, and whether it then stops its own alarm, isn't
  known. While faBolus isn't connected, or hasn't read the alarms since it launched, the screen says when the pump
  last reported the alarm. A malfunction keeps its own full-screen message, shown first.
- **Where:** `PumpSession+PumpInfo.swift`, `ReadGroup.software` in `PumpSession+Reads.swift` and the
  `CommonSoftwareInfoResponse` case in `PumpReadings.swift`; `PumpInfo.swift` in faBolusCore;
  `AppModel+PumpInfo.swift`, `SoftwareLicences.swift`; `AlertEngine.fullScreenAlarm` in Alerts; `PumpInfoView.swift`
  from the pump's settings, `SoftwareLicencesView.swift` and the guide link in About, the setting in Display & chart,
  `AlarmScreen.swift`.
- **Risk:** the information rows are display only: a wrong row name or a wrong guide page misleads but changes
  nothing on the pump. The processor software read is a read with no dose effect; a refusal costs at most a
  reconnect. The full-screen alarm never withholds a notification or a sound: it reads the alert pipeline's
  conditions, and its Acknowledge does what the Alerts tab's Dismiss already does, which counts an alarm cleared
  only once the pump's alarm read no longer lists it.
- **Verify:** Mobi bench: PumpVersion's part number against the pump's label, and its software fields against op
  142's versions; op 142 for types 0, 1 and 2 (each reply's type byte and version); the guide's address on
  Tandem's support site; an occlusion alarm with the app in front (the full screen, its Acknowledge, the
  alarm-type DismissNotification's reply, the notification left or cleared, the pump's own alarm after it).

## 88. A Mobi's sounds from a Focus or a Shortcut

- **The guess:** the write is section 83's SetPumpSounds, sent with no tap: by the faBolus Focus filter while its
  Focus is on, or by the Set Pump Sounds action, each only once the user has turned on Focus and Shortcuts in
  Pump sounds & snooze (off by default). No record shows a Mobi taking the write this way or as often. Each kind
  of sound is chosen on its own or left alone, alarms and CGM alerts included, by design.
- **Putting back:** faBolus reads the sounds just before it writes, saves what each kind was before the write
  goes, and when the Focus ends puts each back unless it no longer holds a sound faBolus sent for it. A change
  made on the sounds screen or by a Shortcut meanwhile is kept. One made from another app to the same sound the
  Focus set can't be told apart, and is undone.
- **Which Focus is on:** as section 74: a set goes only within 5 minutes of iOS saying so. Putting back needs no such
  word and waits for the pump as long as it takes. If iOS doesn't tell faBolus that a Focus ended, the sounds stay as
  the Focus set them until faBolus next opens and reads the filter; if iOS gives no answer then, a notice says so.
  Unpairing during a Focus leaves them on the pump too, with a notice. Pairing the same pump again doesn't.
- **Waiting unseen:** a set still waiting for the pump shows on the sounds screen only. Putting back that still waits
  15 minutes after the Focus ended, or the setting was turned off, is told as a late Control-IQ stop is (section 74):
  by a notice the OS holds, or faBolus's own a minute before it, withdrawn once the sounds are back. What iOS does with
  the held one is as unproven on a device as there. A write refused, or not confirmed twice a minute apart (faBolus's
  own figures), is a logbook entry and a notice; putting back given up so is no longer called overdue.
- **Where:** `PumpSoundsAutomation.swift` in faBolusCore; `PumpSession.setPumpSounds`; `AppModel+PumpSoundsAutomation.swift`
  and `NightFocus.swift` in PhoneApp; `PumpSoundsIntents.swift` and `NightFocusFilter` in the app target; the alerts'
  `controlIQFocus` notice and `PumpSession.logFocusActivity`, shared with sections 74 and 75.
- **Risk:** a pump quieter than the user expects, after a Focus or an automation they set up. faBolus's own alerts on the
  phone don't change with it.
- **Verify:** Mobi bench: a Focus setting each kind and its end putting each back; the pump out of range as the Focus
  ends, for under and over 15 minutes, then back; the app closed by iOS across a Focus's end. iPhone: that a filter's pump sounds come back as No
  Change when the Focus ends.

## 89. How fast an alert gets from the phone to the Garmin watch

- **The guess:** Garmin documents that a phone message wakes a closed watch app's background service
  (`Background.registerForPhoneAppMessageEvent`), and that a message for an app that isn't running waits in its
  mailbox, but not how soon the wake comes or whether it can be missed. Two reports on Garmin's forum, one on a
  Venu 3, say it never came; neither has an answer. faBolus relies on it, with the service's five-minute poll (the
  shortest interval Garmin allows) behind it.
- **The iPhone SDK:** `sendMessage` (1.8.0) isn't documented to take messages in order or to call every completion.
  A report Garmin has acknowledged (CIQQA-4834) says that after a Bluetooth drop during a send no later send may
  complete until the app is relaunched; faBolus has no way to reset the SDK. The watch's own messages still arrive
  and registering again doesn't help, by a second report there. faBolus takes three sends without a completion, with
  the watch heard anew around each, for this state (`WatchLinkState.sendsStuck`), and says so. That a later send's "delivered" means
  an earlier stalled one is no longer with the SDK is a guess: if it's wrong, one more send joins it. The export counts the
  drops seen during a send (`dropsDuringSend`) and when sends were stuck, for each of the app's last runs.
- **Sending less:** the reports have it after a drop 2 to 5 s into a message of about 58 packets, and a status or a
  config is that large. So Garmin's link (`WatchLinkConfiguration.garmin`) sends the config again only to a watch not known to
  hold it, holds the chart until the connection has lasted 20 s (30 s after it was asked for at most), and puts 10 s between
  statuses that differ only by newer readings of the pump, a new glucose never among them. That this makes the state rarer is a guess; the export's counts will tell.
- **Where:** `WatchLinkReducer.swift` (`newAlertMayGo`, `endWaits`), `WatchAlertBackgroundTime.swift`,
  `GarminTransport.swift`; `BgService.mc` in faBolusGarmin.
- **Risk:** an alert shows late on the watch, up to five minutes with its app closed. The phone's own notification
  doesn't depend on any of this.
- **Verify:** on the Venu 3S, raise a pump alert with the watch app open, closed and on its glance, with the phone
  app in front and with the phone locked; compare the export's "delivered" time with when the watch buzzed. Then
  walk out of range during a send and back, and see whether later sends are delivered.

## 90. The Debug menu's pump sound test (DEBUG builds only)

- **The guess:** PlaySound (section 64) carries no kind and no volume, and no message found in pumpX2 plays a chosen
  one, so whether its beep follows any of the pump's sound settings isn't known. The test sets one kind, or all, to a
  level (section 83's write), sends PlaySound, waits 10 s and puts the pump's own sounds back.
- **Putting back:** by section 88's rules, whatever the Focus and Shortcuts switch says: what was there is saved before
  the write goes, and goes back after a drop or a relaunch too, with the overdue and failure notices.
- **Where:** `AppModel+PumpSoundTest.swift`, `PumpSoundTestSection` in `DebugMenuSections.swift`.
- **Risk:** for the seconds it takes, a real alarm uses the test's sound; longer when faBolus is closed in the middle.
- **Verify:** Mobi bench: every kind loud, then low, then vibrate. If the beep changes, one kind at a time finds which it
  follows. Then a real alert at each level (section 83).

## 91. Glucose in the pump's history: LOW, HIGH and late readings

- **The guess:** a Dexcom record's status (types 256 and 399) is 0 for a reading, 1 for HIGH, 2 for LOW and 6 for one not
  to show. faBolus keeps HIGH as 401 and LOW as 39 whatever the number, and drops any other status. The time beside the
  number is when the reading was measured, in the pump's seconds; faBolus dates the reading by it, unless it is unset,
  after the time the pump logged it or over a day before.
- **Evidence:** the record definitions and tests in tconnectsync, from real pumps: a G6 LOW with 0, a G7 LOW with 38, and
  a G6 reading logged 300 s after it was measured. In P3's 31 readings the two times are the same.
- **Unverified:** a HIGH of either sensor, and a late reading from a G7. Libre records (372 and 480) aren't read.
- **Where:** `glucose(_:)` in `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`.
- **Risk:** display, the time-in-range statistics and the missed-meal check only: no dose reads the history. A wrong
  status would show a LOW as HIGH or leave a gap; a wrong time would move a reading on the chart.
- **Verify:** on a pump with a sensor, compare the chart with the pump's own after a LOW or HIGH and after a dropout.

## 92. Fingersticks, calibrations and Control-IQ's modes in the pump's history

- **The guess:** the BG record (type 16) names its source, 0 typed in and 1 taken from the CGM by the calculator, and
  faBolus takes only 0 for a fingerstick. One marked as used to calibrate is left out: the calibration record beside it
  (types 160, 210 and 438) stands for both. The user mode record (type 229) names the mode Control-IQ is in from then on,
  0 none, 1 Sleep and 2 Exercise, whatever began or ended it.
- **Evidence:** Tandem's cloud schema, in tconnectsync, names every value. In pumpX2's captures each of 3 BG records
  marked as a calibration was written in the same second as a calibration record with the same BG, and none of 199
  others was.
- **Unverified:** whether every end of a mode is on record, Control-IQ being turned off or the pump restarting among
  them. One with no end is drawn for a day at most.
- **Where:** `marker(_:)` in `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`, and `modes` in
  `Packages/NightscoutUpload/Sources/NightscoutUpload/UploadBuilder.swift`.
- **Risk:** the user's Nightscout site only: no dose, alert or screen of faBolus reads these. A wrong source would show
  a CGM value as a fingerstick.
- **Verify:** type a BG in, use the CGM's in a bolus, calibrate, and start and stop Exercise and Sleep; compare the
  site with the pump's history.

## 93. The calculator, alarms, fills and clock changes in the pump's history

- **The guess:** the three records of a bolus request (types 64 to 66) hold what the pump's calculator had: glucose,
  active insulin, the carb ratio in thousandths, the correction factor and target, then the food, correction and total units,
  and whether the user changed the size or declined the correction. A 0 for the glucose, ratio, factor or target means none.
  A fill's prime size (types 61 and 63) and a cartridge's volume (type 33) are units. A time change (type 13) holds
  milliseconds of the day and a date change (type 14) days, each before and after.
- **Evidence:** Tandem's cloud schema, in tconnectsync, names every field and unit, at the places TandemKit reads them. In
  22 requests recorded from a t:slim X2, 7 entered on the pump show 9000 for a ratio of 9 g/U, with the factor and target. The 14
  from a phone are type 3 and leave all three at 0, active insulin too, and count an amount typed in units as changed.
  So for a phone's bolus faBolus sends what its own calculator used, kept when the pump took the bolus, and for one it
  didn't size leaves out what the pump can't know.
- **Unverified:** whether the food and correction units are what was recommended or what was asked for once the user changes
  the total; whether an alarm that is raised again is logged as cleared first; whether faBolus setting the clock writes both
  change records.
- **Where:** `bolusDetail(_:)`, `equipmentChange(_:)`, `notice(_:date:record:)` and `clockMove(_:)` in
  `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`.
- **Risk:** the user's Nightscout site and what is copied from it only: no dose, alert or screen of faBolus reads these.
- **Verify:** on a Mobi, compare the site with the pump after a carb bolus, one with a changed amount, one from the phone, an
  extended bolus, a tubing fill and an alert.

## 94. Who set a basal rate, Control-IQ's own state and the CGM's alerts in the pump's history

- **The guess:** a Basal Delivery record's source (type 279, bytes 10-11) is 1 the profile, 2 a temp rate, 3 Control-IQ and
  4 Control-IQ during a temp rate. A Basal Rate Change record (type 3) doesn't say, so it takes the source of a Basal
  Delivery record at the same rate within five and a half minutes after it. Type 230's bytes 10 and 11 are what Control-IQ
  may do now and before: 0 nothing, 1 open loop, 2 "pining", 3 closed loop. The CGM alerts' numbers in the log are the ones
  the pump's CGM alert list uses, for a Dexcom and a Libre alike.
- **Evidence:** pumpX2 names the sources, and Tandem's own app the four states. Neither was captured by us.
- **Unverified:** what "pining" means to a user; whether a Libre's alerts share the numbers.
- **Where:** `rateSource(_:)`, `controlChange(_:)` and `notice(_:date:record:)` in
  `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`; `sources(_:)` in
  `Packages/NightscoutUpload/Sources/NightscoutUpload/UploadBuilder.swift`.
- **Risk:** the user's Nightscout site and what is copied from it only: no dose, alert or screen of faBolus reads these.
- **Verify:** on a Mobi, compare a day of the site with the pump: Control-IQ's share of basal, a temp rate, a sensor lost and
  found again, and a high alert acknowledged.

## 95. Why insulin stopped, how Sleep began, and the pump's reminders in its history

- **The guess:** a suspend's reason (type 11, byte 16) and a bolus's completion (types 20 and 21) share their numbers: 0 the
  user, 1 an alarm, 2 a malfunction, 4 a phone, 6 a predicted low. A mode change (type 229) to Sleep with nothing asked for
  (byte 12 is 0) and not started on the pump's screen (byte 14 is 0) came from the sleep schedule. Byte 19 is 1 for a timed
  Exercise, and bytes 20-21 are its minutes. A reminder's number in the log (types 25, 29 and 30) is its number in the
  pump's list of reminders. Type 288 is Control-IQ's own bolus refused.
- **Evidence:** Tandem's cloud schema, in tconnectsync, names the reasons and the mode's fields at the places TandemKit reads
  them. pumpX2 names the reminders. None was captured by us.
- **Unverified:** whether a suspend from a phone is 0 too; whether a Mobi's Sleep from the phone sets either byte; what else
  type 288 is written for.
- **Where:** `stopReason(_:)`, `modeStart(_:)`, `reminderName(_:)` and `marker(_:)` in
  `Packages/PumpSession/Sources/PumpSession/HistoryProjection.swift`.
- **Risk:** the user's Nightscout site and what is copied from it only: no dose, alert or screen of faBolus reads these.
- **Verify:** on a Mobi, compare the site with the pump after a suspend from the phone, a bolus cancelled part way, Sleep by
  schedule and by hand, a timed Exercise, and a reminder snoozed and dismissed.

## 96. A backup's settings restored to a Mobi

- **The guess:** nothing new is sent. A restore makes the writes of sections 73, 76, 77 and 79 to 83, each through the save
  its settings screen uses, so every guess there holds here too: most of all that Auto-Off is in hours (77), that a segment
  is added, changed and deleted as read (76), and that Sleep schedules can be set in either order (73). A restore only makes
  many of them in a row.
- **What faBolus sends:** a profile's missing segments first, then the changed ones, then the deletion of extra ones, so each
  minute of the day runs its old values or its new ones at every step. Carbs go off before the segments and on after them. A
  new profile is created with its first segment and gets the rest one by one. It is made active only by a step of its own,
  once it reads back the same as the backup.
- **What stops it:** a refusal, no answer, a read back that differs in what was written or in anything of the group that
  matched before, a bolus going or unsettled, view only, another pump, the link lost, or the app left. Nothing is sent again
  by itself.
- **Unverified:** whether a Mobi takes this many writes in a row; whether it lists a segment added in the middle of a profile
  in order of time, as the scripted pump does; whether the site change reminder's days read back as they were set or as the
  days left; whether a pump with no profile makes the first one created active.
- **Where:** `PumpRestore.swift` in faBolusCore, `AppModel+PumpRestore.swift` in PhoneApp, `readForRestore(_:)` in
  `Packages/PumpSession/Sources/PumpSession/PumpSession+AllSettings.swift`.
- **Risk:** **therapy settings.** A restore stopped part way leaves a profile between its old values and its new ones, and the
  active one runs so until it is finished or changed back. The page says what it stopped at and shows what the pump has.
- **Verify:** Mobi bench (saline): back up, change one setting of each group on the pump from Tandem's app, compare and
  restore each; a profile with a segment more and a segment fewer than the pump's, active and not; pull the pump out of reach
  half way through a profile, then finish it; a new profile on a pump that has none; a site change reminder read back a day
  later.

## 97. When the pump's older records were written

- **The guess:** the pump writes a record at least every five minutes while it runs (its Basal Delivery record), so a hole in
  the log longer than ten minutes, or six hours with nothing at all, may hide its clock being set. The record of a time or
  date change may carry the time by the old clock or by the new one: the one that fits the record after it is taken.
- **Evidence:** the Basal Delivery records of a real log come every five minutes. Which clock a change's own record goes by
  wasn't captured.
- **Unverified:** whether every change of the clock is on record, faBolus's own and a dead battery's among them; whether an
  insulin stop leaves gaps longer than ten minutes.
- **Where:** `PumpReadBack` in `Packages/PumpSession/Sources/PumpSession/LogReadBack.swift`.
- **Risk:** only a fill of the user's Nightscout site uses these times. A wrong time could put a dose at the wrong hour there,
  or compare it wrongly with another source's. Where the times don't add up, nothing older is sent.
- **Verify:** on a Mobi, fill across a time zone change and compare the site with the pump's own history on both sides of it.

## 98. What WatchConnectivity does on a real Apple Watch

- **The guess:** Apple documents that a watch's `sendMessage` wakes the iPhone app in the background, that the application
  context keeps only the newest, and that complication transfers are limited per day. How soon each comes, whether the
  phone always wakes, and whether iOS sends a notification on to the watch while the watch app is open were read, not
  measured.
- **Seen on a device:** on 2026-12-26 an Apple Watch Series 7 (watchOS 26.6) with an iPhone 13 mini (iOS 27.2) showed the
  phone's readings. WatchConnectivity called a live message's reply back off the main thread, which the stand-in the tests use
  doesn't do: both apps stopped until `SystemConnectivity` allowed for it. Nothing below has been checked yet.
- **Where:** `Packages/WatchConnection`; `WatchApp` in `watch/faBolusWatch`; `BriefBackgroundTime` in
  `ios/faBolus/App/AppleWatchSetup.swift`.
- **Risk:** the watch is slow to show new values, or an alert is announced twice or only by the phone. A bolus request
  isn't affected: it goes live or not at all, and the phone refuses one over two minutes old.
- **Verify:** on a watch, open the app over a day with faBolus in the background and closed by iOS on the phone; drop the
  wrist and the range at every step of a bolus on the scripted pump; raise alerts with the phone locked and unlocked and
  the watch app open and closed; wear it for a week and watch the complication's age.

## 99. The Apple Watch's passcode check, its background reads and the controls

- **The guess:** three things Apple describes, none of them seen on a device. That
  `deviceOwnerAuthenticationWithWristDetection` answers at once on a watch unlocked on the wrist, and brings up the passcode
  otherwise. That a background refresh leaves time to sign in to Dexcom Share and read it. That a control's tap runs in the
  iPhone app's process as a `LiveActivityIntent`, on a locked iPhone and from a watch, and that the watch still offers the
  iPhone's controls when it has an app with one of its own.
- **Where:** `PasscodeCheck` and `WatchApp` in `watch/faBolusWatch`; `Packages/WatchConnection/Sources/OwnGlucose`;
  `ios/Shared/StatusControlIntent.swift`; `watch/Shared/OpenBolusIntent.swift`.
- **Risk:** with the check on, a bolus from the watch isn't sent, or the passcode is asked for more often than needed. The watch
  face stays as old as it was. A control does nothing, and its switch goes back. None of these can send a dose: a request
  goes only on the check's yes, and a watch reading is never used in one.
- **Verify:** on a watch with the check on: bolus on the bench pump while worn, just taken off, with Wrist Detection off and with
  no passcode. Leave the iPhone at home for an hour and watch the face's age. Tap each control with the iPhone locked, from
  Control Center and from the watch.

## 100. Reading a G7 on the Apple Watch, and the Crown

- **The guess:** Dexcom's watch app, set to Direct to Apple Watch, holds a link that watchOS shares with faBolus, as iOS shares
  the Dexcom app's on the phone, so that faBolus sees its sign-in and the readings after it. That watchOS starts faBolus again
  for each link with the `bluetooth-central` mode and a restore identifier. That asking for the next link 35 s after the last
  came up clears the sensor's advertising to its other displays. Loop measured the last two on its watch app, but with a sign-in
  of its own rather than Dexcom's. And that 4 units of `digitalCrownRotation` at low sensitivity are one turn, which is Loop's
  finding too.
- **Where:** `SensorReader` in `Packages/WatchConnection/Sources/OwnGlucose`; `G7Observer.Pace` and `DexcomCentral` in
  `Packages/DexcomBLE`; `CrownDial` in `watch/faBolusWatch/Views/BolusFlowView.swift`.
- **Risk:** no readings from the sensor; or a link with no sign-in in the way of Dexcom's own, which could cost it a reading.
  faBolus gives up after two such links and tries again no sooner than 30 minutes later, when its app is opened. A Crown turn
  that is shorter than a whole one would make the confirm easier to do by accident.
- **Verify:** with a G7 on Direct to Apple Watch: readings with the iPhone away, app open and closed, for a day; whether the
  Dexcom apps on the watch and the phone, and the pump, miss any reading they had before; the same without Dexcom's watch app. Count
  how far the Crown turns to fill the ring.
