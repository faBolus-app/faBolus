//
//  ExponentialInsulinModelPreset.swift
//  LoopAlgorithm
//
//  Copyright © 2017 LoopKit Authors. All rights reserved.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import Foundation

public enum ExponentialInsulinModelPreset: String, Codable, Sendable {
    case rapidActingAdult
    case rapidActingChild
    case fiasp
    case lyumjev
    case afrezza
}


// MARK: - Model generation
extension ExponentialInsulinModelPreset {
    public var actionDuration: TimeInterval {
        switch self {
        case .rapidActingAdult:
            return .minutes(360)
        case .rapidActingChild:
            return .minutes(360)
        case .fiasp:
            return .minutes(360)
        case .lyumjev:
            return .minutes(360)
        case .afrezza:
            return .minutes(300)
        }
    }

    public var peakActivity: TimeInterval {
        switch self {
        case .rapidActingAdult:
            return .minutes(75)
        case .rapidActingChild:
            return .minutes(65)
        case .fiasp:
            return .minutes(55)
        case .lyumjev:
            return .minutes(55)
        case .afrezza:
            return .minutes(29)
        }
    }

    public var delay: TimeInterval {
        switch self {
        case .rapidActingAdult:
            return .minutes(10)
        case .rapidActingChild:
            return .minutes(10)
        case .fiasp:
            return .minutes(10)
        case .lyumjev:
            return .minutes(10)
        case .afrezza:
            return .minutes(10)
        }
    }

    public var model: InsulinModel {
        return exponentialModel
    }

    // Built once per preset: percentEffectRemaining runs for every dose at every forecast step.
    private var exponentialModel: ExponentialInsulinModel {
        switch self {
        case .rapidActingAdult:
            return Self.rapidActingAdultModel
        case .rapidActingChild:
            return Self.rapidActingChildModel
        case .fiasp:
            return Self.fiaspModel
        case .lyumjev:
            return Self.lyumjevModel
        case .afrezza:
            return Self.afrezzaModel
        }
    }

    private static let rapidActingAdultModel = rapidActingAdult.makeModel()
    private static let rapidActingChildModel = rapidActingChild.makeModel()
    private static let fiaspModel = fiasp.makeModel()
    private static let lyumjevModel = lyumjev.makeModel()
    private static let afrezzaModel = afrezza.makeModel()

    private func makeModel() -> ExponentialInsulinModel {
        ExponentialInsulinModel(actionDuration: actionDuration, peakActivityTime: peakActivity, delay: delay)
    }
}


extension ExponentialInsulinModelPreset: InsulinModel {
    public var effectDuration: TimeInterval {
        return exponentialModel.effectDuration
    }

    public func percentEffectRemaining(at time: TimeInterval) -> Double {
        return exponentialModel.percentEffectRemaining(at: time)
    }
}
