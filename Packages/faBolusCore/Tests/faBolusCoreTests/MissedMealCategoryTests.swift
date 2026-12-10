import Foundation
import Testing

@testable import faBolusCore

/// The missed-meal alert is advice the user asks for: off on a fresh install and on any stored policy
/// that never turned it on, at a standard level, and switchable in settings.
@Suite struct MissedMealCategoryTests {
    @Test func itIsOffOnAFreshInstall() {
        #expect(!AlertPolicy().isOn(.missedMeal))
        #expect(NotificationBroker.decide(.missedMeal, policy: AlertPolicy()).reason == .categoryOff)
    }

    @Test func aPolicySavedBeforeItExistedLeavesItOff() throws {
        let old = Data(#"{"pumpDisconnectDelay":"fifteenMinutes","off":[]}"#.utf8)
        #expect(!(try JSONDecoder().decode(AlertPolicy.self, from: old)).isOn(.missedMeal))
    }

    @Test func turningItOnSurvivesASaveAndLoad() throws {
        var policy = AlertPolicy()
        policy.setOn(true, for: .missedMeal)
        let decoded = try JSONDecoder().decode(AlertPolicy.self, from: JSONEncoder().encode(policy))
        #expect(decoded.isOn(.missedMeal))
        policy.setOn(false, for: .missedMeal)
        #expect(!policy.isOn(.missedMeal))
    }

    @Test func otherCategoriesStillStartOn() {
        #expect(AlertPolicy().isOn(.pumpAlert) && AlertPolicy().isOn(.remoteBolusRejected))
    }

    @Test func itPostsAtTheStandardLevelAndHasASwitch() {
        var policy = AlertPolicy()
        policy.setOn(true, for: .missedMeal)
        #expect(NotificationBroker.decide(.missedMeal, policy: policy).level == .active)
        #expect(!NotificationBroker.Category.missedMeal.isSafetySet)
        #expect(AlertPolicy.switchableCategories.contains(.missedMeal))
    }
}

/// The profile is placed on the pump's own clock, which may differ from the phone's zone.
@Suite struct InsulinDeliveryProfileTests {
    let segments: [InsulinDeliveryProfile.Segment] = [
        .init(startMinute: 0, basalUnitsPerHour: 0.7, carbRatio: 12, targetMgdl: 110, insulinSensitivity: 45),
        .init(startMinute: 360, basalUnitsPerHour: 0.9, carbRatio: 8, targetMgdl: 110, insulinSensitivity: 35)
    ]

    /// A phone time whose pump wall clock reads `minute` past the pump's midnight, with the pump 3 h ahead.
    func profileAndDate(minute: Int) -> (InsulinDeliveryProfile, Date) {
        let offset: TimeInterval = 3 * 3600
        let profile = InsulinDeliveryProfile(
            profileID: 0, name: "", insulinDurationMinutes: 300, carbEntryEnabled: true, segments: segments,
            wallClockOffset: offset)
        let pumpMidnight = InsulinDeliveryProfile.pumpEpoch.addingTimeInterval(6000 * 86400)
        return (profile, pumpMidnight.addingTimeInterval(Double(minute) * 60 - offset))
    }

    @Test func theSegmentFollowsThePumpsWallClock() {
        let (profile, at0559) = profileAndDate(minute: 359)
        #expect(profile.segment(at: at0559)?.startMinute == 0)
        #expect(profile.segment(at: at0559.addingTimeInterval(60))?.startMinute == 360)
    }

    @Test func theTimelineListsEachBoundaryInTheSpan() {
        let (profile, at0500) = profileAndDate(minute: 300)
        let timeline = profile.timeline(from: at0500, to: at0500.addingTimeInterval(24 * 3600))
        #expect(timeline.map(\.segment.startMinute) == [0, 360, 0])
        #expect(timeline[1].start == at0500.addingTimeInterval(3600))
        #expect(timeline[2].start == at0500.addingTimeInterval(19 * 3600))
    }

    @Test func aProfileWithoutAMidnightSegmentPlacesNothing() {
        let profile = InsulinDeliveryProfile(
            profileID: 0, name: "", insulinDurationMinutes: 300, carbEntryEnabled: true, segments: [segments[1]],
            wallClockOffset: 0)
        #expect(profile.segment(at: Date()) == nil)
        #expect(profile.timeline(from: Date(), to: Date().addingTimeInterval(3600)).isEmpty)
    }

    @Test func aPhoneClockStepKeepsThePumpSegment() {
        let (profile, at0559) = profileAndDate(minute: 359)
        var state = PumpState()
        state.profile = Observed(profile, measuredAt: at0559, receivedAt: at0559)
        state.phoneClockSet(by: 3600)
        // The phone's clock jumped an hour ahead; the pump's didn't, so the same instant, now an hour later by
        // the phone, is still 05:59 on the pump.
        #expect(state.profile?.value.segment(at: at0559.addingTimeInterval(3600))?.startMinute == 0)
    }
}
