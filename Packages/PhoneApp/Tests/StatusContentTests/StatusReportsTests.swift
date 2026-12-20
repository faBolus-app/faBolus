import Foundation
import Testing
import faBolusCore

@testable import StatusContent

/// The answers the Siri and Shortcuts actions give, from the widgets' snapshot alone. Glucose and every pump
/// value are judged at the asking time on the phone's own windows, from the measurement time: a value past
/// its window is given marked as stale with its age, never as current, and its current value is empty.
@Suite struct StatusReportsTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func observed<V: Sendable>(_ value: V, age: TimeInterval, receivedAge: TimeInterval? = nil) -> Observed<V> {
        Observed(
            value, measuredAt: now.addingTimeInterval(-age), receivedAt: now.addingTimeInterval(-(receivedAge ?? age)))
    }

    /// Standard windows: glucose 6 min, IOB 5 min, pump status 15 min.
    static func snapshot(
        glucose: Observed<PumpGlucose>? = nil, publishedAge: TimeInterval = 0, details: StatusSnapshot.Details? = nil
    ) -> StatusSnapshot {
        StatusSnapshot(
            glucose: glucose, connected: true, publishedAt: now.addingTimeInterval(-publishedAge), details: details)
    }

    // MARK: Glucose

    @Test func aCurrentReadingIsGivenWithItsTrendAndAge() {
        let report = GlucoseReport(
            Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 124, trend: .rising), age: 180)), now: Self.now)
        #expect(report.state == .current)
        #expect(report.currentMgdl == 124)
        #expect(report.lastMgdl == 124)
        #expect(report.trend == .rising)
        #expect(report.ageMinutes == 3)
        #expect(report.dialog == "124 mg/dL, rising slowly, 3 minutes ago.")
    }

    @Test func aStaleReadingIsMarkedStaleWithItsAgeAndNoCurrentValue() {
        let report = GlucoseReport(
            Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 124, trend: .flat), age: 25 * 60)), now: Self.now)
        #expect(report.state == .stale)
        #expect(report.currentMgdl == nil)
        #expect(report.trend == nil)
        #expect(report.lastMgdl == 124)
        #expect(report.ageMinutes == 25)
        #expect(
            report.dialog == "No current glucose. The last reading, 124 mg/dL, is stale: it was taken 25 minutes ago.")
    }

    /// A reading received just now but measured 10 minutes ago is stale: the age is the measurement's.
    @Test func stalenessIsFromTheMeasurementNotTheReceipt() {
        let late = Self.observed(PumpGlucose(mgdl: 140, trend: .flat), age: 600, receivedAge: 0)
        let report = GlucoseReport(Self.snapshot(glucose: late), now: Self.now)
        #expect(report.state == .stale)
        #expect(report.currentMgdl == nil)
        #expect(report.ageMinutes == 10)
    }

    @Test func theGlucoseWindowsEdge() {
        let window = FreshnessThresholds.standard.glucoseStaleAfter
        let inside = GlucoseReport(
            Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 99, trend: nil), age: window - 1)), now: Self.now)
        let past = GlucoseReport(
            Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 99, trend: nil), age: window + 1)), now: Self.now)
        #expect(inside.currentMgdl == 99)
        #expect(past.currentMgdl == nil)
        #expect(inside.dialog == "99 mg/dL, 5 minutes ago.")
    }

    @Test func aReadingPastTheHideWindowIsGivenWithoutItsNumber() {
        var snapshot = Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 124, trend: .flat), age: 3 * 3600))
        snapshot.freshness.glucoseHideAfter = 3600
        let report = GlucoseReport(snapshot, now: Self.now)
        #expect(report.state == .hidden)
        #expect(report.currentMgdl == nil)
        #expect(report.lastMgdl == nil)
        #expect(report.dialog == "No current glucose. The last reading was 3 hours ago.")
    }

    /// A reading dated ahead of the phone's clock has no knowable age: stale, never current.
    @Test func aReadingFromAFastClockIsStaleWithAnUnknownAge() {
        let future = Observed(
            PumpGlucose(mgdl: 130, trend: .flat), measuredAt: Self.now.addingTimeInterval(3600),
            receivedAt: Self.now.addingTimeInterval(3600))
        let report = GlucoseReport(Self.snapshot(glucose: future), now: Self.now)
        #expect(report.state == .stale)
        #expect(report.currentMgdl == nil)
        #expect(report.ageMinutes == nil)
        #expect(report.dialog.contains("at a time that can't be known"))
    }

    @Test func noReadingAndNoSnapshot() {
        #expect(GlucoseReport(Self.snapshot(), now: Self.now).state == .none)
        #expect(GlucoseReport(Self.snapshot(), now: Self.now).dialog == "No glucose reading yet.")
        let none = GlucoseReport(nil, now: Self.now)
        #expect(none.state == .none)
        #expect(none.currentMgdl == nil)
        #expect(none.dialog == StatusReports.noSnapshot)
    }

    @Test func theSensorsLowIsNotGivenAsANumber() {
        let low = Self.observed(PumpGlucose(mgdl: 40, trend: nil, outOfRange: .low), age: 60)
        let report = GlucoseReport(Self.snapshot(glucose: low), now: Self.now)
        #expect(report.outOfRange == .low)
        #expect(report.dialog == "LOW, below the range the sensor can measure, 1 minute ago.")
    }

    @Test func theBackupSourceIsNamed() {
        var snapshot = Self.snapshot(glucose: Self.observed(PumpGlucose(mgdl: 110, trend: .down), age: 0))
        snapshot.glucoseSourceName = "Dexcom Share"
        let report = GlucoseReport(snapshot, now: Self.now)
        #expect(report.sourceName == "Dexcom Share")
        #expect(report.dialog == "110 mg/dL, falling, just now from Dexcom Share.")
    }

    @Test func anUnnamedBackupSourceIsStillNotThePumps() {
        let backup = Observed(
            PumpGlucose(mgdl: 110, trend: nil), measuredAt: Self.now, receivedAt: Self.now,
            source: .glucoseSource(id: "share"))
        let report = GlucoseReport(Self.snapshot(glucose: backup), now: Self.now)
        #expect(report.fromBackup)
        #expect(report.sourceName == nil)
        #expect(report.dialog == "110 mg/dL, just now from the backup CGM.")
    }

    /// A reading stamped later than it arrived (a fast clock, within the skew allowed) is aged from its
    /// arrival, and the age said is that one.
    @Test func theAgeSaidIsTheAgeJudged() {
        let fast = Observed(
            PumpGlucose(mgdl: 130, trend: nil), measuredAt: Self.now.addingTimeInterval(-120),
            receivedAt: Self.now.addingTimeInterval(-400))
        let report = GlucoseReport(Self.snapshot(glucose: fast), now: Self.now)
        #expect(report.ageMinutes == 6)
        #expect(report.state == .stale)
        #expect(report.dialog.contains("taken 6 minutes ago"))
    }

    /// An app that stopped publishing says when it last did.
    @Test func anOldSnapshotSaysWhenTheAppLastUpdated() {
        let snapshot = Self.snapshot(
            glucose: Self.observed(PumpGlucose(mgdl: 124, trend: .flat), age: 3600), publishedAge: 3600)
        let report = GlucoseReport(snapshot, now: Self.now)
        #expect(report.note == "faBolus last updated 1 hour ago. Open faBolus to refresh.")
        #expect(report.dialog.hasSuffix("faBolus last updated 1 hour ago. Open faBolus to refresh."))
        #expect(GlucoseReport(Self.snapshot(publishedAge: 60), now: Self.now).note == nil)
    }

    // MARK: Pump values

    @Test func insulinOnBoardCurrentStaleAndNeverRead() {
        var snapshot = Self.snapshot()
        snapshot.insulinOnBoard = Self.observed(1.2, age: 60)
        let current = StatusReports.insulinOnBoard(snapshot, now: Self.now)
        #expect(current.state == .current)
        #expect(current.current == 1.2)
        #expect(current.dialog == "1.20 U of active insulin.")

        snapshot.insulinOnBoard = Self.observed(1.2, age: 12 * 60)
        let stale = StatusReports.insulinOnBoard(snapshot, now: Self.now)
        #expect(stale.state == .stale)
        #expect(stale.current == nil)
        #expect(stale.last == 1.2)
        #expect(stale.ageMinutes == 12)
        #expect(stale.dialog == "Active insulin isn't current. It was 1.20 U when read 12 minutes ago.")

        snapshot.insulinOnBoard = nil
        let never = StatusReports.insulinOnBoard(snapshot, now: Self.now)
        #expect(never.state == .none)
        #expect(never.current == nil)
        #expect(never.dialog == "Active insulin hasn't been read from the pump.")
        #expect(StatusReports.insulinOnBoard(nil, now: Self.now).dialog == StatusReports.noSnapshot)
    }

    /// The gate is age, never value: a current zero is zero.
    @Test func aCurrentZeroIsZero() {
        var snapshot = Self.snapshot()
        snapshot.insulinOnBoard = Self.observed(0, age: 10)
        snapshot.reservoirUnits = Self.observed(0, age: 10)
        #expect(StatusReports.insulinOnBoard(snapshot, now: Self.now).current == 0)
        #expect(StatusReports.insulinRemaining(snapshot, now: Self.now).current == 0)
    }

    @Test func insulinOnBoardUsesItsOwnWindowNotThePumpStatusOne() {
        var snapshot = Self.snapshot()
        snapshot.insulinOnBoard = Self.observed(2, age: 6 * 60)
        snapshot.reservoirUnits = Self.observed(100, age: 6 * 60)
        #expect(StatusReports.insulinOnBoard(snapshot, now: Self.now).current == nil)
        #expect(StatusReports.insulinRemaining(snapshot, now: Self.now).current == 100)
    }

    @Test func insulinRemainingKeepsThePumpsPlus() {
        var snapshot = Self.snapshot(details: StatusSnapshot.Details(insulinPlus: Self.observed(true, age: 60)))
        snapshot.reservoirUnits = Self.observed(40, age: 60)
        #expect(
            StatusReports.insulinRemaining(snapshot, now: Self.now).dialog
                == "+40 units of insulin left in the cartridge.")
        snapshot.reservoirUnits = Self.observed(40, age: 20 * 60)
        let stale = StatusReports.insulinRemaining(snapshot, now: Self.now)
        #expect(stale.current == nil)
        #expect(stale.dialog == "The cartridge reading isn't current. It was 40 units when read 20 minutes ago.")
    }

    /// Siri says the cartridge as the dashboard shows it: none left on a cartridge the gauge says is empty,
    /// whatever level was read, and low when it is.
    @Test func insulinRemainingSaysLowAndEmptyAsTheDashboardDoes() {
        var snapshot = Self.snapshot(details: StatusSnapshot.Details(insulinPlus: Self.observed(true, age: 60)))
        snapshot.reservoirUnits = Self.observed(12, age: 60)
        snapshot.cartridgeGauge = Self.observed(.empty, age: 60)
        let empty = StatusReports.insulinRemaining(snapshot, now: Self.now)
        #expect(empty.current == 0)
        #expect(empty.dialog == "0 units of insulin left in the cartridge. The cartridge is empty.")
        snapshot.cartridgeGauge = Self.observed(.low, age: 60)
        #expect(
            StatusReports.insulinRemaining(snapshot, now: Self.now).dialog
                == "+12 units of insulin left in the cartridge. The cartridge is low.")
        // A t:slim's low comes from its low-insulin level.
        snapshot.cartridgeGauge = nil
        snapshot.insulinLowThresholdUnits = Self.observed(20, age: 60)
        #expect(
            StatusReports.insulinRemaining(snapshot, now: Self.now).dialog
                == "+12 units of insulin left in the cartridge. The cartridge is low.")
        // A gauge past its window says nothing.
        snapshot.insulinLowThresholdUnits = nil
        snapshot.cartridgeGauge = Self.observed(.empty, age: 20 * 60)
        #expect(StatusReports.insulinRemaining(snapshot, now: Self.now).current == 12)
        // A level past its window goes with the gauge read beside it: it was none.
        snapshot.reservoirUnits = Self.observed(12, age: 20 * 60)
        #expect(
            StatusReports.insulinRemaining(snapshot, now: Self.now).dialog
                == "The cartridge reading isn't current. It was 0 units when read 20 minutes ago.")
    }

    @Test func batteryBasalAndControlIQ() {
        var snapshot = Self.snapshot()
        snapshot.battery = Self.observed(PumpBattery(percent: 80, isCharging: true), age: 60)
        snapshot.basal = Self.observed(.tempRate(unitsPerHour: 1.2, percent: 150), age: 60)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 60)
        #expect(StatusReports.battery(snapshot, now: Self.now).dialog == "Pump battery 80%, charging.")
        #expect(StatusReports.basal(snapshot, now: Self.now).dialog == "Temp rate 150%: 1.20 units per hour.")
        #expect(StatusReports.controlIQ(snapshot, now: Self.now).dialog == "Control-IQ is on, in Sleep.")

        snapshot.basal = Self.observed(.suspended, age: 60)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: false, activity: .normal), age: 60)
        #expect(StatusReports.basal(snapshot, now: Self.now).dialog == "Insulin delivery is suspended.")
        #expect(StatusReports.controlIQ(snapshot, now: Self.now).dialog == "Control-IQ is off.")

        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .exercise), age: 16 * 60)
        let stale = StatusReports.controlIQ(snapshot, now: Self.now)
        #expect(stale.current == nil)
        #expect(
            stale.dialog == "Control-IQ's state isn't current. When read 16 minutes ago: Control-IQ is on, in Exercise."
        )
    }

    /// Control-IQ is read every 10 minutes when no notice brings it: on a 5-minute pump-status window it
    /// stays current between reads, and the widgets agree.
    @Test func controlIQOnTheSettingsReadsWindow() {
        var snapshot = Self.snapshot()
        snapshot.freshness.pumpStatusStaleAfter = 5 * 60
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal), age: 8 * 60)
        #expect(StatusReports.controlIQ(snapshot, now: Self.now).current?.isEnabled == true)
        #expect(snapshot.controlIQIfFresh(asOf: Self.now) != nil)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal), age: 12 * 60)
        #expect(StatusReports.controlIQ(snapshot, now: Self.now).current == nil)
        #expect(
            snapshot.decayCrossings(asOf: Self.now.addingTimeInterval(-6 * 60)).contains(
                Self.now.addingTimeInterval(-12 * 60 + 11 * 60)))
    }

    /// The automation mark shows only while Control-IQ's report is current and still shows that activity.
    @Test func theAutomationMarkNeedsACurrentReportOfIt() {
        var snapshot = Self.snapshot()
        snapshot.controlIQAutomated = .sleep
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 60)
        #expect(snapshot.controlIQAutomatedIfFresh(asOf: Self.now) == .sleep)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal), age: 60)
        #expect(snapshot.controlIQAutomatedIfFresh(asOf: Self.now) == nil)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 3600)
        #expect(snapshot.controlIQAutomatedIfFresh(asOf: Self.now) == nil)
    }

    /// The plain activity mark shows for any running Exercise or Sleep on a pump whose activities are marked,
    /// whoever started it, while Control-IQ's report is current; never from a pump with its own screen.
    @Test func theActivityMarkNeedsACurrentReportOfARunningActivity() {
        var snapshot = Self.snapshot()
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .exercise), age: 60)
        #expect(snapshot.controlIQActivityIfFresh(asOf: Self.now) == nil)
        snapshot.controlIQActivityMarked = true
        #expect(snapshot.controlIQActivityIfFresh(asOf: Self.now) == .exercise)
        #expect(snapshot.controlIQAutomatedIfFresh(asOf: Self.now) == nil)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .normal), age: 60)
        #expect(snapshot.controlIQActivityIfFresh(asOf: Self.now) == nil)
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .exercise), age: 3600)
        #expect(snapshot.controlIQActivityIfFresh(asOf: Self.now) == nil)
        // A snapshot written before the flag was sent: one carrying a Focus's or a Shortcut's activity came from
        // such a pump.
        snapshot.controlIQActivityMarked = nil
        snapshot.controlIQAutomated = .sleep
        snapshot.controlIQ = Self.observed(ControlIQStatus(isEnabled: true, activity: .sleep), age: 60)
        #expect(snapshot.controlIQActivityIfFresh(asOf: Self.now) == .sleep)
    }

    // MARK: Last bolus

    @Test func theLastBolusIsGivenWhateverItsAgeWithItsTime() {
        let entry = DoseEntry(
            startDate: Self.now.addingTimeInterval(-5 * 3600), programmedUnits: 2.5, deliveredUnits: 2.1)
        let snapshot = Self.snapshot(details: StatusSnapshot.Details(lastBolus: Self.observed(entry, age: 5 * 3600)))
        let report = LastBolusReport(snapshot, now: Self.now)
        #expect(report.units == 2.1)
        #expect(report.programmedUnits == 2.5)
        #expect(report.deliveredUnits == 2.1)
        #expect(report.minutesAgo == 300)
        #expect(report.dialog == "Last bolus: 2.10 U of 2.50 U, 5 hours ago.")
    }

    @Test func aSnapshotFromBeforeTheDetailsStillGivesTheLastBolus() {
        var snapshot = Self.snapshot()
        snapshot.lastBolus = Self.observed(3, age: 30 * 60)
        let report = LastBolusReport(snapshot, now: Self.now)
        #expect(report.units == 3)
        #expect(report.dialog == "Last bolus: 3.00 U, 30 minutes ago.")
    }

    @Test func aRunningBolusAndAnUnconfirmedOutcomeAreSaid() {
        var snapshot = Self.snapshot(details: StatusSnapshot.Details(bolusOutcomeUnconfirmed: true))
        snapshot.runningBolus = Self.observed(RunningBolus(units: 4), age: 30)
        let report = LastBolusReport(snapshot, now: Self.now)
        #expect(report.runningUnits == 4)
        #expect(report.outcomeUnconfirmed)
        #expect(
            report.dialog
                == "A 4.00 U bolus is being delivered. A bolus's outcome isn't confirmed yet. Check the pump "
                + "before dosing again.")
        // A running bolus last read too long ago isn't said to be running.
        snapshot.runningBolus = Self.observed(RunningBolus(units: 4), age: StatusSnapshot.runningBolusShownFor + 1)
        #expect(LastBolusReport(snapshot, now: Self.now).runningUnits == nil)
    }

    /// Without the pump, a bolus given on it since isn't known: the answer says so.
    @Test func theLastBolusWhileThePumpIsNotConnected() {
        var snapshot = Self.snapshot()
        snapshot.lastBolus = Self.observed(3, age: 3 * 3600)
        snapshot.connected = false
        let report = LastBolusReport(snapshot, now: Self.now)
        #expect(report.pumpUnreachable)
        #expect(
            report.dialog
                == "Last bolus: 3.00 U, 3 hours ago. The pump isn't connected, so a bolus given since it was last "
                + "read may be missing.")
        snapshot.connected = true
        #expect(!LastBolusReport(snapshot, now: Self.now).pumpUnreachable)
    }

    /// A bolus given on the pump's own screen reaches the phone only through history: the newer is given.
    @Test func aBolusFromThePumpsHistoryIsNewerThanThePhones() {
        let phone = DoseEntry(startDate: Self.now.addingTimeInterval(-3 * 3600), programmedUnits: 2, deliveredUnits: 2)
        let details = StatusSnapshot.Details(
            lastBolus: Self.observed(phone, age: 3 * 3600),
            historyBolus: RecordedBolus(at: Self.now.addingTimeInterval(-600), units: 1.5))
        let report = LastBolusReport(Self.snapshot(details: details), now: Self.now)
        #expect(report.units == 1.5)
        #expect(report.programmedUnits == nil)
        #expect(report.at == Self.now.addingTimeInterval(-600))
        #expect(report.dialog == "Last bolus: 1.50 U, 10 minutes ago.")
    }

    /// A history record at or after the phone's bolus may be it finishing or a later one of the same size
    /// given on the pump; the history's is given, so a later bolus is never missed.
    @Test func aHistoryRecordAfterThePhonesBolusIsGiven() {
        let start = Self.now.addingTimeInterval(-1200)
        let phone = DoseEntry(startDate: start, programmedUnits: 2.5, deliveredUnits: 2.1)
        let details = StatusSnapshot.Details(
            lastBolus: Self.observed(phone, age: 1200),
            historyBolus: RecordedBolus(at: start.addingTimeInterval(90), units: 2.1))
        let report = LastBolusReport(Self.snapshot(details: details), now: Self.now)
        #expect(report.programmedUnits == nil)
        #expect(report.at == start.addingTimeInterval(90))
        #expect(report.dialog == "Last bolus: 2.10 U, 18 minutes ago.")
        // An older history record never replaces a newer status one.
        let older = StatusSnapshot.Details(
            lastBolus: Self.observed(phone, age: 1200),
            historyBolus: RecordedBolus(at: start.addingTimeInterval(-3600), units: 4))
        #expect(LastBolusReport(Self.snapshot(details: older), now: Self.now).units == 2.1)
    }

    @Test func onlyAHistoryBolus() {
        let details = StatusSnapshot.Details(
            historyBolus: RecordedBolus(at: Self.now.addingTimeInterval(-7200), units: 3))
        #expect(
            LastBolusReport(Self.snapshot(details: details), now: Self.now).dialog == "Last bolus: 3.00 U, 2 hours ago."
        )
    }

    @Test func noBolusRead() {
        let report = LastBolusReport(Self.snapshot(), now: Self.now)
        #expect(report.units == nil)
        #expect(report.at == nil)
        #expect(report.dialog == "No bolus has been read from the pump.")
        // With the day of history the phone holds, none in it is said as that.
        #expect(
            LastBolusReport(Self.snapshot(details: StatusSnapshot.Details()), now: Self.now).dialog
                == "No bolus in the last day.")
        #expect(LastBolusReport(nil, now: Self.now).dialog == StatusReports.noSnapshot)
    }

    // MARK: Alerts

    @Test func alerts() {
        let alerts = [
            StatusSnapshot.Alert(title: "Low insulin", body: "20 U left", severity: .warning, fromPump: true),
            StatusSnapshot.Alert(title: "Pump disconnected", body: "", severity: .critical, fromPump: false)
        ]
        let report = AlertsReport(Self.snapshot(details: StatusSnapshot.Details(alerts: alerts)), now: Self.now)
        #expect(report.known)
        #expect(report.alerts == alerts)
        #expect(report.dialog == "2 alerts: Low insulin; Pump disconnected.")
        #expect(AlertsReport(Self.snapshot(details: StatusSnapshot.Details()), now: Self.now).dialog == "No alerts.")
        let unknown = AlertsReport(Self.snapshot(), now: Self.now)
        #expect(!unknown.known)
        #expect(unknown.dialog == "faBolus hasn't saved this yet. Open faBolus first.")
    }

    // MARK: Connection and CGM

    @Test func connection() {
        let connected = ConnectionReport(
            Self.snapshot(details: StatusSnapshot.Details(link: .connected, paired: true)), now: Self.now)
        #expect(connected.connected)
        #expect(connected.dialog == "The pump is connected.")

        var scanning = Self.snapshot(details: StatusSnapshot.Details(link: .scanning, paired: true))
        scanning.connected = false
        scanning.glucoseSourceName = "Dexcom Share"
        let looking = ConnectionReport(scanning, now: Self.now)
        #expect(!looking.connected)
        #expect(
            looking.dialog
                == "The pump isn't connected. faBolus is looking for it. Glucose is coming from Dexcom Share.")

        var unpaired = Self.snapshot(details: StatusSnapshot.Details(paired: false))
        unpaired.connected = false
        #expect(ConnectionReport(unpaired, now: Self.now).dialog == "No pump is paired.")
    }

    /// A "connected" the app published long ago can't be believed.
    @Test func anOldConnectionIsNotKnown() {
        let report = ConnectionReport(
            Self.snapshot(publishedAge: 20 * 60, details: StatusSnapshot.Details(link: .connected, paired: true)),
            now: Self.now)
        #expect(!report.connected)
        #expect(
            report.dialog
                == "The pump's connection isn't known. faBolus last updated 20 minutes ago. Open faBolus to refresh.")
    }

    @Test func theCGMSessionAndState() {
        let started = Self.now.addingTimeInterval(-3 * 86400)
        let details = StatusSnapshot.Details(
            cgmDisplay: Self.observed(PumpCGMDisplay(state: .noError, checkBG: false), age: 60),
            cgmSessionActive: Self.observed(true, age: 60),
            cgmSessionTimes: Self.observed(PumpCGMSessionTimes(sensorStarted: started, lastCalibration: nil), age: 60))
        let report = CGMReport(Self.snapshot(details: details), now: Self.now)
        #expect(report.sessionActive == true)
        #expect(report.sensorStarted == started)
        #expect(report.dialog == "The pump's CGM shows a reading. The sensor started 3 days ago.")

        let warming = StatusSnapshot.Details(
            cgmDisplay: Self.observed(PumpCGMDisplay(state: .warmingUp, checkBG: false), age: 60))
        #expect(
            CGMReport(Self.snapshot(details: warming), now: Self.now).dialog
                == "The pump's CGM shows the sensor warming up.")

        // Past the pump-status window nothing is given as the CGM's state now.
        let old = StatusSnapshot.Details(
            cgmDisplay: Self.observed(PumpCGMDisplay(state: .warmingUp, checkBG: false), age: 20 * 60),
            cgmSessionActive: Self.observed(true, age: 20 * 60))
        let stale = CGMReport(Self.snapshot(details: old), now: Self.now)
        #expect(stale.state == nil)
        #expect(stale.sessionActive == nil)
        #expect(stale.dialog == "The pump's CGM hasn't been read recently.")
    }

    // MARK: History

    static func day(_ mgdl: (Int) -> Int, count: Int = 288) -> [StatusSnapshot.Point] {
        (0..<count).map {
            StatusSnapshot.Point(t: now.addingTimeInterval(Double($0 - count + 1) * 300), mgdl: mgdl($0))
        }
    }

    @Test func timeInRangeOverTheWindowAsked() {
        // The last 3 hours (36 readings) in range; the rest of the day high.
        let day = Self.day { $0 >= 288 - 36 ? 120 : 250 }
        let snapshot = Self.snapshot(details: StatusSnapshot.Details(day: day))
        let three = GlucoseStatisticsReport(snapshot, hours: 3, now: Self.now)
        #expect(three.readings.count == 37)  // both ends included: 3 h at 5 min is 37 readings
        #expect(three.statistics.timeInRangePct > 97)
        let full = GlucoseStatisticsReport(snapshot, hours: 24, now: Self.now)
        #expect(full.statistics.count == 288)
        #expect(Int(full.statistics.timeInRangePct.rounded()) == 13)
        #expect(
            full.dialog
                == "Time in range, 70 to 180 mg/dL, over the last 24 hours: 13%. Below range 0%, above range 88%. "
                + "Average 234 mg/dL, from 288 readings.")
    }

    @Test func theReadingsActionSaysHowManyTheWindowHolds() {
        let snapshot = Self.snapshot(details: StatusSnapshot.Details(day: Self.day { _ in 100 }))
        let hour = GlucoseReadingsReport(snapshot, hours: 1, now: Self.now)
        #expect(hour.readings.count == 13)
        #expect(hour.readings.first?.t == Self.now.addingTimeInterval(-3600))
        #expect(hour.dialog == "13 glucose readings in the last hour.")
        #expect(
            GlucoseReadingsReport(Self.snapshot(), hours: 3, now: Self.now).dialog == StatusReports.noDetails)
    }

    @Test func theWindowIsClampedToTheDayKept() {
        let snapshot = Self.snapshot(details: StatusSnapshot.Details(day: Self.day { _ in 100 }))
        #expect(GlucoseStatisticsReport(snapshot, hours: 100, now: Self.now).hours == 24)
        #expect(GlucoseStatisticsReport(snapshot, hours: 0, now: Self.now).hours == 1)
    }

    @Test func noReadingsInTheWindow() {
        let old = [StatusSnapshot.Point(t: Self.now.addingTimeInterval(-5 * 3600), mgdl: 100)]
        let report = GlucoseStatisticsReport(
            Self.snapshot(details: StatusSnapshot.Details(day: old)), hours: 1, now: Self.now)
        #expect(report.statistics.count == 0)
        #expect(report.dialog == "No glucose readings in the last hour.")
        #expect(GlucoseStatisticsReport(Self.snapshot(), hours: 24, now: Self.now).dialog == StatusReports.noDetails)
    }

    // MARK: Summary

    @Test func theSummarySaysWhatNeedsAttentionAndTheNoteOnce() {
        var snapshot = Self.snapshot(
            glucose: Self.observed(PumpGlucose(mgdl: 124, trend: .flat), age: 3600), publishedAge: 3600,
            details: StatusSnapshot.Details(
                link: .connected, paired: true, bolusOutcomeUnconfirmed: true,
                alerts: [StatusSnapshot.Alert(title: "Low insulin", body: "", severity: .warning, fromPump: true)]))
        snapshot.insulinOnBoard = Self.observed(1, age: 3600)
        let report = StatusSummaryReport(snapshot, now: Self.now)
        #expect(report.glucose.currentMgdl == nil)
        #expect(report.insulinOnBoard.current == nil)
        #expect(
            report.dialog
                == "No current glucose. The last reading, 124 mg/dL, is stale: it was taken 1 hour ago. 1 alert: Low "
                + "insulin. A bolus's outcome isn't confirmed yet. Check the pump before dosing again. faBolus last "
                + "updated 1 hour ago. Open faBolus to refresh.")
    }

    @Test func aQuietSummary() {
        var snapshot = Self.snapshot(
            glucose: Self.observed(PumpGlucose(mgdl: 110, trend: .flat), age: 60),
            details: StatusSnapshot.Details(link: .connected, paired: true))
        snapshot.insulinOnBoard = Self.observed(0.5, age: 60)
        #expect(
            StatusSummaryReport(snapshot, now: Self.now).dialog
                == "110 mg/dL, steady, 1 minute ago. 0.50 U of active insulin.")
    }

    // MARK: Spoken time

    @Test func spokenAges() {
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(-59), now: Self.now) == "just now")
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(-60), now: Self.now) == "1 minute ago")
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(-3900), now: Self.now) == "1 hour 5 minutes ago")
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(-7200), now: Self.now) == "2 hours ago")
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(-2 * 86400), now: Self.now) == "2 days ago")
        #expect(SpokenTime.ago(Self.now.addingTimeInterval(60), now: Self.now) == "just now")
    }
}

