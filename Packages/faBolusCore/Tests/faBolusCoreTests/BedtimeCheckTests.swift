import Foundation
import Testing

@testable import faBolusCore

/// The bedtime check's prediction: what it finds from fresh readings, what it says about stale ones, and
/// the assumptions it rests on.
@Suite struct BedtimeCheckTests {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        c.locale = Locale(identifier: "en_US_POSIX")
        return c
    }()
    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }
    let now = at(10, 21)
    let wake = at(11, 7)
    let wording = BedtimeWording(calendar: calendar)

    func observed<T>(_ value: T, _ at: Date) -> Observed<T> { Observed(value, measuredAt: at, receivedAt: at) }

    /// A pump read a minute ago: the cartridge, its low level, the basal rate and the battery.
    func pump(units: Double = 150, low: Double? = 20, rate: Double = 2, battery: Int = 80, charging: Bool? = false)
        -> PumpState
    {
        var p = PumpState()
        let t = now.addingTimeInterval(-60)
        p.reservoirUnits = observed(units, t)
        if let low { p.insulinLowThresholdUnits = observed(low, t) }
        p.basalDeliveryState = observed(.active(unitsPerHour: rate), t)
        p.battery = observed(PumpBattery(percent: battery, isCharging: charging), t)
        return p
    }

    func report(
        _ pump: PumpState, settings: BedtimeCheckSettings = .init(), changes: [DeliveryChange] = [],
        boluses: [BolusMarker] = [], batteryLog: [BatterySample] = []
    ) -> BedtimeReport {
        BedtimeCheck.report(
            BedtimeCheckInputs(pump: pump, deliveryChanges: changes, boluses: boluses, batteryLog: batteryLog),
            settings: settings, now: now, wake: wake, calendar: Self.calendar)
    }

    // MARK: Insulin

    @Test func plentyOfInsulinAndBatteryIsNothingToReport() {
        #expect(report(pump()).issues.isEmpty)
    }

    @Test func theCartridgeReachingItsLowLevelBeforeMorningIsReported() {
        // 2 U/h now, plus the 25 % margin: 2.5 U/h. 40 U reaches 20 U in 8 h, about 4:59 am.
        let r = report(pump(units: 40))
        guard case .insulinWillGoLow(let units, let low, let at, let rate)? = r.issues.first else {
            Issue.record("\(r.issues)")
            return
        }
        #expect(units == 40 && low == 20 && rate == 2.5)
        #expect(abs(at.timeIntervalSince(Self.at(11, 5)) + 60) < 1)
        // Rounded down to the quarter hour, so it is never later than it says.
        #expect(
            wording.line(r.issues[0])
                == "About 40 U left. At up to 2.5 U/h it could reach the pump’s low-insulin level of 20 U around "
                + "4:45\u{202F}AM. Fill the cartridge before bed.")
        #expect(wording.title(r.issues) == "Before bed: fill the cartridge")
    }

    @Test func runningOutBeforeMorningIsReportedOverGoingLow() {
        // 15 U at 2.5 U/h runs out in 6 h.
        let r = report(pump(units: 15, low: 10))
        guard case .insulinWillRunOut(_, let at, _)? = r.issues.first else {
            Issue.record("\(r.issues)")
            return
        }
        #expect(at < wake)
    }

    /// A Mobi's gauge read with the level says empty: the cartridge is empty, whatever level was read, as every
    /// screen shows it. A t:slim's gauge isn't taken.
    @Test func aMobiWhoseGaugeSaysEmptyIsEmpty() {
        var mobi = pump(units: 12, low: nil)
        mobi.model = .mobi
        mobi.cartridgeGauge = mobi.reservoirUnits.map { $0.map { _ in .empty } }
        #expect(report(mobi).issues.first == .cartridgeEmpty)
        // A gauge from another reply leaves the level as read.
        var older = mobi
        older.cartridgeGauge = older.reservoirUnits.map { reading in
            Observed(
                CartridgeGauge.empty, measuredAt: reading.measuredAt.addingTimeInterval(-60),
                receivedAt: reading.receivedAt)
        }
        #expect(report(older).issues == report(pump(units: 12, low: nil)).issues)
        var tslim = mobi
        tslim.model = .tslimX2
        #expect(report(tslim).issues == report(pump(units: 12, low: nil)).issues)
    }

    @Test func aCartridgeAtOrBelowItsLowLevelIsReportedAsLowNow() {
        #expect(report(pump(units: 18)).issues == [.insulinLow(units: 18, lowLevel: 20)])
        #expect(report(pump(units: 0)).issues == [.cartridgeEmpty])
    }

    /// Without the pump's low level, only running out is checked: no level is made up.
    @Test func withoutTheLowLevelOnlyRunningOutIsChecked() {
        #expect(report(pump(units: 30, low: nil)).issues.isEmpty)
        #expect(report(pump(units: 15, low: nil)).issues.count == 1)
    }

    @Test func lastNightsDeliveryRaisesTheRateWhenItWasHigher() {
        // Last night: 3 U/h basal from before the window, and a 2 U auto-bolus in it.
        let window = BedtimeCheck.historyWindow(now: now, wake: wake)
        let changes = [
            DeliveryChange(date: window.lowerBound.addingTimeInterval(-600), kind: .basalRate, unitsPerHour: 3)
        ]
        let boluses = [BolusMarker(date: window.lowerBound.addingTimeInterval(3600), units: 2)]
        let rate = BedtimeCheck.overnightUnitsPerHour(
            BedtimeCheckInputs(pump: pump(rate: 1), deliveryChanges: changes, boluses: boluses), now: now, wake: wake)
        // (3 + 2 / 10) × 1.25
        #expect(abs((rate ?? 0) - 4.0) < 0.0001)
    }

    @Test func historyCoveringTooLittleOfLastNightIsNotUsed() {
        let window = BedtimeCheck.historyWindow(now: now, wake: wake)
        // A rate known only for the last 2 of the 10 hours.
        let changes = [
            DeliveryChange(date: window.upperBound.addingTimeInterval(-7200), kind: .basalRate, unitsPerHour: 9)
        ]
        let rate = BedtimeCheck.overnightUnitsPerHour(
            BedtimeCheckInputs(pump: pump(rate: 1), deliveryChanges: changes), now: now, wake: wake)
        #expect(rate == 1.25)
    }

    @Test func aSuspendedPumpUsesNoBasalNow() {
        var p = pump(units: 40)
        p.basalDeliveryState = observed(.suspended, now)
        #expect(BedtimeCheck.overnightUnitsPerHour(BedtimeCheckInputs(pump: p), now: now, wake: wake) == 0)
        #expect(report(p).issues.isEmpty)
    }

    // MARK: Stale and unread

    /// A reading older than the pump-status window is never projected as current: the check says so.
    @Test func staleReadingsAreSaidToBeUnreadNotProjected() {
        var p = pump(units: 15)
        let old = now.addingTimeInterval(-2 * 3600)
        p.reservoirUnits = observed(15, old)
        p.battery = observed(PumpBattery(percent: 10, isCharging: false), old.addingTimeInterval(600))
        let r = report(p)
        #expect(r.issues == [.notRead(insulin: true, battery: true, since: old.addingTimeInterval(600))])
        #expect(
            wording.line(r.issues[0])
                == "faBolus hasn’t read the pump since 7:10\u{202F}PM, so it can’t check its insulin and battery. Check on "
                + "the pump before bed.")
    }

    @Test func aStaleBasalRateIsNotUsedForTheOvernightRate() {
        var p = pump(units: 30)
        p.basalDeliveryState = observed(.active(unitsPerHour: 2), now.addingTimeInterval(-3600))
        #expect(BedtimeCheck.overnightUnitsPerHour(BedtimeCheckInputs(pump: p), now: now, wake: wake) == nil)
        // The cartridge is fresh, but with no rate nothing is predicted.
        #expect(report(p).issues.isEmpty)
    }

    @Test func neverReadIsSaidToo() {
        let r = report(PumpState(), settings: BedtimeCheckSettings(checksCGM: false))
        #expect(r.issues == [.notRead(insulin: true, battery: true, since: nil)])
        #expect(wording.line(r.issues[0]).hasPrefix("faBolus hasn’t read the pump yet"))
    }

    /// A reading dated ahead of its arrival (a fast pump clock) can't be trusted as current.
    @Test func aReadingFromAFastClockIsStale() {
        var p = pump()
        p.battery = Observed(
            PumpBattery(percent: 80, isCharging: false), measuredAt: now.addingTimeInterval(3600), receivedAt: now)
        #expect(report(p).issues == [.notRead(insulin: false, battery: true, since: now)])
    }

    // MARK: Battery

    @Test func batteryAtOrNearTheLowPowerLevelIsReported() {
        #expect(report(pump(battery: 30)).issues == [.batteryLow(percent: 30, alertPercent: 25)])
        #expect(report(pump(battery: 12)).issues == [.batteryLow(percent: 12, alertPercent: 25)])
    }

    @Test func batteryThatWouldReachTheLowPowerLevelByMorningIsReported() {
        // 10 h 1 min from the reading at 1.5 %/h: just over 15 points, rounded down.
        #expect(
            report(pump(battery: 40)).issues == [
                .batteryWillGoLow(percent: 40, byWake: 24, alertPercent: 25, perHour: 1.5, measured: false)
            ])
        #expect(report(pump(battery: 45)).issues.isEmpty)
    }

    @Test func theLowPowerLevelIsTheUsersSetting() {
        let s = BedtimeCheckSettings(lowBatteryPercent: 15)
        #expect(report(pump(battery: 35), settings: s).issues.isEmpty)
        #expect(report(pump(battery: 20), settings: s).issues == [.batteryLow(percent: 20, alertPercent: 15)])
        // Kept to 10-50 %.
        #expect(BedtimeCheckSettings(lowBatteryPercent: 2).lowBatteryPercent == 10)
        #expect(BedtimeCheckSettings().lowBatteryPercent == 25)
    }

    /// The drain faBolus measured, from its own record of the battery, in place of the fixed rate.
    @Test func theMeasuredDrainPredictsTheBattery() {
        // Off the charger for the last 4 h, 1 %/h: with the margin 1.25 %/h.
        let recent = (0...4).map {
            BatterySample(at: now.addingTimeInterval(-Double(4 - $0) * 3600), percent: 50 - $0, charging: false)
        }
        let drain = BedtimeCheck.overnightBatteryDrain(
            BedtimeCheckInputs(pump: pump(), batteryLog: recent), now: now, wake: wake)
        #expect(drain.measured && abs(drain.perHour - 1.25) < 0.0001)
        // 40 % over 10 h at 1.25 %/h: 27 % by morning, above 25 %: nothing, where the fixed rate warns.
        #expect(report(pump(battery: 40), batteryLog: recent).issues.isEmpty)
        // Last night drained 3 %/h: the faster one counts.
        let window = BedtimeCheck.historyWindow(now: now, wake: wake)
        let night = (0...10).map {
            BatterySample(
                at: window.lowerBound.addingTimeInterval(Double($0) * 3600), percent: 90 - 3 * $0, charging: false)
        }
        let both = BedtimeCheck.overnightBatteryDrain(
            BedtimeCheckInputs(pump: pump(), batteryLog: night + recent), now: now, wake: wake)
        #expect(abs(both.perHour - 3.75) < 0.0001)
        guard
            case .batteryWillGoLow(_, _, _, _, let measured)? = report(pump(battery: 60), batteryLog: night + recent)
                .issues.first
        else {
            Issue.record("no battery issue")
            return
        }
        #expect(measured)
    }

    @Test func chargingAndTooLittleRecordedIsNoMeasurement() {
        let charging = (0...4).map {
            BatterySample(at: now.addingTimeInterval(-Double(4 - $0) * 3600), percent: 50 + $0, charging: $0 % 2 == 0)
        }
        #expect(
            !BedtimeCheck.overnightBatteryDrain(
                BedtimeCheckInputs(pump: pump(), batteryLog: charging), now: now, wake: wake
            ).measured)
        let short = [
            BatterySample(at: now.addingTimeInterval(-3600), percent: 60, charging: false),
            BatterySample(at: now, percent: 58, charging: false)
        ]
        #expect(
            !BedtimeCheck.overnightBatteryDrain(
                BedtimeCheckInputs(pump: pump(), batteryLog: short), now: now, wake: wake
            ).measured)
    }

    @Test func theLogKeepsChangesAndHalfHours() {
        func reading(_ p: Int, _ t: TimeInterval, charging: Bool? = false) -> Observed<PumpBattery> {
            observed(PumpBattery(percent: p, isCharging: charging), now.addingTimeInterval(t))
        }
        var log: [BatterySample] = []
        log = BatterySample.adding(reading(50, 0), to: log)
        log = BatterySample.adding(reading(50, 600), to: log)
        #expect(log.count == 1)
        log = BatterySample.adding(reading(50, 1800), to: log)
        log = BatterySample.adding(reading(49, 1900), to: log)
        log = BatterySample.adding(reading(49, 1950, charging: true), to: log)
        #expect(log.count == 4)
        // An older reading, and readings past the 48 h kept, go.
        log = BatterySample.adding(reading(10, 100), to: log)
        #expect(log.count == 4)
        log = BatterySample.adding(reading(80, 49 * 3600), to: log)
        #expect(log.map(\.percent) == [80])
    }

    @Test func aPumpOnItsChargerIsLeftAlone() {
        #expect(report(pump(battery: 10, charging: true)).issues.isEmpty)
        // Charging not said (a V1 battery reply) isn't taken as charging.
        #expect(report(pump(battery: 10, charging: nil)).issues == [.batteryLow(percent: 10, alertPercent: 25)])
    }

    // MARK: CGM

    @Test func aPumpAlertThatTheSensorIsEndingIsReported() {
        var p = pump()
        p.alerts = observed([PumpAlert(id: 22, kind: .cgmAlert, title: "Sensor expiring")], now)
        #expect(report(p).issues == [.sensorEnding(alertTitle: "Sensor expiring")])
        p.alerts = observed([PumpAlert(id: 2, kind: .cgmAlert, title: "Low")], now)
        #expect(report(p).issues.isEmpty)
    }

    @Test func aTenDaySensorEndingBeforeMorningIsReported() {
        var p = pump()
        p.cgmSessionActive = observed(true, now)
        let started = now.addingTimeInterval(-10 * 86400 + 5 * 3600)
        p.cgmSessionTimes = observed(PumpCGMSessionTimes(sensorStarted: started, lastCalibration: nil), now)
        #expect(report(p).issues == [.sensorEnds(at: started.addingTimeInterval(10 * 86400), known: false)])
        // Ending after the wake time, or already past ten days (a longer sensor), says nothing.
        p.cgmSessionTimes = observed(
            PumpCGMSessionTimes(sensorStarted: now.addingTimeInterval(-9 * 86400), lastCalibration: nil), now)
        #expect(report(p).issues.isEmpty)
        p.cgmSessionTimes = observed(
            PumpCGMSessionTimes(sensorStarted: now.addingTimeInterval(-11 * 86400), lastCalibration: nil), now)
        #expect(report(p).issues.isEmpty)
        // No session running: nothing.
        p.cgmSessionActive = observed(false, now)
        p.cgmSessionTimes = observed(PumpCGMSessionTimes(sensorStarted: started, lastCalibration: nil), now)
        #expect(report(p).issues.isEmpty)
    }

    @Test func theSessionsTimeLeftFromThePumpIsUsedWhereTConnectShowsIt() {
        var p = pump()
        p.cgmSessionActive = observed(true, now)
        // A G7 with 20 h left outside its grace period: its sensor expires in 8 h, at 5 am.
        p.cgmSession = observed(
            PumpCGMSession(
                sensor: .g7, secondsRemaining: 20 * 3600, durationSeconds: 864_000, gracePeriod: false,
                transmitterBattery: nil), now)
        #expect(report(p).issues == [.sensorEnds(at: Self.at(11, 5), known: true)])
        // Ending after the wake time: nothing, and the 10-day guess isn't used in its place.
        p.cgmSession?.value.secondsRemaining = 30 * 3600
        p.cgmSessionTimes = observed(
            PumpCGMSessionTimes(sensorStarted: now.addingTimeInterval(-10 * 86400 + 3600), lastCalibration: nil), now)
        #expect(report(p).issues.isEmpty)
    }

    /// The CGM status comes with the 10-minute settings reads: with the shortest pump-status window it stays
    /// current between them, as the Details rows do.
    @Test func theCGMSessionAgesOnTheSettingsReads() {
        var p = pump()
        let read = now.addingTimeInterval(-8 * 60)
        p.cgmSessionActive = observed(true, read)
        p.cgmSession = observed(
            PumpCGMSession(
                sensor: .g7, secondsRemaining: 20 * 3600, durationSeconds: 864_000, gracePeriod: false,
                transmitterBattery: nil), read)
        let inputs = BedtimeCheckInputs(pump: p, freshness: FreshnessThresholds(pumpStatusStaleAfter: 5 * 60))
        let r = BedtimeCheck.report(inputs, settings: .init(), now: now, wake: wake, calendar: Self.calendar)
        #expect(r.issues == [.sensorEnds(at: read.addingTimeInterval(8 * 3600), known: true)])
    }

    /// A session read before the sensor may have been changed predicts nothing: the check says it couldn't
    /// read it.
    @Test func aStaleCGMSessionIsNotUsed() {
        var p = pump()
        let old = now.addingTimeInterval(-3 * 3600)
        p.cgmSessionActive = observed(true, old)
        p.cgmSession = observed(
            PumpCGMSession(
                sensor: .g7, secondsRemaining: 20 * 3600, durationSeconds: 864_000, gracePeriod: false,
                transmitterBattery: nil), old)
        p.cgmSessionTimes = observed(
            PumpCGMSessionTimes(sensorStarted: now.addingTimeInterval(-10 * 86400 + 3600), lastCalibration: nil), old)
        #expect(report(p).issues == [.notRead(insulin: false, battery: false, cgm: true, since: old)])
        #expect(wording.line(report(p).issues[0]).contains("can’t check its CGM sensor"))
        // An old alert list counts only while the pump is connected.
        var q = pump()
        q.alerts = observed([PumpAlert(id: 22, kind: .cgmAlert, title: "Sensor expiring")], old)
        #expect(report(q).issues.isEmpty)
        q.link = .connected
        #expect(report(q).issues == [.sensorEnding(alertTitle: "Sensor expiring")])
    }

    @Test func aG6TransmitterBatteryExpiredIsReported() {
        var p = pump()
        p.cgmSession = observed(
            PumpCGMSession(
                sensor: .g6, secondsRemaining: 0, durationSeconds: 0, gracePeriod: false,
                transmitterBattery: .expired), now)
        #expect(report(p).issues == [.transmitterBattery(.expired)])
        p.cgmSession?.value.transmitterBattery = .ok
        #expect(report(p).issues.isEmpty)
    }

    @Test func autoOffShorterThanTheNightIsReported() {
        var p = pump()
        p.pumpSettings = observed(
            PumpUserSettings(lowInsulinThresholdUnits: 20, autoOffEnabled: true, autoOffHours: 8), now)
        #expect(report(p).issues == [.autoOff(hours: 8)])
        p.pumpSettings?.value.autoOffHours = 12
        #expect(report(p).issues.isEmpty)
        p.pumpSettings = observed(
            PumpUserSettings(lowInsulinThresholdUnits: 20, autoOffEnabled: false, autoOffHours: 5), now)
        #expect(report(p).issues.isEmpty)
        p.pumpSettings?.value.autoOffEnabled = true
        #expect(report(p, settings: BedtimeCheckSettings(checksAutoOff: false)).issues.isEmpty)
    }

    /// The pump's own alert setting comes before the level InsulinStatus reports.
    @Test func thePumpsLowInsulinSettingIsTheLowLevel() {
        var p = pump(units: 28, low: 20)
        p.pumpSettings = observed(
            PumpUserSettings(lowInsulinThresholdUnits: 30, autoOffEnabled: false, autoOffHours: 0), now)
        #expect(report(p).issues == [.insulinLow(units: 28, lowLevel: 30)])
    }

    @Test func theWakeTimeFollowsTonightsSleepSchedule() {
        // 2026-12-10 is a Thursday: bit 3.
        let schedules = [
            ControlIQSleepSchedule(enabled: true, days: 1 << 4, startMinutes: 23 * 60, endMinutes: 8 * 60),
            ControlIQSleepSchedule(enabled: true, days: 1 << 3, startMinutes: 22 * 60, endMinutes: 6 * 60 + 30)
        ]
        let s = BedtimeCheckSettings()
        #expect(s.resolved(sleepSchedules: schedules, now: now, calendar: Self.calendar).wakeMinutes == 390)
        // After midnight the night began the day before.
        #expect(s.resolved(sleepSchedules: schedules, now: Self.at(11, 2), calendar: Self.calendar).wakeMinutes == 390)
        // Friday evening: the first schedule.
        #expect(s.resolved(sleepSchedules: schedules, now: Self.at(11, 21), calendar: Self.calendar).wakeMinutes == 480)
        // Not followed, or none read: the wake time set.
        let own = BedtimeCheckSettings(wakeMinutes: 7 * 60, wakeFollowsSleepSchedule: false)
        #expect(own.resolved(sleepSchedules: schedules, now: now, calendar: Self.calendar).wakeMinutes == 420)
        #expect(s.resolved(sleepSchedules: nil, now: now, calendar: Self.calendar).wakeMinutes == 420)
    }

    // MARK: Settings

    @Test func aCheckTurnedOffLooksAtNothing() {
        var p = pump(units: 15, battery: 10)
        p.alerts = observed([PumpAlert(id: 22, kind: .cgmAlert, title: "Sensor expiring")], now)
        let off = BedtimeCheckSettings(checksInsulin: false, checksBattery: false, checksCGM: false)
        #expect(report(p, settings: off).issues.isEmpty)
        #expect(report(PumpState(), settings: off).issues.isEmpty)
    }

    @Test func settingsSurviveAndToleratePartialBlobs() throws {
        let s = BedtimeCheckSettings(
            triggers: [.time, .focus], bedtimeMinutes: 1410, wakeMinutes: 390, sendsAllClear: true)
        let back = try JSONDecoder().decode(BedtimeCheckSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
        let partial = try JSONDecoder().decode(
            BedtimeCheckSettings.self, from: Data(#"{"triggers":["time","later"],"wakeMinutes":"x"}"#.utf8))
        #expect(partial.triggers == [.time] && partial.wakeMinutes == 420 && partial.checksInsulin)
        #expect(!BedtimeCheckSettings().isOn)
    }

    @Test func severalIssuesShareOneNotification() {
        let issues: [BedtimeIssue] = [.cartridgeEmpty, .batteryLow(percent: 20, alertPercent: 25)]
        #expect(wording.title(issues) == "Before bed: 2 things")
        #expect(
            wording.line(.notRead(insulin: true, battery: true, cgm: true, since: nil)).contains(
                "its insulin, battery and CGM sensor"))
        #expect(wording.body(issues).split(separator: "\n").count == 2)
        #expect(
            BedtimeWording.couldNotCheckBody(BedtimeCheckSettings(checksCGM: false))
                == "faBolus couldn’t read your pump at bedtime. Check its insulin and battery before you sleep.")
    }

    /// The watch's screen shows only a few words a line, so it gets a short line per item: with the phone's
    /// sentences the first item filled the screen and the second never showed.
    @Test func theWatchGetsAShortLinePerItem() {
        let low = BedtimeIssue.insulinWillGoLow(units: 34, lowLevel: 30, at: Self.at(11, 2, 50), unitsPerHour: 1.2)
        let battery = BedtimeIssue.batteryWillGoLow(
            percent: 40, byWake: 23, alertPercent: 25, perHour: 2.1, measured: true)
        #expect(
            wording.watchBody([low, battery])
                == "Insulin low ~2:45\u{202F}AM: fill the cartridge\nBattery ~23% by morning: charge the pump")
        // Alone, under a title that already says what to do, it gives the facts only.
        #expect(wording.title([low]) == "Before bed: fill the cartridge")
        #expect(wording.watchBody([low]) == "~34 U left, low ~2:45\u{202F}AM")
        #expect(wording.watchBody([battery]) == "Battery 40%, ~23% by morning")
    }

    /// Every item's watch text stays short enough to share the screen with another.
    @Test func everyWatchLineIsShort() {
        let at = Self.at(11, 3, 10)
        let issues: [BedtimeIssue] = [
            .notRead(insulin: true, battery: true, cgm: true, since: Self.at(10, 19, 42)),
            .notRead(insulin: true, battery: false, since: nil), .cartridgeEmpty,
            .insulinLow(units: 28, lowLevel: 30), .insulinWillGoLow(units: 34, lowLevel: 30, at: at, unitsPerHour: 1),
            .insulinWillRunOut(units: 9, at: at, unitsPerHour: 1), .batteryLow(percent: 27, alertPercent: 25),
            .batteryWillGoLow(percent: 40, byWake: 23, alertPercent: 25, perHour: 2, measured: false),
            .sensorEnding(alertTitle: "Sensor expiring"), .sensorEnds(at: at, known: true),
            .sensorEnds(at: at, known: false), .transmitterBattery(.expired), .transmitterBattery(.error),
            .autoOff(hours: 12)
        ]
        for issue in issues {
            #expect(wording.watchLine(issue).count <= 45, "\(wording.watchLine(issue))")
            #expect(wording.watchFacts(issue).count <= 45, "\(wording.watchFacts(issue))")
            #expect(wording.watchLine(issue).count < wording.line(issue).count)
        }
        #expect(BedtimeWording.couldNotCheckWatchBody.count < 60)
    }
}

