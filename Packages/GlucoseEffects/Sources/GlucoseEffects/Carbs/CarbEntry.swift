//
//  CarbEntry.swift
//
//  Created by Nathan Racklyeft on 1/3/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


public protocol CarbEntry: SampleValue {
    /// The carbohydrate amount in grams
    var grams: Double { get }
    var absorptionTime: TimeInterval? { get }
}

extension CarbEntry {
    var quantity: LoopQuantity {
        LoopQuantity(unit: .gram, doubleValue: grams)
    }
}
