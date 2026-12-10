//
//  GlucoseEffect.swift
//
//  Created by Nathan Racklyeft on 1/24/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


public struct GlucoseEffect: GlucoseValue, Equatable, Sendable {
    public let startDate: Date
    public let mgdl: Double

    public init(startDate: Date, mgdl: Double) {
        self.startDate = startDate
        self.mgdl = mgdl
    }

    init(startDate: Date, quantity: LoopQuantity) {
        self.init(startDate: startDate, mgdl: quantity.doubleValue(for: .milligramsPerDeciliter))
    }
}

extension GlucoseEffect: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            startDate: try container.decode(Date.self, forKey: .startDate),
            mgdl: try container.decode(Double.self, forKey: .quantity))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startDate, forKey: .startDate)
        try container.encode(mgdl, forKey: .quantity)
    }

    private enum CodingKeys: String, CodingKey {
        case startDate
        case quantity
    }
}


extension GlucoseEffect: Comparable {
    public static func < (lhs: GlucoseEffect, rhs: GlucoseEffect) -> Bool {
        return lhs.startDate < rhs.startDate
    }
}
