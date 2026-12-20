import Foundation
import Testing
@testable import faBolusCore

/// The personal profiles screens' rules: Tandem's Mobi app's names, ranges and Control-IQ rules, its order of
/// checks before a segment save, and the change masks each write carries. Values convert by rounding, never by
/// truncating as Tandem's app does.
@Suite struct PersonalProfilesTests {
    private func segment(
        _ minute: Int, basal: Double? = 0.8, carbRatio: Double? = 10, target: Int? = 110, isf: Int? = 40
    ) -> InsulinDeliveryProfile.Segment {
        .init(
            startMinute: minute, basalUnitsPerHour: basal, carbRatio: carbRatio, targetMgdl: target,
            insulinSensitivity: isf)
    }

    private func profile(
        slot: Int = 1, carbs: Bool = true, segments: [InsulinDeliveryProfile.Segment]? = nil
    ) -> PersonalProfile {
        PersonalProfile(
            profileID: 4, slot: slot, name: "Weekend", insulinDurationMinutes: 300, carbEntryEnabled: carbs,
            segments: segments ?? [segment(0)])
    }

    @Test func namesKeepWhatTandemsAppLetsThrough() {
        #expect(PersonalProfiles.filteredName("  Work  day!") == "Work day")
        #expect(PersonalProfiles.filteredName("Ünïcode 2") == "ncode 2")
        #expect(PersonalProfiles.filteredName("abcdefghijklmnopqrstu") == "abcdefghijklmnop")
        #expect(PersonalProfiles.savedName("Sick day ") == "Sick day")
        #expect(PersonalProfiles.nameProblem("   ", original: nil, existing: []) == .empty)
        #expect(PersonalProfiles.nameProblem("Weekend ", original: "Weekend", existing: ["Weekend"]) == .unchanged)
        #expect(PersonalProfiles.nameProblem("Weekday", original: nil, existing: ["Weekday"]) == .taken)
        // The check is exact, as Tandem's app makes it.
        #expect(PersonalProfiles.nameProblem("weekday", original: nil, existing: ["Weekday"]) == nil)
    }

    /// Typed values become the pump's units on their digits: 0.251 U/hr is 251 mU/hr and 16.3 g is 16 300, where
    /// Tandem's app's float math sends 250 and 16 299.
    @Test func valuesConvertWithoutLosingAThousandth() {
        #expect(PersonalProfiles.basalMilliunits("0.251") == 251)
        #expect(PersonalProfiles.basalMilliunits("15") == 15_000)
        #expect(PersonalProfiles.basalMilliunits("0") == 0)
        #expect(PersonalProfiles.basalMilliunits("0,5") == 500)
        #expect(PersonalProfiles.basalMilliunits("0.05") == nil, "under 0.1 but not 0")
        #expect(PersonalProfiles.basalMilliunits("15.001") == nil)
        #expect(PersonalProfiles.basalMilliunits("0.1255") == nil, "four decimals")
        #expect(PersonalProfiles.carbRatioMilli("9.5") == 9_500)
        #expect(PersonalProfiles.carbRatioMilli("16") == 16_000)
        #expect(PersonalProfiles.carbRatioMilli("16.3") == nil, "whole numbers from 10")
        #expect(PersonalProfiles.carbRatioMilli("0.9") == nil)
        #expect(PersonalProfiles.carbRatioMilli("301") == nil)
        #expect(PersonalProfiles.correctionFactor("600", unit: .mgdl) == 600)
        #expect(PersonalProfiles.correctionFactor("0", unit: .mgdl) == nil)
        #expect(PersonalProfiles.targetChoices.first == 70 && PersonalProfiles.targetChoices.last == 250)
        #expect(ProfileSegmentValues(segment(0, basal: 0.251, carbRatio: 16.3)).carbRatioMilli == 16_300)
        #expect(ProfileSegmentValues(segment(0, basal: 0.251)).basalMilliunits == 251)
        #expect(PersonalProfiles.basalText(800) == "0.8" && PersonalProfiles.basalText(1_250) == "1.25")
        #expect(PersonalProfiles.carbRatioText(9_500) == "9.5" && PersonalProfiles.carbRatioText(16_000) == "16")
    }

    @Test func totalDailyBasalRunsEachSegmentUntilTheNext() {
        let p = profile(segments: [segment(6 * 60, basal: 1.0), segment(0, basal: 0.5)])
        #expect(p.totalDailyBasalUnits == 0.5 * 6 + 1.0 * 18)
        #expect(profile(segments: [segment(0, basal: nil)]).totalDailyBasalUnits == nil)
        #expect(p.segmentsByStart.map(\.index) == [1, 0])
    }

