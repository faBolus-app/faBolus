//
//  Date.swift
//
//  Created by Nathan Racklyeft on 1/17/16.
//  Copyright © 2016 Nathan Racklyeft. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation


public extension Date {
    func dateFlooredToTimeInterval(_ interval: TimeInterval) -> Date {
        if interval == 0 {
            return self
        }

        return Date(timeIntervalSinceReferenceDate: floor(self.timeIntervalSinceReferenceDate / interval) * interval)
    }

    func dateCeiledToTimeInterval(_ interval: TimeInterval) -> Date {
        if interval == 0 {
            return self
        }

        return Date(timeIntervalSinceReferenceDate: ceil(self.timeIntervalSinceReferenceDate / interval) * interval)
    }
}
