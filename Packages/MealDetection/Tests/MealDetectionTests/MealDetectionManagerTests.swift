//
//  MealDetectionManagerTests.swift
//  LoopTests
//
//  Created by Anna Quinlan on 11/28/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/Loop ed1e894b38be3c0ad746e8b77b11f71005478cf5 (MIT).
//

import XCTest
@testable import GlucoseEffects
import MealDetection

fileprivate class MockGlucoseSample: GlucoseSampleValue {

    let provenanceIdentifier = ""
    let isDisplayOnly: Bool
    let wasUserEntered: Bool
    let mgdl: Double = 100
    let startDate: Date

    init(startDate: Date, isDisplayOnly: Bool = false, wasUserEntered: Bool = false) {
        self.startDate = startDate
        self.isDisplayOnly = isDisplayOnly
        self.wasUserEntered = wasUserEntered
    }
}

// Loop's test target parses fixture dates in a fixed UTC+7 zone.
extension TimeZone {
    static var fixtureTimeZone: TimeZone {
        return TimeZone(secondsFromGMT: 25200)!
    }
}

extension ISO8601DateFormatter {
    static func localTimeDate(timeZone: TimeZone = .fixtureTimeZone) -> Self {
        let formatter = self.init()

        formatter.formatOptions = .withInternetDateTime
        formatter.formatOptions.subtract(.withTimeZone)
        formatter.timeZone = timeZone

        return formatter
    }
}

enum MissedMealTestType {
    // A new formatter per use: a shared one isn't Sendable, which Swift 6 rejects for a static.
    private static var dateFormatter: ISO8601DateFormatter { ISO8601DateFormatter.localTimeDate() }

    /// No meal is present
    case noMeal
    /// No meal is present, but if the counteraction effects aren't clamped properly it will look like there's a missed meal
    case noMealCounteractionEffectsNeedClamping
    // No meal is present and there is COB
    case noMealWithCOB
    /// Missed meal with no carbs on board
    case missedMealNoCOB
    /// Missed meal with carbs logged prior to it
    case missedMealWithCOB
    /// CGM data is noisy, but no meal is present
    case noisyCGM
    /// Realistic counteraction effects with multiple meals
    case manyMeals
    /// Test case to test dynamic computation of missed meal carb amount
    case dynamicCarbAutofill
    /// Test case for purely testing the notifications (not the algorithm)
    case notificationTest
    /// Test case for testing the algorithm with settings in mmol/L
    case mmolUser
}

extension MissedMealTestType {
    var counteractionEffectFixture: String {
        switch self {
        case .missedMealNoCOB, .noMealWithCOB, .notificationTest:
            return "missed_meal_counteraction_effect"
        case .noMeal:
            return "long_interval_counteraction_effect"
        case .noMealCounteractionEffectsNeedClamping:
            return "needs_clamping_counteraction_effect"
        case .noisyCGM:
            return "noisy_cgm_counteraction_effect"
        case .manyMeals, .missedMealWithCOB:
            return "realistic_report_counteraction_effect"
        case .dynamicCarbAutofill, .mmolUser:
            return "dynamic_autofill_counteraction_effect"
        }
    }

    var currentDate: Date {
        switch self {
        case .missedMealNoCOB, .noMealWithCOB, .notificationTest:
            return Self.dateFormatter.date(from: "2022-10-17T23:28:45")!
        case .noMeal, .noMealCounteractionEffectsNeedClamping:
            return Self.dateFormatter.date(from: "2022-10-17T02:49:16")!
        case .noisyCGM:
            return Self.dateFormatter.date(from: "2022-10-19T20:46:23")!
        case .missedMealWithCOB:
            return Self.dateFormatter.date(from: "2022-10-19T19:50:15")!
        case .manyMeals:
            return Self.dateFormatter.date(from: "2022-10-19T21:50:15")!
        case .dynamicCarbAutofill, .mmolUser:
            return Self.dateFormatter.date(from: "2022-10-17T07:51:09")!
        }
    }

    var missedMealDate: Date? {
        switch self {
        case .missedMealNoCOB:
            return Self.dateFormatter.date(from: "2022-10-17T21:55:00")
        case .missedMealWithCOB:
            return Self.dateFormatter.date(from: "2022-10-19T19:00:00")
        case .manyMeals:
            return Self.dateFormatter.date(from: "2022-10-19T20:40:00 ")
        case .dynamicCarbAutofill, .mmolUser:
            return Self.dateFormatter.date(from: "2022-10-17T07:20:00")!
        default:
            return nil
        }
    }

