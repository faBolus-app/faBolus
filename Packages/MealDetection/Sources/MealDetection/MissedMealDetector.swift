//
//  MealDetectionManager.swift
//  Loop
//
//  Created by Anna Quinlan on 11/28/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/Loop ed1e894b38be3c0ad746e8b77b11f71005478cf5 (MIT).
//

import Foundation
import GlucoseEffects

public enum MissedMealStatus: Equatable, Sendable {
    case hasMissedMeal(startTime: Date, carbAmount: Double)
    case noMissedMeal
}

/// One step of the detector's search, for diagnostics.
public struct MissedMealTimelineEntry: Equatable, Sendable {
    public let date: Date
    public let unexpectedDeviation: Double?
    public let mealThreshold: Double?
    public let rateOfChangeThreshold: Double?

    public init(date: Date, unexpectedDeviation: Double?, mealThreshold: Double?, rateOfChangeThreshold: Double?) {
        self.date = date
        self.unexpectedDeviation = unexpectedDeviation
        self.mealThreshold = mealThreshold
        self.rateOfChangeThreshold = rateOfChangeThreshold
    }
}

/// A detector run: the status and the timeline it evaluated. Loop keeps the timeline in the manager as
/// hidden state for its diagnostic report; here the caller gets it back and decides what to keep.
public struct MissedMealDetection: Equatable, Sendable {
    public let status: MissedMealStatus

    /// The evaluated timeline, oldest first (Loop's `lastEvaluatedMissedMealTimeline`). Nil when the
    /// samples held a user-entered or calibration reading, which Loop rejects before evaluating.
    public let evaluatedTimeline: [MissedMealTimelineEntry]?

    public init(status: MissedMealStatus, evaluatedTimeline: [MissedMealTimelineEntry]?) {
        self.status = status
        self.evaluatedTimeline = evaluatedTimeline
    }

    /// The timeline of a run that found a meal (Loop's `lastDetectedMissedMealTimeline`).
    public var detectedTimeline: [MissedMealTimelineEntry]? {
        guard case .hasMissedMeal = status else {
            return nil
        }
        return evaluatedTimeline
    }
}

/// Loop's missed-meal search, without the manager around it: no state, no notifications, no main actor.
///
/// Loop reads insulin sensitivity and carb ratio from LoopKit's daily schedules. faBolus doesn't port
/// LoopKit, so both come as LoopAlgorithm's absolute timelines, the same shape `GlucoseEffects` takes:
/// sensitivity in mg/dL per unit and carb ratio in grams per unit. A date the timelines don't cover is
/// skipped, as Loop skips a date it can't find a meal threshold for.
public enum MissedMealDetector {