/// The check's one switch: on while something can start it, and off without forgetting what did.
@Suite struct BedtimeCheckSwitchTests {
    @Test func turningItOffKeepsWhatStartedIt() throws {
        var s = BedtimeCheckSettings(triggers: [.controlIQSleep, .focus])
        s.isOn = false
        #expect(s.triggers.isEmpty && !s.isOn)
        s = try JSONDecoder().decode(BedtimeCheckSettings.self, from: JSONEncoder().encode(s))
        s.isOn = true
        #expect(s.triggers == [.controlIQSleep, .focus])
    }

    @Test func theFirstTimeItStartsAtTheSetTime() {
        var s = BedtimeCheckSettings()
        s.isOn = true
        #expect(s.triggers == [.time])
        // Saying so again changes nothing.
        s.setTrigger(.focus, on: true)
        s.isOn = true
        #expect(s.triggers == [.time, .focus])
    }

    @Test func takingAwayTheLastTriggerTurnsItOff() {
        var s = BedtimeCheckSettings(triggers: [.focus, .time])
        s.setTrigger(.time, on: false)
        #expect(s.isOn)
        s.setTrigger(.focus, on: false)
        #expect(!s.isOn)
        s.setTrigger(.time, on: false)
        s.isOn = true
        #expect(s.triggers == [.focus])
    }
}
