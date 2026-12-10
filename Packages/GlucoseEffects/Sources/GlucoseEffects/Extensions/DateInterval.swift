//
//  DateInterval.swift
//  LoopAlgorithm
//
//  Created by Pete Schwamb on 10/16/24.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//
import Foundation

extension DateInterval {
    func extendedForSimulation(_ delta: TimeInterval? = nil) -> DateInterval {
        let delta = delta ?? GlucoseMath.defaultDelta
        return DateInterval(start: start.dateFlooredToTimeInterval(delta), end: end.dateCeiledToTimeInterval(delta))
    }

    func extendedToInclude(_ date: Date) -> DateInterval {
        return DateInterval(start: min(start, date), end: max(end, date))
    }

    func extendedToInclude(_ interval: DateInterval) -> DateInterval {
        return DateInterval(start: min(start, interval.start), end: max(end, interval.end))
    }
}
