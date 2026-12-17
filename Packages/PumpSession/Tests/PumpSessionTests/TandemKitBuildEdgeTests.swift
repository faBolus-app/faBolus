import Foundation
import TandemMessages
import Testing
@testable import PumpSession
@testable import faBolusCore

/// TandemKit builds a write only from values in its own ranges, and the session fails closed when it won't. Every
/// value faBolus's own checks let through must build, or a save the screen allowed would quietly not be sent: each
/// range's ends are tried here, as the session builds each request.
@Suite struct TandemKitBuildEdgeTests {
    @Test func theAlarmsBuildAtEveryEnd() {
        for units in [PumpAlertRules.lowInsulinRange.lowerBound, PumpAlertRules.lowInsulinRange.upperBound] {
            #expect(SetLowInsulinAlertRequest(insulinThreshold: units) != nil, "low insulin \(units) U")
        }
        for hours in [PumpAlertRules.autoOffHoursRange.lowerBound, PumpAlertRules.autoOffHoursRange.upperBound] {
            for enabled in [true, false] {
                let change = PumpAlarmsChange(lowInsulinUnits: 20, autoOffEnabled: enabled, autoOffHours: hours)
                #expect(change != nil)
                guard let change else { continue }
                #expect(
                    SetAutoOffAlertRequest(
                        enableAutoOff: change.autoOffEnabled, autoOffDuration: change.autoOffHours,
                        bitmask: change.autoOffChanges) != nil, "Auto-Off \(hours) h, on \(enabled)")
            }
        }
    }

    @Test(arguments: PumpGlucoseReminderKind.allCases)
    func everyGlucoseReminderBuildsAtEveryEnd(_ kind: PumpGlucoseReminderKind) {
        let thresholds: [Int?] = kind.thresholdRange.map { [$0.lowerBound, $0.upperBound] } ?? [nil]
        for minutes in [kind.minutesRange.lowerBound, kind.minutesRange.upperBound] {
            for threshold in thresholds {
                for enabled in [true, false] {
                    guard
                        let change = PumpGlucoseReminderChange(
                            kind: kind, enabled: enabled, thresholdMgdl: threshold, minutes: minutes, current: nil)
                    else {
                        Issue.record("faBolus refused \(kind) at \(minutes) min, \(String(describing: threshold))")
                        continue
                    }
                    #expect(
                        SetBgReminderRequest(
                            reminderType: change.kind.rawValue, enabledBGReminder: change.enabled,
                            reminderThreshold: change.thresholdMgdl, reminderMinutes: UInt32(change.minutes),
                            bitmask: change.changes) != nil,
                        "\(kind) at \(minutes) min, \(String(describing: threshold))")
                }
            }
        }
    }

    @Test func everyMealReminderBuildsAtEveryEnd() {
        let window = PumpAlertRules.mealWindowMinutesRange
        let windows = [window.lowerBound, window.upperBound]
        for index in 0..<PumpAlertRules.mealReminderCount {
            for start in [0, 1439] {
                for minutes in windows {
                    for (enabled, days) in [(true, 1), (true, PumpAlertRules.everyDay), (false, 0)] {
                        guard
                            let change = PumpMealReminderChange(
                                index: index, enabled: enabled, startMinute: start, minutes: minutes, days: days,
                                current: nil)
                        else {
                            Issue.record("faBolus refused meal reminder \(index) at \(start)+\(minutes)")
                            continue
                        }
                        #expect(
                            SetMissedMealBolusReminderRequest(
                                reminderIndex: change.index, enabledReminder: change.enabled,
                                startTime: change.startMinute, endTime: change.endMinute, selectedDays: change.days,
                                bitmask: change.changes) != nil,
                            "meal reminder \(index) at \(start)+\(minutes), days \(days)")
                    }
                }
            }
        }
    }

    @Test func theSiteReminderBuildsAtEveryEnd() {
        let range = PumpAlertRules.siteChangeDaysRange
        for days in [range.lowerBound, range.upperBound] {
            for minute in [0, 1439] {
                guard let change = PumpSiteReminderChange(enabled: true, days: days, minuteOfDay: minute) else {
                    Issue.record("faBolus refused the site reminder at \(days) d, \(minute)")
                    continue
                }
                #expect(
                    SetSiteChangeReminderRequest(
                        enable: change.enabled, dayCount: change.days,
                        timeOfDayMinutes: UInt32(change.minuteOfDay), bitmask: change.changes) != nil,
                    "site reminder \(days) d at \(minute)")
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

    @Test func theNoReadingsAlertBuildsAtEveryEnd() {
        let range = PumpCGMAlertRules.outOfRangeMinutesRange
        for minutes in [range.lowerBound, range.upperBound] {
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
            #expect(PumpSession.request(for: write) != nil, "\(write)")
        }
    }
}
