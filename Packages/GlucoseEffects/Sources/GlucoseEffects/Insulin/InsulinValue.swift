//
//  InsulinValue.swift
//  LoopAlgorithm
//
//  Created by Nathan Racklyeft on 4/3/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation

public struct InsulinValue: TimelineValue, Equatable, Sendable {
    public let startDate: Date
    public let value: Double

    public init(startDate: Date, value: Double) {
        self.startDate = startDate
        self.value = value
    }

    var quantity: LoopQuantity {
        LoopQuantity(unit: .internationalUnit, doubleValue: value)
    }
}

extension InsulinValue: Codable {}