    // Loop builds these as LoopKit `NewCarbEntry` values with no absorption time, so the default applies.
    var carbEntries: [FixtureCarbEntry] {
        switch self {
        case .missedMealWithCOB:
            return [
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-19T15:41:36")!,
                    grams: 30),
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-19T17:36:58")!,
                    grams: 10)
            ]
        case .noMealWithCOB:
            return [
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-17T22:40:00")!,
                    grams: 30)
            ]
        case .manyMeals:
            return [
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-19T15:41:36")!,
                    grams: 30),
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-19T17:36:58")!,
                    grams: 10),
                FixtureCarbEntry(
                    absorptionTime: nil,
                    startDate: Self.dateFormatter.date(from: "2022-10-19T19:11:43")!,
                    grams: 40)
            ]
        default:
            return []
        }
    }

    /// Loop's one-item daily carb ratio schedule of 15 g/U, as the timeline Loop's setUp derives from it
    /// for the 24 hours before the current date.
    func carbSchedule(from start: Date, to end: Date) -> [AbsoluteScheduleValue<Double>] {
        [AbsoluteScheduleValue(startDate: start, endDate: end, value: 15.0)]
    }

    /// Loop's one-item daily sensitivity schedule of 50 mg/dL/U, in mg/dL per unit. The mmol user's
    /// schedule holds 50 mg/dL converted to mmol/L, which Loop converts back to mg/dL when it reads it.
    func insulinSensitivitySchedule(from start: Date, to end: Date) -> [AbsoluteScheduleValue<Double>] {
        let value = 50.0
        switch self {
        case .mmolUser:
            let mmolValue = LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: value).doubleValue(
                for: .millimolesPerLiter)
            let mgdlValue = LoopQuantity(unit: .millimolesPerLiter, doubleValue: mmolValue).doubleValue(
                for: .milligramsPerDeciliter)
            return [AbsoluteScheduleValue(startDate: start, endDate: end, value: mgdlValue)]
        default:
            return [AbsoluteScheduleValue(startDate: start, endDate: end, value: value)]
        }
    }
}

final class MealDetectionManagerTests: XCTestCase {
    let dateFormatter = ISO8601DateFormatter.localTimeDate()

    var now: Date!

    var glucoseHistory: [FixtureGlucoseSample] = []
    var insulinCounteractionEffects: [GlucoseEffectVelocity] = []
    var carbEffects: [GlucoseEffect] = []

    var insulinSensitivityScheduleApplyingOverrideHistory: [AbsoluteScheduleValue<Double>]?

    var carbRatioSchedule: [AbsoluteScheduleValue<Double>]?

    var maximumBolus: Double? = 5

    /// The end of the bolus in progress, standing in for Loop's `PumpManagerStatus.BolusState`; nil is `.noBolus`.
    var bolusEndDate: Date?

    /// The app's side of Loop's `manageMealNotifications`: the stored last notification and the setting.
    var lastMissedMealNotification: MissedMealNotification?
    var missedMealNotificationsEnabled = false

    func setUp(for testType: MissedMealTestType) {
        // Set up schedules

        let date = testType.currentDate
        let historyStart = date.addingTimeInterval(-.hours(24))

        insulinSensitivityScheduleApplyingOverrideHistory = testType.insulinSensitivitySchedule(
            from: historyStart, to: date)
        carbRatioSchedule = testType.carbSchedule(from: historyStart, to: date)

        glucoseHistory = [FixtureGlucoseSample(startDate: date, mgdl: 100)]

        // These tests don't actually run the loop algorithm directly; they were written to take ICE from fixtures, compute carb effects, and subtract them.
        let counteractionEffects = counteractionEffects(for: testType)

        let carbEntries = testType.carbEntries
        // Carb Effects
        let carbStatus = carbEntries.map(
            to: counteractionEffects,
            carbRatio: carbRatioSchedule!,
            insulinSensitivityMgdlPerUnit: insulinSensitivityScheduleApplyingOverrideHistory!
        )

        let carbEffects = carbStatus.dynamicGlucoseEffects(
            from: date.addingTimeInterval(-.minutes(180)),
            carbRatios: carbRatioSchedule!,
            insulinSensitivitiesMgdlPerUnit: insulinSensitivityScheduleApplyingOverrideHistory!,
            absorptionModel: CarbAbsorptionModel.piecewiseLinear.model
        )

        self.insulinCounteractionEffects = counteractionEffects
        self.carbEffects = carbEffects

        now = testType.currentDate
    }