    // MARK: Meal Detection
    public static func hasMissedMeal(
        at date: Date,
        glucoseSamples: [some GlucoseSampleValue],
        insulinCounteractionEffects: [GlucoseEffectVelocity],
        carbEffects: [GlucoseEffect],
        sensitivity sensitivityTimeline: [AbsoluteScheduleValue<Double>],
        carbRatio carbRatioTimeline: [AbsoluteScheduleValue<Double>]
    ) -> MissedMealDetection {
        let delta = TimeInterval(minutes: 5)

        let intervalStart = date.addingTimeInterval(-MissedMealSettings.maxRecency)
        let intervalEnd = date.addingTimeInterval(-MissedMealSettings.minRecency)
        let now = date

        let filteredGlucoseValues = glucoseSamples.filter { intervalStart <= $0.startDate && $0.startDate <= now }

        /// Only try to detect if there's a missed meal if there are no calibration/user-entered BGs,
        /// since these can cause large jumps
        guard !filteredGlucoseValues.containsUserEntered() else {
            return MissedMealDetection(status: .noMissedMeal, evaluatedTimeline: nil)
        }

        let filteredCarbEffects = carbEffects.filterDateRange(intervalStart, now)

        /// Compute how much of the ICE effect we can't explain via our entered carbs
        /// Effect caching inspired by `LoopMath.predictGlucose`
        var effectValueCache: [Date: Double] = [:]

        /// Carb effects are cumulative, so we have to subtract the previous effect value
        var previousEffectValue: Double = filteredCarbEffects.first?.mgdl ?? 0

        /// Counteraction effects only take insulin into account, so we need to account for the carb effects when computing the unexpected deviations
        for effect in filteredCarbEffects {
            let value = effect.mgdl
            /// We do `-1 * (value - previousEffectValue)` because this will compute the carb _counteraction_ effect
            effectValueCache[effect.startDate] =
                (effectValueCache[effect.startDate] ?? 0) + -1 * (value - previousEffectValue)
            previousEffectValue = value
        }

        let processedICE =
            insulinCounteractionEffects
            .filterDateRange(intervalStart, now)
            .compactMap {
                /// Clamp starts & ends to `intervalStart...now` since our algorithm assumes all effects occur within that interval
                let start = max($0.startDate, intervalStart)
                let end = min($0.endDate, now)

                guard let effect = $0.effect(from: start, to: end) else {
                    let item: GlucoseEffect? = nil  // FIXME: we get a compiler error if we try to return `nil` directly
                    return item
                }

                return GlucoseEffect(
                    startDate: effect.endDate.dateCeiledToTimeInterval(delta),
                    mgdl: effect.mgdl)
            }

        for effect in processedICE {
            let value = effect.mgdl
            effectValueCache[effect.startDate] = (effectValueCache[effect.startDate] ?? 0) + value
        }

        var unexpectedDeviation: Double = 0
        var mealTime = now

        /// Dates the algorithm uses when computing effects
        /// Have the range go from newest -> oldest time
        let summationRange = LoopMath.simulationDateRange(
            from: intervalStart,
            to: now,
            delta: delta
        )
        .reversed()

        /// Dates the algorithm is allowed to check for the presence of a missed meal
        let dateSearchRange = Set(
            LoopMath.simulationDateRange(
                from: intervalStart,
                to: intervalEnd,
                delta: delta))

        /// Timeline used for debug purposes
        var missedMealTimeline: [MissedMealTimelineEntry] = []

        for pastTime in summationRange {
            guard let unexpectedEffect = effectValueCache[pastTime] else {
                missedMealTimeline.append(
                    MissedMealTimelineEntry(
                        date: pastTime, unexpectedDeviation: nil, mealThreshold: nil, rateOfChangeThreshold: nil))
                continue
            }

            unexpectedDeviation += unexpectedEffect

            guard dateSearchRange.contains(pastTime) else {
                /// This time is too recent to check for a missed meal
                missedMealTimeline.append(
                    MissedMealTimelineEntry(
                        date: pastTime, unexpectedDeviation: unexpectedDeviation, mealThreshold: nil,
                        rateOfChangeThreshold: nil))
                continue
            }

            /// Find the threshold based on a minimum of `missedMealGlucoseRiseThreshold` of change per minute
            let minutesAgo = now.timeIntervalSince(pastTime).minutes
            let rateThreshold = MissedMealSettings.glucoseRiseThreshold * minutesAgo

            /// Find the total effect we'd expect to see for a meal with `carbThreshold`-worth of carbs that started at `pastTime`
            guard
                let carbRatio = carbRatioTimeline.value(at: pastTime),
                let insulinSensitivity = sensitivityTimeline.value(at: pastTime),
                let mealThreshold = self.effectThreshold(
                    carbRatio: carbRatio,
                    insulinSensitivity: insulinSensitivity,
                    carbsInGrams: MissedMealSettings.minCarbThreshold
                )
            else {
                continue
            }

            missedMealTimeline.append(
                MissedMealTimelineEntry(
                    date: pastTime, unexpectedDeviation: unexpectedDeviation, mealThreshold: mealThreshold,
                    rateOfChangeThreshold: rateThreshold))

            /// Use the higher of the 2 thresholds to ensure noisy CGM data doesn't cause false-positives for more recent times
            let effectThreshold = max(rateThreshold, mealThreshold)

            if unexpectedDeviation >= effectThreshold {
                mealTime = pastTime
            }
        }

        let evaluatedTimeline = Array(missedMealTimeline.reversed())

        let mealTimeTooRecent = now.timeIntervalSince(mealTime) < MissedMealSettings.minRecency
        guard !mealTimeTooRecent else {
            return MissedMealDetection(status: .noMissedMeal, evaluatedTimeline: evaluatedTimeline)
        }

        // Both timelines covered mealTime in the search above, or it couldn't have become the meal time.
        guard
            let carbRatio = carbRatioTimeline.value(at: mealTime),
            let insulinSensitivity = sensitivityTimeline.value(at: mealTime)
        else {
            return MissedMealDetection(status: .noMissedMeal, evaluatedTimeline: evaluatedTimeline)
        }

        let carbAmount = self.determineCarbs(
            carbRatio: carbRatio,
            insulinSensitivity: insulinSensitivity,
            unexpectedDeviation: unexpectedDeviation
        )
        return MissedMealDetection(
            status: .hasMissedMeal(startTime: mealTime, carbAmount: carbAmount ?? MissedMealSettings.minCarbThreshold),
            evaluatedTimeline: evaluatedTimeline
        )
    }