    /// Tandem's order: basal (and carb ratio with carbs on) first, then the basal limit, then the start time.
    @Test func aSegmentIsCheckedInTandemsOrder() {
        let p = profile(segments: [segment(0), segment(8 * 60)])
        func check(_ values: ProfileSegmentValues, index: Int? = nil, carbs: Bool = true, limit: Int? = 2_000)
            -> PersonalProfiles.SegmentCheck
        {
            PersonalProfiles.check(values, index: index, in: p, carbEntry: carbs, basalLimitMilliunits: limit)
        }
        #expect(
            check(ProfileSegmentValues(startMinute: 60, carbRatioMilli: 10_000))
                == .refused(.basalRequired(carbRatioToo: true)))
        #expect(
            check(ProfileSegmentValues(startMinute: 60, basalMilliunits: 800))
                == .refused(.basalRequired(carbRatioToo: true)))
        #expect(check(ProfileSegmentValues(startMinute: 60, basalMilliunits: 800), carbs: false) == .ask([]))
        #expect(
            check(ProfileSegmentValues(startMinute: 8 * 60, basalMilliunits: 2_500, carbRatioMilli: 10_000))
                == .refused(.basalAboveLimit(limitMilliunits: 2_000)))
        #expect(
            check(ProfileSegmentValues(startMinute: 8 * 60, basalMilliunits: 900, carbRatioMilli: 10_000))
                == .refused(.startTimeTaken))
        // The segment being changed may keep its own start time.
        #expect(
            check(
                ProfileSegmentValues(
                    startMinute: 8 * 60, basalMilliunits: 900, carbRatioMilli: 10_000, targetMgdl: 110,
                    correctionFactor: 40), index: 1) == .ask([]))
    }

    @Test func theScreenAsksBeforeSomeSaves() {
        let p = profile(segments: [segment(0)])
        let targetOnly = ProfileSegmentValues(
            startMinute: 120, basalMilliunits: 0, carbRatioMilli: 10_000, targetMgdl: 110)
        #expect(
            PersonalProfiles.check(targetOnly, index: nil, in: p, carbEntry: true, basalLimitMilliunits: nil)
                == .ask([.correctionFactorMissing, .zeroBasal]))
        let emptied = ProfileSegmentValues(startMinute: 0, basalMilliunits: 800, carbRatioMilli: 10_000)
        #expect(
            PersonalProfiles.check(emptied, index: 0, in: p, carbEntry: true, basalLimitMilliunits: nil)
                == .refused(.cannotEmpty))
    }

    @Test func aNewProfilesFirstSegmentStartsAtMidnightAndCreatesIt() {
        let values = ProfileSegmentValues(startMinute: 0, basalMilliunits: 700, carbRatioMilli: 12_000)
        #expect(
            PersonalProfiles.check(
                ProfileSegmentValues(startMinute: 30, basalMilliunits: 700, carbRatioMilli: 12_000), index: nil,
                in: nil, carbEntry: true, basalLimitMilliunits: nil) == .refused(.firstSegmentAtMidnight))
        var draft = ProfileDraft(name: "Travel ", active: profile(slot: 0, carbs: false))
        #expect(draft.insulinDurationMinutes == 300 && !draft.carbEntryEnabled)
        draft.carbEntryEnabled = true
        #expect(
            PersonalProfiles.segmentWrite(values, index: nil, in: nil, draft: draft)
                == .create(name: "Travel", firstSegment: values, insulinDurationMinutes: 300, carbEntry: true))
        #expect(ProfileDraft(name: "A", active: nil).carbEntryEnabled)
    }

    /// The change mask marks what differs from the pump's value, and the start time for a new or moved segment.
    @Test func theChangeMaskMarksWhatChanged() {
        let original = segment(8 * 60)
        var values = ProfileSegmentValues(original)
        #expect(PersonalProfiles.changedFields(values, from: original) == [])
        values.basalMilliunits = 900
        values.startMinute = 9 * 60
        #expect(PersonalProfiles.changedFields(values, from: original) == [.basal, .startTime])
        let new = ProfileSegmentValues(startMinute: 60, basalMilliunits: 800, correctionFactor: 30)
        #expect(PersonalProfiles.changedFields(new, from: nil) == [.basal, .correctionFactor, .startTime])
        #expect(ProfileSegmentFields.startTime.rawValue == 16)
    }

    @Test func segmentWritesAddChangeAndDelete() {
        let p = profile(segments: [segment(0), segment(8 * 60)])
        let added = ProfileSegmentValues(startMinute: 60, basalMilliunits: 800, carbRatioMilli: 10_000)
        #expect(
            PersonalProfiles.segmentWrite(added, index: nil, in: p, draft: nil)
                == .segment(
                    profileID: 4, slot: 1, index: 0, operation: .add, values: added,
                    fields: [.basal, .carbRatio, .startTime]))
        var changed = ProfileSegmentValues(p.segments[1])
        changed.correctionFactor = 50
        #expect(
            PersonalProfiles.segmentWrite(changed, index: 1, in: p, draft: nil)
                == .segment(
                    profileID: 4, slot: 1, index: 1, operation: .modify, values: changed, fields: [.correctionFactor]))
        #expect(PersonalProfiles.segmentDeletion(index: 0, in: p) == nil, "the midnight segment stays")
        #expect(
            PersonalProfiles.segmentDeletion(index: 1, in: p)
                == .segment(
                    profileID: 4, slot: 1, index: 1, operation: .delete, values: ProfileSegmentValues(p.segments[1]),
                    fields: []))
    }

    /// With Control-IQ on, only a complete profile is made active; the active one is never activated or deleted.
    @Test func activationAndDeletion() {
        let complete = profile()
        let missingTarget = profile(segments: [segment(0), segment(60, target: nil)])
        #expect(PersonalProfiles.canActivate(complete, controlIQOn: true))
        #expect(!PersonalProfiles.canActivate(missingTarget, controlIQOn: true))
        #expect(PersonalProfiles.canActivate(missingTarget, controlIQOn: false))
        #expect(!PersonalProfiles.canActivate(profile(carbs: false), controlIQOn: true))
        #expect(!PersonalProfiles.canActivate(profile(slot: 0), controlIQOn: false))
        #expect(!PersonalProfiles.canDelete(profile(slot: 0)) && PersonalProfiles.canDelete(complete))
        #expect(PersonalProfiles.canAddProfile(count: 5) && !PersonalProfiles.canAddProfile(count: 6))
        #expect(!PersonalProfiles.canAddSegment(to: profile(segments: (0..<16).map { segment($0 * 60) })))
        #expect(ProfileWrite.activate(profileID: 4, slot: 1).gatedWrite == .activateProfile)
        #expect(ProfileWrite.delete(profileID: 4, slot: 1).gatedWrite == .editProfiles)
    }

    @Test func bolusSettings() {
        let noRatio = profile(carbs: false, segments: [segment(0, carbRatio: nil)])
        #expect(
            PersonalProfiles.checkBolusSettings(
                insulinDurationMinutes: 300, carbEntry: true, profile: noRatio, controlIQOn: false)
                == .carbRatioMissing)
        #expect(
            PersonalProfiles.checkBolusSettings(
                insulinDurationMinutes: 240, carbEntry: true, profile: profile(), controlIQOn: true) == .controlIQOn)
        #expect(
            PersonalProfiles.checkBolusSettings(
                insulinDurationMinutes: 119, carbEntry: true, profile: profile(), controlIQOn: false)
                == .durationOutOfRange)
        #expect(
            PersonalProfiles.checkBolusSettings(
                insulinDurationMinutes: 300, carbEntry: true, profile: profile(), controlIQOn: false) == .unchanged)
        #expect(
            PersonalProfiles.bolusSettingsWrite(insulinDurationMinutes: 245, carbEntry: false, profile: profile())
                == .bolusSettings(
                    profileID: 4, slot: 1, insulinDurationMinutes: 245, carbEntry: false,
                    fields: [.insulinDuration, .carbEntry]))
        #expect(ProfileBolusSettingsFields([.insulinDuration, .carbEntry]).rawValue == 5)
    }

    @Test func theWordsSayWhatThePumpAnswered() {
        #expect(ProfilesCopy.notSaved(.valuesOutOfRange).contains("outside"))
        #expect(ProfilesCopy.refusal(.basalAboveLimit(limitMilliunits: 2_500)).contains("2.5 U/hr"))
        #expect(ProfilesCopy.activated("Weekend") == "Weekend is the active profile now.")
    }

    /// With Control-IQ on, only a new segment is sent the fixed 110 mg/dL, marked as set. Changing another value
    /// of a segment with no target leaves its target unset and unmarked.
    @Test func controlIQsTargetGoesOnlyToANewSegment() {
        #expect(PersonalProfiles.controlIQTarget(keeping: nil, isNew: true) == 110)
        #expect(PersonalProfiles.controlIQTarget(keeping: segment(0, target: 120), isNew: false) == 120)
        let unset = segment(7 * 60, target: nil)
        let target = PersonalProfiles.controlIQTarget(keeping: unset, isNew: false)
        #expect(target == nil)
        var values = ProfileSegmentValues(unset)
        values.basalMilliunits = 1_200
        values.targetMgdl = target
        let fields = PersonalProfiles.changedFields(values, from: unset)
        #expect(fields == [.basal])
        let added = ProfileSegmentValues(
            startMinute: 9 * 60, basalMilliunits: 900, carbRatioMilli: 10_000,
            targetMgdl: PersonalProfiles.controlIQTarget(keeping: nil, isNew: true), correctionFactor: 40)
        #expect(PersonalProfiles.changedFields(added, from: nil).contains(.target))
    }
}
