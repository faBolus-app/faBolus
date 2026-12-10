//
//  DoseUnit.swift
//  LoopAlgorithm
//
//  Created by Nathan Racklyeft on 3/28/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


public enum DoseUnit: String, Sendable {
    case unitsPerHour = "U/hour"
    case units = "U"
}

extension DoseUnit: Codable {}