/// The details only Siri and Shortcuts read: carried through the App Group, absent from an older snapshot,
/// and kept out of the Live Activity's updates and the widgets' reload decisions.
@Suite struct SnapshotDetailsTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static var full: StatusSnapshot {
        let day = (0..<288).map {
            StatusSnapshot.Point(t: now.addingTimeInterval(Double($0 - 287) * 300), mgdl: 100 + $0)
        }
        let details = StatusSnapshot.Details(
            link: .connected, paired: true,
            lastBolus: Observed(DoseEntry(startDate: now, programmedUnits: 2), measuredAt: now, receivedAt: now),
            bolusOutcomeUnconfirmed: true,
            alerts: [StatusSnapshot.Alert(title: "Low insulin", body: "20 U left", severity: .warning, fromPump: true)],
            day: day)
        return StatusSnapshot(connected: true, publishedAt: now, recent: Array(day.suffix(24)), details: details)
    }

    @Test func theDetailsSurviveTheAppGroup() throws {
        let suite = "details-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = StatusSnapshotStore(defaults: defaults)
        store.save(Self.full)
        #expect(store.load() == Self.full)
    }

    @Test func aSnapshotWrittenBeforeTheDetailsStillReads() throws {
        var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.full)) as? [String: Any]
        old?.removeValue(forKey: "details")
        let data = try JSONSerialization.data(withJSONObject: try #require(old))
        let decoded = try JSONDecoder().decode(StatusSnapshot.self, from: data)
        #expect(decoded.details == nil)
        #expect(decoded.recent == Self.full.recent)
    }

    @Test func theLiveActivityLeavesTheDetailsOut() throws {
        let content = LiveActivityContent.make(from: Self.full, layout: LiveActivityLayout(), now: Self.now)
        #expect(content.snapshot.details == nil)
        #expect(try JSONEncoder().encode(content).count < LiveActivityContent.sizeLimit)
    }

    @Test func aChangeOnlyInTheDetailsIsNotDrawn() {
        var changed = Self.full
        changed.details?.alerts = []
        #expect(changed.drawn == Self.full.drawn)
    }
}

