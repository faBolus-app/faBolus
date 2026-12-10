//
//  DoseMath.swift
//  Naterade
//
//  Created by Nathan Racklyeft on 3/8/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation

// The one unit conversion from DoseMath.swift that the effect math uses. The rest of that file computes
// dose corrections and recommendations, which this package leaves out.
extension Array where Element == AbsoluteScheduleValue<Double> {
    /// Treats the values as mg/dL (for insulin sensitivity, mg/dL per unit)
    var mgdlQuantities: [AbsoluteScheduleValue<LoopQuantity>] {
        map { AbsoluteScheduleValue(startDate: $0.startDate, endDate: $0.endDate, value: LoopQuantity.mgdl($0.value)) }
    }
}