    private func counteractionEffects(for testType: MissedMealTestType) -> [GlucoseEffectVelocity] {
        let fixture: [[String: Any]] = loadFixture(testType.counteractionEffectFixture)
        let dateFormatter = ISO8601DateFormatter.localTimeDate()

        // swiftlint:disable force_cast - the fixtures are checked-in JSON with a fixed shape
        return fixture.map {
            GlucoseEffectVelocity(
                startDate: dateFormatter.date(from: $0["startDate"] as! String)!,
                endDate: dateFormatter.date(from: $0["endDate"] as! String)!,
                mgdlPerSecond: LoopQuantity(
                    unit: LoopUnit(from: $0["unit"] as! String),
                    doubleValue: $0["value"] as! Double
                ).doubleValue(for: .milligramsPerDeciliterPerSecond))
        }
        // swiftlint:enable force_cast
    }

    override func tearDown() {
        lastMissedMealNotification = nil
        missedMealNotificationsEnabled = false
        bolusEndDate = nil
    }

    private func hasMissedMeal(glucoseSamples: [some GlucoseSampleValue]) -> MissedMealStatus {
        MissedMealDetector.hasMissedMeal(
            at: now,
            glucoseSamples: glucoseSamples,
            insulinCounteractionEffects: insulinCounteractionEffects,
            carbEffects: carbEffects,
            sensitivity: insulinSensitivityScheduleApplyingOverrideHistory!,
            carbRatio: carbRatioSchedule!
        ).status
    }

    /// What Loop's manager does around the decision: read its inputs, and keep the delivered
    /// notification as the last one.
    private func manageMealNotifications(at date: Date, for status: MissedMealStatus) {
        let request = MissedMealNotificationPolicy.notification(
            at: date,
            for: status,
            lastNotification: lastMissedMealNotification,
            notificationsEnabled: missedMealNotificationsEnabled,
            currentCarbRatio: carbRatioSchedule!.value(at: date)!,
            maxBolus: maximumBolus!,
            bolusTimeRemaining: MissedMealNotificationPolicy.bolusTimeRemaining(bolusEndDate: bolusEndDate, at: date)
        )
        if let request {
            lastMissedMealNotification = request.record
        }
    }

