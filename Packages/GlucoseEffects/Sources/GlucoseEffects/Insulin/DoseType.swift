//
//  DoseType.swift
//  LoopAlgorithm
//
//  Copyright © 2017 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


/// A general set of ways insulin can be delivered by a pump
public enum InsulinDeliveryType: String, CaseIterable, Equatable, Sendable {
    case bolus
    case basal
}

extension InsulinDeliveryType: Codable {}
