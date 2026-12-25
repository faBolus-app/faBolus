import Foundation
import Testing

@testable import faBolusCore

private typealias F = DoseFixtures

/// While the pump reports all insulin stopped, a bolus is held until it's resumed, on every pump and from every surface.
@Suite struct InsulinStoppedHoldTests {
    private static let window = FreshnessThresholds.standard.pumpStatusStaleAfter

    private func pump(_ basal: BasalDeliveryState?, age: TimeInterval = 30) -> PumpState {
        var pump = F.pump()
        pump.basalDeliveryState = basal.map { F.observed($0, age: age) }
        return pump
    }

    private func held(_ pump: PumpState) -> Bool { pump.reportsInsulinStopped(within: Self.window, now: F.now) }

    @Test(arguments: FixturePump.allCases) func aRecentStopHoldsABolus(_ fixture: FixturePump) {
        F.$under.withValue(fixture) {
            let context = F.context(pump: pump(.suspended))
            #expect(
                DoseComposer.availability(surface: .phoneUI, context: context) == .unavailable(.insulinStopped))
        }
    }

    /// Basal-IQ's pause and a zero temp rate stop the basal alone: the pump still delivers a bolus.
    @Test func onlyAFullStopHoldsOne() {
        #expect(held(pump(.suspended)))
        #expect(!held(pump(.basalIQSuspended)))
        #expect(!held(pump(.tempRate(unitsPerHour: 0, percent: 0))))
        #expect(!held(pump(.active(unitsPerHour: 0))))
        #expect(DoseComposer.availability(surface: .phoneUI, context: F.context(pump: pump(.basalIQSuspended))) == nil)
    }

    /// No recent read is no answer: a bolus is never held on what the pump said long ago, or never said.
    @Test func anOldOrMissingReadHoldsNothing() {
        #expect(!held(pump(.suspended, age: Self.window + 1)))
        #expect(!held(pump(nil)))
        #expect(DoseComposer.availability(surface: .phoneUI, context: F.context(pump: pump(nil))) == nil)
    }

    /// An outcome still unknown is said first: it's what the user has to settle, with insulin running or not.
    @Test func itNeverHidesAnUnknownOutcome() {
        let block = BolusBlock.unknownOutcome(since: F.now)
        let context = F.context(pump: pump(.suspended), bolusBlock: block)
        #expect(DoseComposer.availability(surface: .phoneUI, context: context) == .blocked(block))
    }

    @Test func theWordsSayWhatToDo() {
        #expect(
            DoseRefusal.unavailable(.insulinStopped).userMessage == "Insulin is stopped. Resume it before you bolus.")
    }
}
