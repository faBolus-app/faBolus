//
//  MealDetectionManager.swift
//  Loop
//
//  Created by Anna Quinlan on 11/28/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/Loop ed1e894b38be3c0ad746e8b77b11f71005478cf5 (MIT).
//

import Foundation

/// A missed-meal notification that is due: what Loop passes to `sendMissedMealNotification` and the
/// record it keeps as the last notification.
public struct MissedMealNotificationRequest: Equatable, Sendable {
    /// When the notification goes out: now, or now plus `delay`.
    public let deliveryTime: Date
    /// How long to hold the notification so it doesn't land during a bolus in progress. Nil to deliver now.
    public let delay: TimeInterval?
    /// The detected carbs, clamped to what the maximum bolus could cover.
    public let clampedCarbAmount: Double
    /// When the missed meal started.
    public let mealStart: Date

    public init(deliveryTime: Date, delay: TimeInterval?, clampedCarbAmount: Double, mealStart: Date) {
        self.deliveryTime = deliveryTime
        self.delay = delay
        self.clampedCarbAmount = clampedCarbAmount
        self.mealStart = mealStart
    }

    /// The record to keep as the last notification, which the next decision's cooldown reads.
    public var record: MissedMealNotification {
        MissedMealNotification(deliveryTime: deliveryTime, carbAmount: clampedCarbAmount)
    }

    /// When the notification stops being relevant.
    public var expirationDate: Date {
        MissedMealNotificationPolicy.expirationDate(mealStart: mealStart)
    }
}

/// The decision half of Loop's `manageMealNotifications`, as pure functions. The caller keeps the last
/// notification, the enabled setting and the posted notification; this only says whether one is due.
public enum MissedMealNotificationPolicy {

    /// Loop expires a missed-meal notification at the meal start plus its slow carb absorption time
    /// (`LoopCoreConstants.defaultCarbAbsorptionTimes.slow`): by then the meal is no longer worth logging.
    public static let notificationLifetime = TimeInterval(hours: 5)

    /// Whether to deliver a missed-meal notification. A missed meal notification can be delivered a
    /// maximum of every `MissedMealSettings.maxRecency - MissedMealSettings.minRecency` minutes.
    ///
    /// - Parameters:
    ///    - date: Now.
    ///    - status: The detector's result.
    ///    - lastNotification: The last notification delivered, if any.
    ///    - notificationsEnabled: Whether the user turned missed-meal notifications on.
    ///    - currentCarbRatio: The carb ratio in effect now, in grams per unit.
    ///    - maxBolus: The maximum bolus, in units.
    ///    - bolusTimeRemaining: How long the bolus in progress has left, or nil when none is in progress.
    /// - Returns: The notification to deliver, or nil for none.
    public static func notification(
        at date: Date,
        for status: MissedMealStatus,
        lastNotification: MissedMealNotification?,
        notificationsEnabled: Bool,
        currentCarbRatio: Double,
        maxBolus: Double,
        bolusTimeRemaining: TimeInterval?
    ) -> MissedMealNotificationRequest? {
        // Figure out if we should deliver a notification
        let now = date
        let notificationTimeTooRecent =
            now.timeIntervalSince(lastNotification?.deliveryTime ?? .distantPast)
            < (MissedMealSettings.maxRecency - MissedMealSettings.minRecency)

        guard
            case .hasMissedMeal(let startTime, let carbAmount) = status,
            !notificationTimeTooRecent,
            notificationsEnabled
        else {
            // No notification needed!
            return nil
        }

        let maxAllowedCarbAutofill = maxBolus * currentCarbRatio
        let clampedCarbAmount = min(carbAmount, maxAllowedCarbAutofill)

        /// Coordinate the missed meal notification time with any pending autoboluses that `update` may have started
        /// so that the user doesn't have to cancel the current autobolus to bolus in response to the missed meal notification
        if let estimatedBolusDuration = bolusTimeRemaining,
            estimatedBolusDuration < MissedMealSettings.maxNotificationDelay,
            estimatedBolusDuration > 0
        {
            return MissedMealNotificationRequest(
                deliveryTime: now.advanced(by: estimatedBolusDuration),
                delay: estimatedBolusDuration,
                clampedCarbAmount: clampedCarbAmount,
                mealStart: startTime
            )
        } else {
            return MissedMealNotificationRequest(
                deliveryTime: now,
                delay: nil,
                clampedCarbAmount: clampedCarbAmount,
                mealStart: startTime
            )
        }
    }

    /// The time left on a bolus in progress, as Loop's `bolusTimeRemaining(at:)` computes it from the
    /// pump's bolus state: nil when no bolus is in progress, otherwise never negative.
    ///
    /// - Parameters:
    ///    - bolusEndDate: The expected end of the bolus in progress, or nil when none is in progress.
    ///    - date: Now.
    public static func bolusTimeRemaining(bolusEndDate: Date?, at date: Date) -> TimeInterval? {
        guard let bolusEndDate else {
            return nil
        }
        return max(0, bolusEndDate.timeIntervalSince(date))
    }

    /// Notifications should expire after the missed meal is no longer relevant.
    public static func expirationDate(mealStart: Date) -> Date {
        mealStart.addingTimeInterval(notificationLifetime)
    }

    /// Whether a delivered notification with this expiration date should be removed now. Loop removes
    /// expired missed-meal notifications on every check, whether or not it found a meal.
    public static func isExpired(expirationDate: Date, at now: Date) -> Bool {
        expirationDate < now
    }
}
