//
//  LoopUnitTests.swift
//  LoopAlgorithm
//
//  Created by Cameron Ingham on 11/12/24.
//  Ported to faBolus from LoopKit/LoopAlgorithm aa0be3e36a9d0095368c6112ef87482ad22e09d6 (MIT).
//

import XCTest
@testable import GlucoseEffects
#if canImport(HealthKit)
import HealthKit

class LoopUnitTests: XCTestCase {

    func testUnitStrings() {
        let mgPerDL = HKUnit.gramUnit(with: .milli).unitDivided(by: .literUnit(with: .deci))
        let mmolPerL = HKUnit.moleUnit(with: .milli, molarMass: HKUnitMolarMassBloodGlucose).unitDivided(by: .liter())
        let pairs: [(unit: LoopUnit, hkUnit: HKUnit)] = [
            (.gram, HKUnit.gram()),
            (.gramsPerUnit, HKUnit.gram().unitDivided(by: .internationalUnit())),
            (.internationalUnit, HKUnit.internationalUnit()),
            (.internationalUnitsPerHour, HKUnit.internationalUnit().unitDivided(by: .hour())),
            (.milligramsPerDeciliter, mgPerDL),
            (.milligramsPerDeciliterPerSecond, mgPerDL.unitDivided(by: .second())),
            (.milligramsPerDeciliterPerMinute, mgPerDL.unitDivided(by: .minute())),
            (.milligramsPerDeciliterPerInternationalUnit, mgPerDL.unitDivided(by: .internationalUnit())),
            (.millimolesPerLiter, mmolPerL),
            (.millimolesPerLiterPerSecond, mmolPerL.unitDivided(by: .second())),
            (.millimolesPerLiterPerMinute, mmolPerL.unitDivided(by: .minute())),
            (.millimolesPerLiterPerInternationalUnit, mmolPerL.unitDivided(by: .internationalUnit())),
            (.percent, HKUnit.percent()),
            (.hour, HKUnit.hour()),
            (.minute, HKUnit.minute()),
            (.second, HKUnit.second())
        ]
        for (unit, hkUnit) in pairs {
            testUnitString(unit: unit, hkUnit: hkUnit)
            testUnitStringConversion(unit: unit, hkUnit: hkUnit)
        }
    }

    func testTimeConversion() {
        var unit1 = LoopUnit.second
        var unit2 = LoopUnit.minute
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), 60)

        unit1 = LoopUnit.milligramsPerDeciliterPerSecond
        unit2 = LoopUnit.milligramsPerDeciliterPerMinute
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), 1 / 60)

        unit1 = LoopUnit.millimolesPerLiterPerSecond
        unit2 = LoopUnit.millimolesPerLiterPerMinute
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), 1 / 60)

        unit1 = LoopUnit.minute
        unit2 = LoopUnit.hour
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), 60)

        unit1 = LoopUnit.second
        unit2 = LoopUnit.hour
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / 3600)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), 3600)
    }

    func testGlucoseConversion() {
        var unit1 = LoopUnit.milligramsPerDeciliter
        var unit2 = LoopUnit.millimolesPerLiter
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible)

        unit1 = LoopUnit.milligramsPerDeciliterPerSecond
        unit2 = LoopUnit.millimolesPerLiterPerSecond
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible)

        unit1 = LoopUnit.milligramsPerDeciliterPerMinute
        unit2 = LoopUnit.millimolesPerLiterPerMinute
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible)

        unit1 = LoopUnit.milligramsPerDeciliterPerInternationalUnit
        unit2 = LoopUnit.millimolesPerLiterPerInternationalUnit
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible)

        unit1 = LoopUnit.milligramsPerDeciliterPerMinute
        unit2 = LoopUnit.millimolesPerLiterPerSecond
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible / 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible * 60)

        unit1 = LoopUnit.milligramsPerDeciliterPerSecond
        unit2 = LoopUnit.millimolesPerLiterPerMinute
        XCTAssertEqual(unit1.conversionFactor(toUnit: unit2), 1 / UnitMolarMassBloodGlucoseDivisible * 60)
        XCTAssertEqual(unit2.conversionFactor(toUnit: unit1), UnitMolarMassBloodGlucoseDivisible / 60)

        let quantity1 = LoopQuantity(unit: .millimolesPerLiter, doubleValue: 4)
        let quantity2 = LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: 72.06235200002165)
        XCTAssertEqual(quantity1, quantity2)
    }

    /// The conversion table is maintained by hand, so check every pair against HealthKit,
    /// which does the dimensional analysis for us. This guards against transcription errors
    /// like the inverted time factor that made mg/dL·s -> mmol/L·min 3600x too small.
    func testConversionFactorsMatchHealthKit() {
        for source in LoopUnit.allCases {
            for target in LoopUnit.allCases {
                let context = "\(source.unitString) -> \(target.unitString)"
                let one = HKQuantity(unit: HKUnit(from: source.unitString), doubleValue: 1)
                let hkTarget = HKUnit(from: target.unitString)
                let convertible = one.is(compatibleWith: hkTarget)

                guard let factor = source.conversionFactor(toUnit: target) else {
                    XCTAssertFalse(convertible, "\(context) is convertible in HealthKit but returned nil")
                    continue
                }

                guard convertible else {
                    XCTFail("\(context) returned a factor but is not convertible in HealthKit")
                    continue
                }

                let expected = one.doubleValue(for: hkTarget)
                XCTAssertEqual(factor, expected, accuracy: max(abs(expected) * 1e-12, .ulpOfOne), context)
            }
        }
    }
}

extension LoopUnitTests {
    private func testUnitString(unit: LoopUnit, hkUnit: HKUnit) {
        XCTAssertEqual(unit.unitString, hkUnit.unitString, "\(unit)")
    }

    private func testUnitStringConversion(unit: LoopUnit, hkUnit: HKUnit) {
        let hkUnitFromLoopUnit = HKUnit(from: unit.unitString)
        XCTAssertEqual(hkUnitFromLoopUnit, hkUnit, "\(unit)")

        let loopUnitFromHKUnit = LoopUnit(from: hkUnit.unitString)
        XCTAssertEqual(loopUnitFromHKUnit, unit, "\(unit)")
    }
}
#endif
