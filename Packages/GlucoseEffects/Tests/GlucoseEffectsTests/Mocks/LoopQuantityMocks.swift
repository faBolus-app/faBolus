//
//  AlgorithmInputFixture.swift
//
//
//  Created by Pete Schwamb on 1/2/24.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation
@testable import GlucoseEffects

extension LoopQuantity {
    static func glucose(_ mgdl: Double) -> LoopQuantity {
        return .init(unit: .milligramsPerDeciliter, doubleValue: mgdl)
    }

    static func carbs(_ grams: Double) -> LoopQuantity {
        return .init(unit: .gram, doubleValue: grams)
    }

}
