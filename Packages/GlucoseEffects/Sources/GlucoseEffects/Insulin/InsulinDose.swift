//
//  InsulinDose.swift
//
//  Copyright © 2023 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


public protocol InsulinDose: TimelineValue {
    var deliveryType: InsulinDeliveryType { get }
    var startDate: Date { get }
    var endDate: Date { get }
    var volume: Double { get }
    var insulinModel: InsulinModel { get }
}

extension InsulinDose {
    public var duration: TimeInterval {
        return endDate.timeIntervalSince(startDate)
    }

    var unitsPerHour: Double {
        return volume / duration.hours
    }
}


public extension Collection where Element: InsulinDose {
    func effectsInterval() -> DateInterval? {
        guard count > 0 else {
            return nil
        }
        var minDate = first!.startDate
        var maxDate = first!.endDate
        for dose in self {
            if dose.startDate < minDate {
                minDate = dose.startDate
            }

            let doseEnd = dose.endDate.addingTimeInterval(dose.insulinModel.effectDuration)

            if doseEnd > maxDate {
                maxDate = doseEnd
            }
        }
        return DateInterval(start: minDate, end: maxDate)
    }
}