    private static func determineCarbs(carbRatio: Double, insulinSensitivity: Double, unexpectedDeviation: Double)
        -> Double?
    {
        var mealCarbs: Double? = nil

        /// Search `carbAmount`s from `minCarbThreshold` to `maxCarbThreshold` in 5-gram increments,
        /// seeing if the deviation is at least `carbAmount` of carbs
        for carbAmount in stride(
            from: MissedMealSettings.minCarbThreshold, through: MissedMealSettings.maxCarbThreshold, by: 5)
        {
            if let modeledCarbEffect = effectThreshold(
                carbRatio: carbRatio, insulinSensitivity: insulinSensitivity, carbsInGrams: carbAmount),
                unexpectedDeviation >= modeledCarbEffect
            {
                mealCarbs = carbAmount
            }
        }

        return mealCarbs
    }


    /// Calculates effect threshold.
    ///
    /// - Parameters:
    ///    - carbRatio: Carb ratio in grams per unit in effect at the start of the meal.
    ///    - insulinSensitivity: Insulin sensitivity in mg/dL/U in effect at the start of the meal.
    ///    - carbsInGrams: Carbohydrate amount for the meal in grams
    private static func effectThreshold(carbRatio: Double, insulinSensitivity: Double, carbsInGrams: Double) -> Double?
    {
        return carbsInGrams / carbRatio * insulinSensitivity
    }
}

fileprivate extension BidirectionalCollection where Element: GlucoseSampleValue, Index == Int {
    /// Returns whether there are any user-entered or calibration points
    /// Runtime: O(n)
    ///
    /// LoopAlgorithm has no calibration flag on a sample; `containsCalibrations()` counts display-only
    /// readings, as it does in the LoopAlgorithm that Loop builds against.
    func containsUserEntered() -> Bool {
        return containsCalibrations() || filter({ $0.wasUserEntered }).count != 0
    }
}

extension Array where Element == AbsoluteScheduleValue<Double> {
    /// The value in effect at `date`, the timeline counterpart of a LoopKit schedule's `value(at:)`: the
    /// last entry starting at or before `date`, if it hasn't ended before `date`. Nil when the timeline
    /// doesn't cover `date`. Requires entries sorted by start date, as LoopAlgorithm's timelines are.
    public func value(at date: Date) -> Double? {
        guard let entry = closestPrior(to: date), entry.endDate >= date else {
            return nil
        }
        return entry.value
    }
}

extension GlucoseEffectVelocity {
    /// The integration of the velocity span from `start` to `end`
    public func effect(from start: Date, to end: Date) -> GlucoseEffect? {
        guard
            start <= end,
            startDate <= start,
            end <= endDate
        else {
            return nil
        }

        let duration = end.timeIntervalSince(start)
        return GlucoseEffect(startDate: end, mgdl: mgdlPerSecond * duration)
    }
}