    // MARK: - Algorithm Tests
    func testNoMissedMeal() {
        setUp(for: .noMeal)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .noMissedMeal)
    }

    func testNoMissedMeal_WithCOB() {
        setUp(for: .noMealWithCOB)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .noMissedMeal)
    }

    func testMissedMeal_NoCarbEntry() {
        let testType = MissedMealTestType.missedMealNoCOB
        setUp(for: testType)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 55))
    }

    func testDynamicCarbAutofill() {
        let testType = MissedMealTestType.dynamicCarbAutofill
        setUp(for: testType)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 25))
    }

    func testMissedMeal_MissedMealAndCOB() {
        let testType = MissedMealTestType.missedMealWithCOB
        setUp(for: testType)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 50))
    }

    func testNoisyCGM() {
        setUp(for: .noisyCGM)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .noMissedMeal)
    }

    func testManyMeals() {
        let testType = MissedMealTestType.manyMeals
        setUp(for: testType)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 40))
    }

    func testMMOLUser() {
        let testType = MissedMealTestType.mmolUser
        setUp(for: testType)

        let status = hasMissedMeal(glucoseSamples: glucoseHistory)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 25))
    }

    // MARK: - Notification Tests
    func testNoMissedMealLastNotificationTime() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        let status = MissedMealStatus.noMissedMeal
        manageMealNotifications(
            at: now,
            for: status
        )

        manageMealNotifications(at: now, for: status)

        XCTAssertNil(lastMissedMealNotification)
    }

    func testMissedMealUpdatesLastNotificationTime() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 40)
        manageMealNotifications(at: now, for: status)

        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, now)
        XCTAssertEqual(lastMissedMealNotification?.carbAmount, 40)
    }

    func testMissedMealWithoutNotificationsEnabled() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = false

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 40)
        manageMealNotifications(at: now, for: status)

        XCTAssertNil(lastMissedMealNotification)
    }

    func testMissedMealWithTooRecentNotificationTime() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        let oldTime = now.addingTimeInterval(.hours(1))
        let oldNotification = MissedMealNotification(deliveryTime: oldTime, carbAmount: 40)
        lastMissedMealNotification = oldNotification

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: MissedMealSettings.minCarbThreshold)
        manageMealNotifications(at: now, for: status)

        XCTAssertEqual(lastMissedMealNotification, oldNotification)
    }

    func testMissedMealCarbClamping() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 120)
        manageMealNotifications(at: now, for: status)

        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, now)
        XCTAssertEqual(lastMissedMealNotification?.carbAmount, 75)
    }

    func testMissedMealNoPendingBolus() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 40)
        manageMealNotifications(at: now, for: status)

        /// The bolus units time delegate should never be called if there are 0 pending units
        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, now)
        XCTAssertEqual(lastMissedMealNotification?.carbAmount, 40)
    }

    func testMissedMealLongPendingBolus() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        // Loop: a 20 U automatic bolus from 10 s ago until 10 minutes from now.
        bolusEndDate = now.addingTimeInterval(.minutes(10))

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 40)
        manageMealNotifications(at: now, for: status)

        /// There shouldn't be a delay in delivering notification, since the autobolus will take the length of the notification window to deliver
        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, now)
        XCTAssertEqual(lastMissedMealNotification?.carbAmount, 40)
    }

    func testNoMissedMealShortPendingBolus_DelaysNotificationTime() {
        setUp(for: .notificationTest)
        missedMealNotificationsEnabled = true

        // Loop: a 2 U automatic bolus from 10 s ago until 20 s from now.
        bolusEndDate = now.addingTimeInterval(20)

        let status = MissedMealStatus.hasMissedMeal(startTime: now, carbAmount: 30)
        manageMealNotifications(at: now, for: status)

        let expectedDeliveryTime = now.addingTimeInterval(TimeInterval(20))
        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, expectedDeliveryTime)

        // Loop: a 4.5 U automatic bolus from 10 s ago until 3 minutes from now.
        bolusEndDate = now.addingTimeInterval(.minutes(3))

        lastMissedMealNotification = nil
        manageMealNotifications(at: now, for: status)

        let expectedDeliveryTime2 = now.addingTimeInterval(TimeInterval(minutes: 3))
        XCTAssertEqual(lastMissedMealNotification?.deliveryTime, expectedDeliveryTime2)
    }

    func testHasCalibrationPoints_NoNotification() {
        let testType = MissedMealTestType.manyMeals
        setUp(for: testType)

        let calibratedGlucoseSamples = [
            MockGlucoseSample(startDate: now), MockGlucoseSample(startDate: now, isDisplayOnly: true)
        ]

        var status = hasMissedMeal(glucoseSamples: calibratedGlucoseSamples)

        XCTAssertEqual(status, .noMissedMeal)

        let manualGlucoseSamples = [
            MockGlucoseSample(startDate: now), MockGlucoseSample(startDate: now, wasUserEntered: true)
        ]

        status = hasMissedMeal(glucoseSamples: manualGlucoseSamples)

        XCTAssertEqual(status, .noMissedMeal)
    }

    func testHasTooOldCalibrationPoint_NoImpactOnNotificationDelivery() {
        let testType = MissedMealTestType.manyMeals
        setUp(for: testType)

        let tooOldCalibratedGlucoseSamples = [
            MockGlucoseSample(startDate: now, isDisplayOnly: false),
            MockGlucoseSample(
                startDate: now.addingTimeInterval(-MissedMealSettings.maxRecency - 1), isDisplayOnly: true)
        ]

        let status = hasMissedMeal(glucoseSamples: tooOldCalibratedGlucoseSamples)

        XCTAssertEqual(status, .hasMissedMeal(startTime: testType.missedMealDate!, carbAmount: 40))
    }
}

extension MealDetectionManagerTests {
    public func loadFixture<T>(_ resourceName: String) -> T {
        let url = Bundle.module.url(
            forResource: resourceName, withExtension: "json", subdirectory: "Fixtures/meal_detection")!
        // swiftlint:disable:next force_try force_cast - the fixtures are checked-in JSON with a fixed shape
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url), options: []) as! T
    }
}
