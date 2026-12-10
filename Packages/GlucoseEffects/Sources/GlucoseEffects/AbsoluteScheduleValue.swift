//
//  AbsoluteScheduleValue.swift
//
//  Copyright © 2021 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation

public struct AbsoluteScheduleValue<T: Sendable>: TimelineValue, Sendable {
    public var startDate: Date
    public var endDate: Date
    public var value: T

    public init(startDate: Date, endDate: Date, value: T) {
        self.startDate = startDate
        self.endDate = endDate
        self.value = value
    }

    public var duration: TimeInterval {
        return endDate.timeIntervalSince(startDate)
    }
}

extension AbsoluteScheduleValue: Equatable where T: Equatable {}

extension AbsoluteScheduleValue: Codable where T: Codable {}
