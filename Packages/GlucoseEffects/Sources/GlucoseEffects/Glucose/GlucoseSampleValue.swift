//
//  GlucoseSampleValue.swift
//  LoopAlgorithm
//
//  Created by Nathan Racklyeft on 3/6/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation

public protocol GlucoseSampleValue: GlucoseValue {
    /// Uniquely identifies the source of the sample.
    var provenanceIdentifier: String { get }

    /// Whether the glucose value was provided for visual consistency, rather than an actual, calibrated reading.
    var isDisplayOnly: Bool { get }

    /// Whether the glucose value is user entered, as opposed to a CGM value.
    var wasUserEntered: Bool { get }
}
