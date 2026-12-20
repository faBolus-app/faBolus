import Foundation
import Testing

@testable import faBolusCore

/// The one rule every surface shows the cartridge by: the units, none on a cartridge the gauge says is empty,
/// and low from the gauge on a Mobi or from the low-insulin level on a t:slim.
struct CartridgeShownTests {
    @Test func anEmptyGaugeShowsNoUnitsWhateverTheLevel() {
        let empty = CartridgeShown(levelUnits: 12, plus: true, lowFrom: .gauge, gauge: .empty, lowThresholdUnits: 20)
        #expect(empty.units == 0)
        #expect(empty.unitsText == "0 U")
        #expect(empty.isLow && empty.isEmpty)
        #expect(empty.status == "Empty")
        let low = CartridgeShown(levelUnits: 30, plus: false, lowFrom: .gauge, gauge: .low, lowThresholdUnits: 10)
        #expect(low.units == 30 && low.unitsText == "30 U")
        #expect(low.isLow && low.status == "Low")
        // A gauge says nothing on a pump whose plan marks low from the level.
        let tslim = CartridgeShown(
            levelUnits: 30, plus: true, lowFrom: .threshold, gauge: .empty, lowThresholdUnits: 20)
        #expect(tslim.units == 30 && tslim.unitsText == "+30 U")
        #expect(!tslim.isLow && tslim.status == nil)
        #expect(
            CartridgeShown(levelUnits: 15, plus: false, lowFrom: .threshold, gauge: nil, lowThresholdUnits: 20).isLow)
    }

    /// Each value is judged on the window given: a gauge past it says nothing, and a level past it shows none.
    @Test func thePumpsValuesCountOnlyWhileCurrent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func observed<V>(_ v: V, age: TimeInterval) -> Observed<V> {
            Observed(v, measuredAt: now.addingTimeInterval(-age), receivedAt: now)
        }
        var pump = PumpState()
        pump.model = .mobi
        pump.reservoirUnits = observed(12, age: 60)
        pump.cartridgeGauge = observed(.empty, age: 60)
        #expect(pump.cartridgeShown(within: 600, now: now).units == 0)
        pump.cartridgeGauge = observed(.empty, age: 900)
        #expect(pump.cartridgeShown(within: 600, now: now).units == 12)
        pump.reservoirUnits = observed(12, age: 900)
        #expect(pump.cartridgeShown(within: 600, now: now).units == nil)
    }
}
