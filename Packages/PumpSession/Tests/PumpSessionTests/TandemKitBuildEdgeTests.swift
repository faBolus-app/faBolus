import Foundation
import TandemMessages
import Testing
@testable import PumpSession
@testable import faBolusCore

/// TandemKit builds a write only from values in its own ranges, and the session fails closed when it won't. Every
/// value faBolus's own checks let through must build, or a save the screen allowed would quietly not be sent. The
/// alert and reminder ranges are small, so every value is tried, and the bytes are checked too: a request that
/// builds but carries another value (minutes for hours, a clamped level) would pass a check that it merely exists.
/// Sampled only: a meal reminder's start, a temp rate's duration and a sleep schedule's times, at their ends and
/// between, as every pair of them would be over a million builds.
@Suite struct TandemKitBuildEdgeTests {
    private static func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)] }
    private static func le32(_ value: Int) -> [UInt8] { le16(value) + le16(value >> 16) }

    /// Each end of a calibration faBolus allows builds whole, with its value and flag: a calibration TandemKit
    /// won't build is sent as nothing.
    @Test func aCalibrationBuildsAtEveryEnd() {
        for mgdl in [CalculatorGlucose.minimum, CalculatorGlucose.maximum] {
            #expect(CGMCalibration.isValid(mgdl: mgdl))
            guard let request = PumpSession.calibrationRequest(mgdl: mgdl, uptime: UInt32.max) else {
                Issue.record("\(mgdl) mg/dL didn't build")
                continue
            }
            #expect(request.cargo.count == RemoteBgEntryRequest.props.size, "\(mgdl) mg/dL")
            #expect(request.bg == mgdl && request.useForCgmCalibration, "\(mgdl) mg/dL")
        }
    }

    @Test func everyLowInsulinLevelBuildsAsItself() {
        for units in PumpAlertRules.lowInsulinRange {
            let request = SetLowInsulinAlertRequest(insulinThreshold: units)
            #expect(request?.cargo == [UInt8(units)], "low insulin \(units) U")
        }
    }

    /// Auto-Off stops insulin when it fires, so its duration must reach the pump in hours, as faBolus offers it.
    @Test func everyAutoOffTimeBuildsInHours() {
        for hours in PumpAlertRules.autoOffHoursRange {
            for enabled in [true, false] {
                guard let change = PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: enabled, autoOffHours: hours)
                else {
                    Issue.record("faBolus refused Auto-Off at \(hours) h")
                    continue
                }
                let request = SetAutoOffAlertRequest(
                    enableAutoOff: change.autoOffEnabled, autoOffDuration: change.autoOffHours,
                    bitmask: change.autoOffChanges)
                #expect(request?.autoOffDuration == hours, "Auto-Off \(hours) h, on \(enabled)")
                #expect(
                    request?.cargo == [enabled ? 1 : 0] + Self.le16(hours) + [0x03],
                    "Auto-Off \(hours) h, on \(enabled)")
            }
        }
        // Past either end faBolus refuses, and so does TandemKit.
        for hours in [PumpAlertRules.autoOffHoursRange.lowerBound - 1, PumpAlertRules.autoOffHoursRange.upperBound + 1]
        {
            #expect(PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: true, autoOffHours: hours) == nil)
            #expect(SetAutoOffAlertRequest(enableAutoOff: true, autoOffDuration: hours, bitmask: 3) == nil)
        }
    }

    @Test(arguments: PumpGlucoseReminderKind.allCases)
    func everyGlucoseReminderBuildsAsItself(_ kind: PumpGlucoseReminderKind) {
        let thresholds: [Int?] = kind.thresholdRange.map { range in range.map { Optional($0) } } ?? [nil]
        for minutes in kind.minutesRange {
            for threshold in thresholds {
                for enabled in [true, false] {
                    let label = "\(kind) at \(minutes) min, \(String(describing: threshold))"
                    guard
                        let change = PumpGlucoseReminderChange(
                            kind: kind, enabled: enabled, thresholdMgdl: threshold, minutes: minutes, current: nil)
                    else {
                        Issue.record("faBolus refused \(label)")
                        continue
                    }
                    let request = SetBgReminderRequest(
                        reminderType: change.kind.rawValue, enabledBGReminder: change.enabled,
                        reminderThreshold: change.thresholdMgdl, reminderMinutes: UInt32(change.minutes),
                        bitmask: change.changes)
                    let expected: [UInt8] =
                        [UInt8(kind.rawValue), enabled ? 1 : 0] + Self.le16(threshold ?? 0) + Self.le32(minutes)
                        + [UInt8(change.changes)]
                    #expect(request?.cargo == expected, "\(label)")
                }
            }
        }
    }

    @Test func everyMealReminderWindowBuildsAsItself() {
        for index in 0..<PumpAlertRules.mealReminderCount {
            for start in [0, 12 * 60, 1439] {
                for minutes in PumpAlertRules.mealWindowMinutesRange {
                    for (enabled, days) in [(true, 1), (true, PumpAlertRules.everyDay), (false, 0)] {
                        let label = "meal reminder \(index) at \(start)+\(minutes), days \(days)"
                        guard
                            let change = PumpMealReminderChange(
                                index: index, enabled: enabled, startMinute: start, minutes: minutes, days: days,
                                current: nil)
                        else {
                            Issue.record("faBolus refused \(label)")
                            continue
                        }
                        let request = SetMissedMealBolusReminderRequest(
                            reminderIndex: change.index, enabledReminder: change.enabled,
                            startTime: change.startMinute, endTime: change.endMinute, selectedDays: change.days,
                            bitmask: change.changes)
                        let expected: [UInt8] =
                            [UInt8(index), enabled ? 1 : 0] + Self.le16(start) + Self.le16((start + minutes) % 1440)
                            + [UInt8(days), UInt8(change.changes)]
                        #expect(request?.cargo == expected, "\(label)")
                    }
                }
            }
        }
    }

    @Test func everySiteReminderBuildsAsItself() {
        for days in PumpAlertRules.siteChangeDaysRange {
            for minute in 0..<1440 {
                for enabled in [true, false] {
                    guard let change = PumpSiteReminderChange(enabled: enabled, days: days, minuteOfDay: minute)
                    else {
                        Issue.record("faBolus refused the site reminder at \(days) d, \(minute)")
                        continue
                    }
                    let request = SetSiteChangeReminderRequest(
                        enable: change.enabled, dayCount: change.days, timeOfDayMinutes: UInt32(change.minuteOfDay),
                        bitmask: change.changes)
                    #expect(
                        request?.cargo == [enabled ? 1 : 0, UInt8(days)] + Self.le32(minute) + [0x07],
                        "site reminder \(days) d at \(minute)")
                }
            }
        }
    }

    /// Every percent a temp rate may ask for, at the shortest, an hour and the longest, built as the session
    /// builds it.
    @Test func everyTempRateBuilds() {
        let durations = [TempBasal.minutesRange.lowerBound, 60, TempBasal.minutesRange.upperBound]
        for percent in TempBasal.percentRange {
            for minutes in durations where TempBasal.canStart(percent: percent, minutes: minutes) {
                let request = try? SetTempRateRequest(minutes: minutes, percent: percent)
                #expect(request != nil, "temp rate \(percent) % for \(minutes) min")
            }
        }
    }

    @Test func everyCannulaFillBuilds() {
        for tenths in 1...10 {
            let units = Double(tenths) / 10
            guard let milliunits = CannulaFill.milliunits(units) else {
                Issue.record("faBolus refused a cannula fill of \(units) U")
                continue
            }
            let request = try? FillCannulaRequest(primeSize: milliunits)
            #expect(request?.primeSize == milliunits, "cannula fill \(units) U")
        }
    }

    @Test func everySleepScheduleBuilds() {
        let mask: SetSleepScheduleRequest.ChangeMask = [.enabled, .activeDays, .startTime, .endTime]
        for slot in SleepSchedules.slots {
            for start in [0, 22 * 60, 1439] {
                for end in [0, 7 * 60, 1439] {
                    for (enabled, days) in [(true, 1), (true, SleepSchedules.everyDay), (false, 0)] {
                        let request = SetSleepScheduleRequest(
                            slot: slot, enabled: enabled, activeDays: days, startMinutes: start, endMinutes: end,
                            changes: mask)
                        #expect(request != nil, "sleep schedule \(slot) \(start)-\(end), days \(days)")
                    }
                }
            }
        }
    }

    /// Each edit of a slot as the session sends it: only what differs from the slot read is marked, a slot turned off
    /// keeping its days, and the bytes carry the edit whole.
    @Test func everySleepScheduleEditBuildsWithItsOwnMask() {
        let read = ControlIQSleepSchedule(enabled: true, days: 0x1F, startMinutes: 22 * 60, endMinutes: 7 * 60)
        for enabled in [true, false] {
            for days in [0x1F, SleepSchedules.everyDay, 1] {
                for start in [22 * 60, 0, 1439] {
                    for end in [7 * 60, 1] {
                        let edit = ControlIQSleepSchedule(
                            enabled: enabled, days: days, startMinutes: start, endMinutes: end)
                        let changes = SleepSchedules.changes(from: read, to: edit)
                        guard !changes.isEmpty else { continue }
                        var mask: UInt8 = 0x01
                        if changes.contains(.enabled) { mask |= 0x02 }
                        if changes.contains(.days) { mask |= 0x04 }
                        if changes.contains(.start) { mask |= 0x08 }
                        if changes.contains(.end) { mask |= 0x10 }
                        let request = PumpSession.sleepScheduleRequest(slot: 1, from: read, to: edit)
                        let expected: [UInt8] =
                            [1, enabled ? 1 : 0, UInt8(days)] + Self.le16(start) + Self.le16(end) + [mask]
                        #expect(request?.cargo == expected, "\(edit)")
                    }
                }
            }
        }
    }

    @Test(arguments: PumpCGMGlucoseAlertKind.allCases)
    func everyCGMGlucoseAlertBuildsAtEveryEnd(_ kind: PumpCGMGlucoseAlertKind) {
        for threshold in [kind.thresholdRange.lowerBound, kind.thresholdRange.upperBound] {
            for repeatMinutes in PumpCGMAlertRules.repeatChoices {
                for enabled in [true, false] {
                    guard
                        let change = PumpCGMGlucoseAlertChange(
                            kind: kind, enabled: enabled, thresholdMgdl: threshold, repeatMinutes: repeatMinutes,
                            current: nil)
                    else {
                        Issue.record("faBolus refused the \(kind) alert at \(threshold), repeat \(repeatMinutes)")
                        continue
                    }
                    #expect(
                        CgmHighLowAlertRequest(
                            alertType: change.kind.rawValue, threshold: change.thresholdMgdl,
                            repeatDurationMinutes: change.repeatMinutes, enableAlert: change.enabled,
                            bitmask: change.changes) != nil,
                        "\(kind) alert at \(threshold), repeat \(repeatMinutes)")
                }
            }
        }
    }

    /// A 90-minute repeat the pump holds goes back as it is, unmarked, on a save of another field.
    @Test(arguments: PumpCGMGlucoseAlertKind.allCases)
    func aHeldNinetyMinuteRepeatBuilds(_ kind: PumpCGMGlucoseAlertKind) {
        let held = PumpCGMGlucoseAlert(enabled: true, thresholdMgdl: kind.defaultMgdl, repeatMinutes: 90)
        let current = PumpCGMGlucoseAlerts(high: held, low: held)
        guard
            let change = PumpCGMGlucoseAlertChange(
                kind: kind, enabled: false, thresholdMgdl: kind.defaultMgdl, repeatMinutes: 90, current: current)
        else {
            Issue.record("faBolus refused the \(kind) alert turned off with a held 90")
            return
        }
        let request = CgmHighLowAlertRequest(
            alertType: change.kind.rawValue, threshold: change.thresholdMgdl,
            repeatDurationMinutes: change.repeatMinutes, enableAlert: change.enabled, bitmask: change.changes)
        #expect(request?.repeatDurationMinutes == 90 && request?.bitmask == 0x01)
    }

    @Test(arguments: PumpCGMRateAlertKind.allCases)
    func everyCGMRateAlertBuilds(_ kind: PumpCGMRateAlertKind) {
        for rate in PumpCGMAlertRules.rateChoices {
            for enabled in [true, false] {
                guard
                    let change = PumpCGMRateAlertChange(kind: kind, enabled: enabled, mgdlPerMinute: rate, current: nil)
                else {
                    Issue.record("faBolus refused the \(kind) alert at \(rate)")
                    continue
                }
                #expect(
                    CgmRiseFallAlertRequest(
                        alertType: change.kind.rawValue, enable: change.enabled, mgPerDl: change.mgdlPerMinute,
                        bitmask: change.changes) != nil, "\(kind) alert at \(rate)")
            }
        }
    }

    /// The wait is picked to the minute, so every minute from 20 to 200 is tried.
    @Test func theNoReadingsAlertBuildsAtEveryMinute() {
        for minutes in PumpCGMAlertRules.outOfRangeMinutesRange {
            for enabled in [true, false] {
                guard let change = PumpCGMOutOfRangeChange(enabled: enabled, minutes: minutes, current: nil) else {
                    Issue.record("faBolus refused the no readings alert at \(minutes), on \(enabled)")
                    continue
                }
                #expect(
                    CgmOutOfRangeAlertRequest(
                        enable: change.enabled, alertDelay: change.minutes, bitmask: change.changes) != nil,
                    "no readings alert at \(minutes), on \(enabled)")
            }
        }
    }

    /// The delivery limits at the ends faBolus's checks allow, and just past them, where faBolus refuses first.
    @Test func theDeliveryLimitsBuildAtEveryEnd() {
        let bolus = DeliveryLimits.maxBolusUnitsRange
        for units in [bolus.lowerBound, bolus.upperBound] {
            #expect(DeliveryLimits.check(DeliveryLimitsChange(maxBolusUnits: units), profiles: nil) == nil)
            #expect(PumpSession.maxBolusLimitRequest(units: units)?.cargo.count == 2, "max bolus \(units) U")
        }
        let basal = DeliveryLimits.basalLimitMilliunitsRange
        for milliunits in [basal.lowerBound, basal.upperBound] {
            #expect(DeliveryLimits.check(DeliveryLimitsChange(basalLimitMilliunits: milliunits), profiles: []) == nil)
            #expect(PumpSession.basalLimitRequest(milliunits: milliunits)?.cargo.count == 4, "basal \(milliunits)")
        }
        #expect(PumpSession.maxBolusLimitRequest(units: bolus.lowerBound - 1) == nil)
        #expect(PumpSession.maxBolusLimitRequest(units: bolus.upperBound + 1) == nil)
        #expect(PumpSession.basalLimitRequest(milliunits: basal.lowerBound - 1) == nil)
        #expect(PumpSession.basalLimitRequest(milliunits: basal.upperBound + 1) == nil)
        #expect(PumpSession.basalLimitRequest(milliunits: -1) == nil)
    }

    /// Control-IQ's settings with each value at the ends faBolus's checks allow, under every mask a save can name,
    /// turning on and off; and just past the ends, where faBolus refuses first.
    @Test func theControlIQSettingsBuildAtEveryEnd() {
        let complete = PersonalProfile(
            profileID: 1, slot: 0, name: "", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [
                .init(startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 10, targetMgdl: 110, insulinSensitivity: 40)
            ])
        let masks: [ControlIQSettingsChange.Fields] = [
            .enabled, .weight, .totalDailyInsulin, [.weight, .totalDailyInsulin], .all
        ]
        let weights = ControlIQ.weightPoundsRange, totals = ControlIQ.totalDailyInsulinRange
        for weight in [weights.lowerBound, weights.upperBound] {
            for total in [totals.lowerBound, totals.upperBound] {
                for changes in masks {
                    for enabled in [true, false] {
                        let change = ControlIQSettingsChange(
                            enabled: enabled, weightPounds: weight, totalDailyInsulinUnits: total, changes: changes)
                        #expect(ControlIQ.check(change, profiles: [complete]) == nil)
                        #expect(
                            PumpSession.controlIQSettingsRequest(change)?.cargo.count == 6,
                            "\(weight) lb, \(total) U, mask \(changes.rawValue), on \(enabled)")
                    }
                }
            }
        }
        // A turn-off over a pump that holds neither value sends both as 0, unnamed, as TandemKit lets it.
        let off = ControlIQSettingsChange(
            turningOff: ControlIQSettings(enabled: true, weight: 0, weightUnitRaw: 0, totalDailyInsulin: 0))
        #expect(ControlIQ.check(off, profiles: nil) == nil)
        #expect(PumpSession.controlIQSettingsRequest(off)?.cargo == [0, 0, 0, 1, 0, 1])
        for (weight, total) in [(19, 5), (441, 5), (20, 4), (20, 201)] {
            let change = ControlIQSettingsChange(
                enabled: true, weightPounds: weight, totalDailyInsulinUnits: total, changes: .all)
            #expect(ControlIQ.check(change, profiles: [complete]) != nil)
            #expect(PumpSession.controlIQSettingsRequest(change) == nil, "\(weight) lb, \(total) U")
        }
        // A value the mask leaves out goes as the pump reported it: 0 builds under every mask that leaves it out,
        // turning off or changing the other value; one that is neither 0 nor in range is refused by faBolus first
        // and never built.
        let unnamed: [(weight: Int, total: Int, changes: ControlIQSettingsChange.Fields)] = [
            (0, 40, .enabled), (150, 0, .enabled), (0, 0, .enabled), (0, 40, .totalDailyInsulin),
            (150, 0, .weight), (0, 0, [])
        ]
        for value in unnamed where !value.changes.isEmpty {
            let change = ControlIQSettingsChange(
                enabled: false, weightPounds: value.weight, totalDailyInsulinUnits: value.total, changes: value.changes)
            #expect(ControlIQ.check(change, profiles: nil) == nil)
            #expect(
                PumpSession.controlIQSettingsRequest(change)?.cargo.count == 6,
                "\(value.weight) lb, \(value.total) U, mask \(value.changes.rawValue)")
        }
        let outside: [(weight: Int, total: Int, changes: ControlIQSettingsChange.Fields)] = [
            (19, 40, .enabled), (441, 40, .totalDailyInsulin), (1_500, 40, .enabled), (150, 4, .enabled),
            (150, 201, .weight), (150, 255, .enabled)
        ]
        for value in outside {
            let change = ControlIQSettingsChange(
                enabled: false, weightPounds: value.weight, totalDailyInsulinUnits: value.total, changes: value.changes)
            #expect(ControlIQ.check(change, profiles: nil) == .pumpValueOutOfRange)
            #expect(
                PumpSession.controlIQSettingsRequest(change) == nil,
                "\(value.weight) lb, \(value.total) U, mask \(value.changes.rawValue)")
        }
    }

    /// The quick bolus settings with every step faBolus offers, in units and grams, on and off, under every mask a
    /// save can name; faBolus offers exactly the steps TandemKit builds. Any other step, chosen or held by the pump
    /// and left alone, is refused by faBolus first and builds nothing.
    @Test func theQuickBolusSettingsBuildAtEveryChoice() {
        #expect(Set(QuickBolus.unitsChoicesMilliunits) == SetQuickBolusSettingsRequest.unitsIncrementsMilliunits)
        #expect(Set(QuickBolus.carbsChoicesMilligrams) == SetQuickBolusSettingsRequest.carbsIncrementsMilligrams)
        let withRatio = PersonalProfile(
            profileID: 1, slot: 0, name: "", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [
                .init(startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 10, targetMgdl: nil, insulinSensitivity: nil)
            ])
        for units in QuickBolus.unitsChoicesMilliunits {
            for carbs in QuickBolus.carbsChoicesMilligrams {
                for increment in QuickBolusIncrement.allCases {
                    for enabled in [true, false] {
                        for mask in UInt8(1)...0x0F {
                            let change = QuickBolusChange(
                                enabled: enabled, increment: increment, unitsIncrementMilliunits: units,
                                carbsIncrementMilligrams: carbs, changes: QuickBolusChange.Fields(rawValue: mask))
                            #expect(QuickBolus.check(change, profiles: [withRatio], pumpMinute: 0) == nil)
                            #expect(
                                PumpSession.quickBolusRequest(change)?.cargo.count == 7,
                                "\(units) mU, \(carbs) mg, \(increment), on \(enabled), mask \(mask)")
                        }
                    }
                }
            }
        }
        let otherUnits = [0, 100, 250, 499, 501, 750, 999, 1500, 3000, 4999, 5001, 10_000, 0x1_0000]
        let otherCarbs = [0, 1000, 1999, 2001, 3000, 4999, 7500, 12_000, 14_999, 15_001, 20_000, 0x1_0000]
        let steps =
            otherUnits.map { (units: $0, carbs: 2000, field: QuickBolusIncrement.units) }
            + otherCarbs.map { (units: 500, carbs: $0, field: QuickBolusIncrement.grams) }
        for step in steps {
            let named: QuickBolusChange.Fields = step.field == .units ? .unitsStep : .carbsStep
            let chosen = QuickBolusChange(
                enabled: true, increment: step.field, unitsIncrementMilliunits: step.units,
                carbsIncrementMilligrams: step.carbs, changes: [.enabled, named])
            #expect(QuickBolus.check(chosen, profiles: nil, pumpMinute: nil) == .stepNotOffered)
            #expect(PumpSession.quickBolusRequest(chosen) == nil, "\(step.units) mU, \(step.carbs) mg, chosen")
            let held = QuickBolusChange(
                enabled: true, increment: .units, unitsIncrementMilliunits: step.units,
                carbsIncrementMilligrams: step.carbs, changes: .enabled)
            #expect(QuickBolus.check(held, profiles: nil, pumpMinute: nil) == .stepHeld(step.field))
            #expect(PumpSession.quickBolusRequest(held) == nil, "\(step.units) mU, \(step.carbs) mg, held")
        }
    }

    /// Every profile write, with each value at the ends faBolus's checks allow.
    @Test func everyProfileWriteBuildsAtEveryEnd() {
        let P = PersonalProfiles.self
        let lowest = ProfileSegmentValues(
            startMinute: 0, basalMilliunits: 0, carbRatioMilli: P.carbRatioMilliRange.lowerBound,
            targetMgdl: P.targetRange.lowerBound, correctionFactor: P.correctionFactorRange.lowerBound)
        let highest = ProfileSegmentValues(
            startMinute: 23 * 60 + 59, basalMilliunits: P.basalMilliunitsRange.upperBound,
            carbRatioMilli: P.carbRatioMilliRange.upperBound, targetMgdl: P.targetRange.upperBound,
            correctionFactor: P.correctionFactorRange.upperBound)
        let lowestBasal = ProfileSegmentValues(
            startMinute: 0, basalMilliunits: P.basalMilliunitsRange.lowerBound, carbRatioMilli: 1_000,
            targetMgdl: 110, correctionFactor: 50)
        let longestName = String(repeating: "W", count: P.nameMaxLength)
        let durations = [P.insulinDurationRange.lowerBound, P.insulinDurationRange.upperBound]
        let lastSlot = P.maxProfiles - 1
        var writes: [ProfileWrite] = []
        for values in [lowest, lowestBasal] {
            for duration in durations {
                for carbs in [true, false] {
                    writes.append(
                        .create(
                            name: longestName, firstSegment: values, insulinDurationMinutes: duration,
                            carbEntry: carbs))
                }
            }
        }
        writes += [
            .create(name: "A", firstSegment: lowest, insulinDurationMinutes: 300, carbEntry: true),
            .duplicate(sourceID: 1, name: longestName),
            .rename(profileID: 1, slot: 0, name: longestName),
            .rename(profileID: 9, slot: lastSlot, name: "A"),
            .delete(profileID: 9, slot: lastSlot),
            .activate(profileID: 9, slot: lastSlot)
        ]
        for values in [lowest, highest, lowestBasal] {
            for (index, operation) in [(0, ProfileSegmentOperation.add), (P.maxSegments - 1, .modify), (1, .delete)] {
                writes.append(
                    .segment(
                        profileID: 9, slot: lastSlot, index: index, operation: operation, values: values,
                        fields: [.basal, .carbRatio, .target, .correctionFactor, .startTime]))
            }
        }
        for duration in durations {
            writes.append(
                .bolusSettings(
                    profileID: 9, slot: lastSlot, insulinDurationMinutes: duration, carbEntry: false,
                    fields: [.insulinDuration, .carbEntry]))
        }
        for write in writes {
            #expect(PumpSession.valuesAllowed(write), "\(write)")
            #expect(PumpSession.request(for: write) != nil, "\(write)")
        }
    }

    /// Profile writes as the screens make them, which leave values out: a segment with only a basal (the rest
    /// sent as 0, their fields unmarked), a change marking only what differs, a deletion marking nothing, and a
    /// new profile with carbs off and only a basal.
    @Test func profileWritesBuildAsTheScreensMakeThem() {
        let profile = PersonalProfile(
            profileID: 9, slot: 1, name: "Weekend", insulinDurationMinutes: 300, carbEntryEnabled: false,
            segments: [
                InsulinDeliveryProfile.Segment(
                    startMinute: 0, basalUnitsPerHour: 1, carbRatio: 10, targetMgdl: 110, insulinSensitivity: 50),
                InsulinDeliveryProfile.Segment(
                    startMinute: 7 * 60, basalUnitsPerHour: 0.8, carbRatio: nil, targetMgdl: nil,
                    insulinSensitivity: nil)
            ])
        var draft = ProfileDraft(name: "Travel", active: profile)
        draft.carbEntryEnabled = false
        let changedTarget = ProfileSegmentValues(
            startMinute: 0, basalMilliunits: 1_000, carbRatioMilli: 10_000, targetMgdl: 120, correctionFactor: 50)
        let writes: [(String, ProfileWrite?)] = [
            (
                "a basal-only segment added",
                PersonalProfiles.segmentWrite(
                    ProfileSegmentValues(startMinute: 12 * 60, basalMilliunits: 500), index: nil, in: profile,
                    draft: nil)
            ),
            (
                "a basal-only segment changed",
                PersonalProfiles.segmentWrite(
                    ProfileSegmentValues(startMinute: 7 * 60, basalMilliunits: 900), index: 1, in: profile, draft: nil)
            ),
            (
                "only the target changed",
                PersonalProfiles.segmentWrite(changedTarget, index: 0, in: profile, draft: nil)
            ),
            ("a basal-only segment deleted", PersonalProfiles.segmentDeletion(index: 1, in: profile)),
            (
                "a new profile, carbs off, a zero basal only",
                PersonalProfiles.segmentWrite(
                    ProfileSegmentValues(startMinute: 0, basalMilliunits: 0), index: nil, in: nil, draft: draft)
            )
        ]
        for (label, write) in writes {
            guard let write else {
                Issue.record("faBolus made no write for \(label)")
                continue
            }
            #expect(PumpSession.valuesAllowed(write), "\(label)")
            #expect(PumpSession.request(for: write) != nil, "\(label)")
        }
    }

    /// A segment write marks only what it sets: a target changed over a segment read with a carb ratio marks no carb
    /// ratio, and a basal-only segment marks its basal and start alone.
    @Test func aSegmentWriteMarksOnlyWhatChanged() {
        let segments = [
            InsulinDeliveryProfile.Segment(
                startMinute: 0, basalUnitsPerHour: 0.8, carbRatio: 10, targetMgdl: 110, insulinSensitivity: 40)
        ]
        let profile = PersonalProfile(
            profileID: 1, slot: 1, name: "A", insulinDurationMinutes: 300, carbEntryEnabled: true, segments: segments)
        func fields(_ write: ProfileWrite?) -> ProfileSegmentFields? {
            guard case .segment(_, _, _, _, _, let fields, _)? = write else { return nil }
            return fields
        }
        var target = ProfileSegmentValues(segments[0])
        target.targetMgdl = 120
        #expect(fields(PersonalProfiles.segmentWrite(target, index: 0, in: profile, draft: nil)) == [.target])
        let added = ProfileSegmentValues(startMinute: 60, basalMilliunits: 900)
        #expect(
            fields(PersonalProfiles.segmentWrite(added, index: nil, in: profile, draft: nil)) == [.basal, .startTime])
    }

    /// TandemKit builds no CreateIDP or SetIDPSegment with a basal over 15 U/hr. faBolus refuses it first, so the
    /// edge is the same on both sides: 15000 mU/hr builds and is allowed, 15001 is neither.
    @Test func aBasalOver15UnitsAnHourBuildsNothing() {
        func segment(_ basal: Int) -> ProfileWrite {
            .segment(
                profileID: 1, slot: 1, index: 0, operation: .add,
                values: ProfileSegmentValues(startMinute: 60, basalMilliunits: basal), fields: [.basal, .startTime])
        }
        func create(_ basal: Int) -> ProfileWrite {
            .create(
                name: "A", firstSegment: ProfileSegmentValues(startMinute: 0, basalMilliunits: basal),
                insulinDurationMinutes: 300, carbEntry: false)
        }
        for write in [segment(15_000), create(15_000)] {
            #expect(PumpSession.valuesAllowed(write), "\(write)")
            #expect(PumpSession.request(for: write) != nil, "\(write)")
        }
        for write in [segment(15_001), create(15_001)] {
            #expect(!PumpSession.valuesAllowed(write), "\(write)")
            #expect(PumpSession.request(for: write) == nil, "\(write)")
        }
        #expect(PersonalProfiles.basalMilliunits("15") == 15_000)
        #expect(PersonalProfiles.basalMilliunits("15.001") == nil)
    }

    /// Every snooze length faBolus offers, as the session builds it.
    @Test func everySnoozeChoiceBuilds() {
        for minutes in PumpSoundRules.snoozeChoices {
            guard let change = PumpSnoozeChange(minutes: minutes, current: nil) else {
                Issue.record("faBolus refused a \(minutes)-minute snooze")
                continue
            }
            #expect(PumpSession.snoozeRequest(change)?.cargo.count == 2, "snooze \(minutes) min")
        }
    }

    /// Every sound faBolus offers for each kind, over every sound a pump can hold for the rest (sent back as it is),
    /// with every CGM sound offered or held, as the session builds it with the button and fill-tubing sounds.
    @Test func everySoundChoiceBuilds() {
        // 4 is a sound the pump calls unknown: it goes back as it is, unmarked.
        let held = PumpSoundOption.allCases.map(\.rawValue) + [4]
        for kept in held {
            let current = PumpSounds(quickBolus: kept, bolus: kept, reminders: kept, alerts: kept, alarms: kept)
            for category in PumpSoundCategory.allCases {
                for choice in PumpSoundRules.soundChoices {
                    var chosen = current
                    chosen[category] = choice
                    for currentCGM in PumpCGMSound.allCases {
                        for cgm in PumpSoundRules.cgmChoices + [currentCGM] {
                            guard
                                let change = PumpSoundsChange(
                                    sounds: chosen, cgm: cgm, current: current, currentCGM: currentCGM)
                            else { continue }
                            #expect(
                                PumpSession.soundsRequest(change) != nil,
                                "\(category) \(choice) over \(kept), CGM \(cgm) over \(currentCGM)")
                        }
                    }
                }
            }
        }
    }

    /// A held sound past the ones TandemKit knows builds nothing: the save fails closed rather than send it back.
    @Test func aHeldSoundPastTheKnownOnesBuildsNothing() throws {
        let current = PumpSounds(quickBolus: 5, bolus: 0, reminders: 0, alerts: 0, alarms: 0)
        var chosen = current
        chosen[.alarms] = PumpSoundOption.vibrate.rawValue
        let change = PumpSoundsChange(sounds: chosen, cgm: .normal, current: current, currentCGM: .normal)
        #expect(change.map { PumpSession.soundsRequest($0) == nil } != false)
    }

    /// Every sensor type faBolus offers, as the session builds it.
    @Test(arguments: CGMSensorChoice.allCases)
    func everySensorTypeBuilds(_ choice: CGMSensorChoice) {
        #expect(PumpSession.sensorTypeRequest(choice)?.cargo == [UInt8(choice.rawValue)], "\(choice)")
    }

    #if DEBUG
    /// Every test request faBolus lets through, at the ends of its ranges, is in the form TandemKit sends; the ones
    /// just past them, which faBolus refuses, TandemKit refuses too.
    @Test func everyTestRequestIsInTandemKitsForm() {
        let percents = DeveloperTestRequest.batteryPercentRange
        let delays = DeveloperTestRequest.delaySecondsRange
        for percent in [percents.lowerBound, percents.upperBound] {
            for delay in [delays.lowerBound, delays.upperBound] {
                guard let test = DeveloperTestRequest.batteryOverride(percent: percent, delaySeconds: delay) else {
                    Issue.record("faBolus refused a battery override at \(percent) %, \(delay) s")
                    continue
                }
                let request = PumpSession.testRequest(test)
                #expect(PumpSession.developerRequest(request, "test") != nil, "\(percent) %, \(delay) s")
            }
        }
        for type in [DeveloperTestRequest.testTypes.lowerBound, DeveloperTestRequest.testTypes.upperBound] {
            let max = UInt32.max
            guard let test = DeveloperTestRequest(parameters: [type, type == 1 ? 101 : max, max, max, max, max]) else {
                Issue.record("faBolus refused test \(type)")
                continue
            }
            #expect(PumpSession.developerRequest(PumpSession.testRequest(test), "test") != nil, "test \(type)")
        }
        #expect(DeveloperTestRequest.batteryOverride(percent: percents.upperBound + 1, delaySeconds: 0) == nil)
        for refused: [UInt32] in [[0, 0, 0, 0, 0, 0], [5, 0, 0, 0, 0, 0], [1, 102, 0, 0, 0, 0]] {
            #expect(DeveloperTestRequest(parameters: refused) == nil, "\(refused)")
            let request = SendTipsControlGenericTestRequest(
                param1: refused[0], param2: refused[1], param3: 0, param4: 0, param5: 0, param6: 0)
            #expect(PumpSession.developerRequest(request, "test") == nil, "\(refused)")
        }
    }

    /// The factory reset as the session builds it, for any serial, is in TandemKit's form.
    @Test func everyFactoryResetIsInTandemKitsForm() {
        for serial: UInt32 in [0, 1693, .max] {
            #expect(PumpSession.developerRequest(FactoryResetBRequest(serialNumber: serial), "reset") != nil)
        }
        #expect(PumpSession.developerRequest(ActivateShelfModeRequest(), "shelf") != nil)
    }
    #endif
}
