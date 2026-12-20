import Foundation
import TandemMessages
import Testing
@testable import PumpSession
@testable import faBolusCore

/// TandemKit builds a write only from values in its own ranges, and the session fails closed when it won't. Every
/// value faBolus's own checks let through must build, or a save the screen allowed would quietly not be sent: each
/// range's ends are tried here, as the session builds each request.
@Suite struct TandemKitBuildEdgeTests {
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
}
