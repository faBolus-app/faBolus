import Foundation
import Testing
@testable import faBolusCore

/// The delivery limits screen's rules: Tandem's Mobi app's ranges (a max bolus of 1 to 25 whole units, a basal limit
/// of 0.2 to 15 U/hr to three decimals) and its floor, the highest basal of any segment of any profile. Values
/// convert by rounding on the digits, never by truncating as Tandem's app does.
@Suite struct DeliveryLimitsTests {
    private func profile(_ id: Int, slot: Int, basals: [Double?]) -> PersonalProfile {
        PersonalProfile(
            profileID: id, slot: slot, name: "P\(id)", insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: basals.enumerated().map { index, basal in
                .init(
                    startMinute: index * 60, basalUnitsPerHour: basal, carbRatio: 10, targetMgdl: 110,
                    insulinSensitivity: 40)
            })
    }

    @Test func theMaxBolusIsAWholeNumberOfUnitsFrom1To25() {
        #expect(DeliveryLimits.maxBolusUnits("1") == 1)
        #expect(DeliveryLimits.maxBolusUnits(" 25 ") == 25)
        for text in ["0", "26", "12.5", "12,0", "", "-3", "1e1"] {
            #expect(DeliveryLimits.maxBolusUnits(text) == nil, "\(text)")
        }
    }

    /// 0.251 U/hr is 251 mU/hr, where Tandem's app's float math would send 250.
    @Test func theBasalLimitIsTakenOnItsDigits() {
        #expect(DeliveryLimits.basalLimitMilliunits("0.2") == 200)
        #expect(DeliveryLimits.basalLimitMilliunits("0.251") == 251)
        #expect(DeliveryLimits.basalLimitMilliunits("15") == 15_000)
        #expect(DeliveryLimits.basalLimitMilliunits("3,5") == 3_500)
        for text in ["0.199", "15.001", "1.2345", "", "abc"] {
            #expect(DeliveryLimits.basalLimitMilliunits(text) == nil, "\(text)")
        }
    }

    /// Every segment of every profile counts, the active one or not; a segment with no basal counts for nothing.
    @Test func theFloorIsTheHighestBasalOfAnyProfile() {
        let profiles = [profile(1, slot: 0, basals: [0.8, 1.1]), profile(2, slot: 1, basals: [nil, 2.35, 0.5])]
        #expect(DeliveryLimits.highestBasalMilliunits(in: profiles) == 2_350)
        #expect(DeliveryLimits.highestBasalMilliunits(in: []) == nil)
        let below = DeliveryLimitsChange(basalLimitMilliunits: 2_349)
        #expect(DeliveryLimits.check(below, profiles: profiles) == .basalLimitBelowProfiles(highestMilliunits: 2_350))
        #expect(DeliveryLimits.check(DeliveryLimitsChange(basalLimitMilliunits: 2_350), profiles: profiles) == nil)
    }

    /// A basal limit is never checked against profiles that weren't read; a max bolus alone doesn't need them.
    @Test func aBasalLimitNeedsTheProfilesRead() {
        let basal = DeliveryLimitsChange(basalLimitMilliunits: 3_000)
        #expect(DeliveryLimits.check(basal, profiles: nil) == .profilesNotRead)
        #expect(DeliveryLimits.check(DeliveryLimitsChange(maxBolusUnits: 10), profiles: nil) == nil)
    }

    @Test func outOfRangeAndUnchangedAreRefused() {
        #expect(DeliveryLimits.check(DeliveryLimitsChange(), profiles: []) == .unchanged)
        #expect(DeliveryLimits.check(DeliveryLimitsChange(maxBolusUnits: 26), profiles: []) == .maxBolusOutOfRange)
        let low = DeliveryLimitsChange(basalLimitMilliunits: 150)
        #expect(DeliveryLimits.check(low, profiles: []) == .basalLimitOutOfRange)
    }

    /// A value equal to the pump's is left out of the change; one entered while the pump's is unread is in it.
    @Test func theChangeLeavesOutWhatThePumpHas() {
        let same = DeliveryLimitsChange(
            maxBolusUnits: 10, basalLimitMilliunits: 3_000, pumpMaxBolusMilliunits: 10_000,
            pumpBasalLimitMilliunits: 3_000)
        #expect(same.isEmpty)
        let basalOnly = DeliveryLimitsChange(
            maxBolusUnits: 10, basalLimitMilliunits: 2_500, pumpMaxBolusMilliunits: 10_000,
            pumpBasalLimitMilliunits: 3_000)
        #expect(basalOnly == DeliveryLimitsChange(basalLimitMilliunits: 2_500))
        let unread = DeliveryLimitsChange(
            maxBolusUnits: 10, basalLimitMilliunits: nil, pumpMaxBolusMilliunits: nil, pumpBasalLimitMilliunits: nil)
        #expect(unread == DeliveryLimitsChange(maxBolusUnits: 10))
    }

    @Test func theSavedWordsNameWhatThePumpReports() {
        #expect(
            DeliveryLimitsCopy.saved(maxBolusMilliunits: 12_000, basalLimitMilliunits: 2_750)
                == "Saved. The pump reports a max bolus of 12 U and a basal limit of 2.75 U/hr.")
        #expect(DeliveryLimitsCopy.refusal(.unchanged) == nil)
    }
}
