import Foundation
import GlucoseEffects
import MealDetection
import Testing

// What the faBolus port adds around Loop's logic: the request's delay and expiry, the bolus-time helper,
// the detector's returned timeline and the timeline lookup. Loop's own scenarios are in
// MealDetectionManagerTests.
struct MissedMealNotificationPolicyTests {
    let now = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func request(bolusTimeRemaining: TimeInterval?) -> MissedMealNotificationRequest? {
        MissedMealNotificationPolicy.notification(
            at: now,
            for: .hasMissedMeal(startTime: now.addingTimeInterval(-3600), carbAmount: 40),
            lastNotification: nil,
            notificationsEnabled: true,
            currentCarbRatio: 15,
            maxBolus: 5,
            bolusTimeRemaining: bolusTimeRemaining
        )
    }

    @Test func immediateRequestHasNoDelay() throws {
        let request = try #require(self.request(bolusTimeRemaining: nil))
        #expect(request.delay == nil)
        #expect(request.deliveryTime == now)
        #expect(request.mealStart == now.addingTimeInterval(-3600))
        #expect(request.clampedCarbAmount == 40)
    }

    @Test func shortBolusDelaysTheRequest() throws {
        let request = try #require(self.request(bolusTimeRemaining: 90))
        #expect(request.delay == 90)
        #expect(request.deliveryTime == now.addingTimeInterval(90))
        #expect(request.record == MissedMealNotification(deliveryTime: now.addingTimeInterval(90), carbAmount: 40))
    }

    @Test func finishedBolusDoesNotDelay() throws {
        let remaining = MissedMealNotificationPolicy.bolusTimeRemaining(
            bolusEndDate: now.addingTimeInterval(-5), at: now)
        #expect(remaining == 0)
        let request = try #require(self.request(bolusTimeRemaining: remaining))
        #expect(request.delay == nil)
        #expect(MissedMealNotificationPolicy.bolusTimeRemaining(bolusEndDate: nil, at: now) == nil)
    }

    @Test func cooldownEndsAfterMaxRecencyMinusMinRecency() {
        let cooldown = MissedMealSettings.maxRecency - MissedMealSettings.minRecency
        func decide(lastDelivered: Date) -> MissedMealNotificationRequest? {
            MissedMealNotificationPolicy.notification(
                at: now,
                for: .hasMissedMeal(startTime: now, carbAmount: 20),
                lastNotification: MissedMealNotification(deliveryTime: lastDelivered, carbAmount: 20),
                notificationsEnabled: true,
                currentCarbRatio: 10,
                maxBolus: 10,
                bolusTimeRemaining: nil
            )
        }
        #expect(decide(lastDelivered: now.addingTimeInterval(-cooldown + 1)) == nil)
        #expect(decide(lastDelivered: now.addingTimeInterval(-cooldown)) != nil)
    }

    @Test func expiresFiveHoursAfterTheMealStarts() throws {
        let request = try #require(self.request(bolusTimeRemaining: nil))
        let expiry = now.addingTimeInterval(-3600 + 5 * 3600)
        #expect(request.expirationDate == expiry)
        #expect(!MissedMealNotificationPolicy.isExpired(expirationDate: expiry, at: expiry))
        #expect(MissedMealNotificationPolicy.isExpired(expirationDate: expiry, at: expiry.addingTimeInterval(1)))
    }

    @Test func timelineLookupNeedsCoverage() {
        let timeline = [
            AbsoluteScheduleValue(startDate: now, endDate: now.addingTimeInterval(3600), value: 10.0),
            AbsoluteScheduleValue(
                startDate: now.addingTimeInterval(3600), endDate: now.addingTimeInterval(7200), value: 12.0)
        ]
        #expect(timeline.value(at: now.addingTimeInterval(-1)) == nil)
        #expect(timeline.value(at: now) == 10)
        #expect(timeline.value(at: now.addingTimeInterval(3600)) == 12)
        #expect(timeline.value(at: now.addingTimeInterval(7200)) == 12)
        #expect(timeline.value(at: now.addingTimeInterval(7201)) == nil)
    }

    @Test func userEnteredGlucoseSkipsEvaluation() {
        let detection = MissedMealDetector.hasMissedMeal(
            at: now,
            glucoseSamples: [FixtureGlucoseSample(startDate: now, mgdl: 100, wasUserEntered: true)],
            insulinCounteractionEffects: [],
            carbEffects: [],
            sensitivity: [AbsoluteScheduleValue(startDate: now.addingTimeInterval(-86400), endDate: now, value: 50.0)],
            carbRatio: [AbsoluteScheduleValue(startDate: now.addingTimeInterval(-86400), endDate: now, value: 15.0)]
        )
        #expect(detection.status == .noMissedMeal)
        #expect(detection.evaluatedTimeline == nil)
    }

    @Test func uncoveredSettingsFindNoMeal() {
        // A steady 5 mg/dL rise every 5 minutes, which is a meal when the settings cover the window.
        let start = now.addingTimeInterval(-MissedMealSettings.maxRecency)
        let velocities = stride(from: 0.0, to: MissedMealSettings.maxRecency, by: 300).map {
            GlucoseEffectVelocity(
                startDate: start.addingTimeInterval($0), endDate: start.addingTimeInterval($0 + 300),
                mgdlPerSecond: 5.0 / 60)
        }
        func detect(coveredFrom coverageStart: Date) -> MissedMealDetection {
            MissedMealDetector.hasMissedMeal(
                at: now,
                glucoseSamples: [FixtureGlucoseSample(startDate: now, mgdl: 100)],
                insulinCounteractionEffects: velocities,
                carbEffects: [],
                sensitivity: [AbsoluteScheduleValue(startDate: coverageStart, endDate: now, value: 50.0)],
                carbRatio: [AbsoluteScheduleValue(startDate: coverageStart, endDate: now, value: 15.0)]
            )
        }
        let covered = detect(coveredFrom: now.addingTimeInterval(-86400))
        guard case .hasMissedMeal = covered.status else {
            Issue.record("expected a missed meal with covered settings, got \(covered.status)")
            return
        }
        #expect(covered.detectedTimeline == covered.evaluatedTimeline)

        let uncovered = detect(coveredFrom: now.addingTimeInterval(-60))
        #expect(uncovered.status == .noMissedMeal)
        #expect(uncovered.detectedTimeline == nil)
        #expect(uncovered.evaluatedTimeline != nil)
    }
}
