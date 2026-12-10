//
//  MissedMealNotification.swift
//  Loop
//
//  Created by Anna Quinlan on 11/18/22.
//  Copyright © 2022 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/Loop ed1e894b38be3c0ad746e8b77b11f71005478cf5 (MIT).
//

import Foundation

/// Information about a missed meal notification
public struct MissedMealNotification: Equatable, Codable, Sendable {
    public let deliveryTime: Date
    public let carbAmount: Double

    public init(deliveryTime: Date, carbAmount: Double) {
        self.deliveryTime = deliveryTime
        self.carbAmount = carbAmount
    }
}