/// Right after faBolus starts, an action waits a few seconds for the pump's first reads by re-reading the
/// saved snapshot, never longer than the limit and never once the app isn't waiting for the pump.
@MainActor
@Suite struct FreshSnapshotTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func snapshot(glucoseAge: TimeInterval, iobAge: TimeInterval? = nil, connected: Bool = true)
        -> StatusSnapshot
    {
        var s = StatusSnapshot(
            glucose: Observed(
                PumpGlucose(mgdl: 120, trend: .flat), measuredAt: now.addingTimeInterval(-glucoseAge),
                receivedAt: now.addingTimeInterval(-glucoseAge)),
            connected: connected, publishedAt: now)
        s.insulinOnBoard = iobAge.map {
            Observed(1, measuredAt: now.addingTimeInterval(-$0), receivedAt: now.addingTimeInterval(-$0))
        }
        return s
    }

    final class Sequence {
        var snapshots: [StatusSnapshot]
        var loads = 0
        var slept: TimeInterval = 0
        init(_ snapshots: [StatusSnapshot]) { self.snapshots = snapshots }
        func load() -> StatusSnapshot? {
            defer { loads += 1 }
            return snapshots[min(loads, snapshots.count - 1)]
        }
    }

    func run(_ seq: Sequence, pending: Bool = true) async -> StatusSnapshot? {
        await FreshSnapshot.load(
            seq.load, ready: { FreshSnapshot.glucoseReady($0, now: Self.now) }, pending: { pending },
            sleep: { seq.slept += $0 })
    }

    @Test func noWaitWhenTheAppIsntWaitingForThePump() async {
        let seq = Sequence([Self.snapshot(glucoseAge: 3600)])
        _ = await run(seq, pending: false)
        #expect(seq.loads == 1)
        #expect(seq.slept == 0)
    }

    @Test func itWaitsForTheFirstReads() async {
        let seq = Sequence([
            Self.snapshot(glucoseAge: 3600), Self.snapshot(glucoseAge: 3600), Self.snapshot(glucoseAge: 30)
        ])
        let s = await run(seq)
        #expect(seq.loads == 3)
        #expect(GlucoseReport(s, now: Self.now).state == .current)
    }

    @Test func neverLongerThanTheLimit() async {
        let seq = Sequence([Self.snapshot(glucoseAge: 3600)])
        let s = await run(seq)
        #expect(seq.slept >= FreshSnapshot.limit)
        #expect(seq.slept < FreshSnapshot.limit + FreshSnapshot.poll)
        // Then the answer is the stale one, marked.
        #expect(GlucoseReport(s, now: Self.now).state == .stale)
    }

    /// A pump read with no current glucose (no CGM reading) ends the wait: it won't come.
    @Test func aPumpReadWithoutGlucoseEndsTheWait() {
        #expect(FreshSnapshot.glucoseReady(Self.snapshot(glucoseAge: 3600, iobAge: 10), now: Self.now))
        #expect(
            !FreshSnapshot.glucoseReady(Self.snapshot(glucoseAge: 3600, iobAge: 10, connected: false), now: Self.now))
        #expect(!FreshSnapshot.firstReadsArrived(Self.snapshot(glucoseAge: 0, iobAge: 600), now: Self.now))
    }
}
