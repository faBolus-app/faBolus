import Foundation
import Testing
@testable import faBolusCore

/// The declared set of consequential pump writes. Pins the enumeration and its gate classification so a
/// write can't be added without a decided gate.
@Suite struct GatedPumpWriteTests {

    private func names(_ g: GatedPumpWrite.Gate) -> Set<String> {
        Set(GatedPumpWrite.allCases.filter { $0.gate == g }.map(\.rawValue))
    }

    @Test func declaredSetIsStableAndFullyClassified() {
        // Pin the size: adding a reachable pump-write entry point without classifying it here fails visibly.
        #expect(GatedPumpWrite.allCases.count == 8)
        for w in GatedPumpWrite.allCases { _ = w.gate }  // exhaustive switch → also proves no crash
    }

    @Test func gatePartitionsMatchTheFunnels() {
        #expect(names(.ledgeredDelivery) == ["deliverBolus", "deliverExtendedBolus"])
        // Cancel is a safety stop and dismiss is low-risk: neither is ever blocked by a gate.
        #expect(
            names(.alwaysAllowed) == ["cancelBolus", "dismissNotification", "acknowledgeMalfunction", "unpairOnPump"])
        #expect(names(.pumpManagement) == ["findMyPump", "setPumpClock"])
        // The partition is total and disjoint.
        #expect(
            GatedPumpWrite.Gate.allCases.map { names($0).count }.reduce(0, +) == GatedPumpWrite.allCases.count)
    }

    /// Only delivery needs a capability; cancel and dismiss never do, on any model.
    @Test func onlyDeliveryNeedsACapability() {
        for caps in [PumpCapabilities.tslimX2, .mobi, .unknown] {
            #expect(GatedPumpWrite.cancelBolus.hasRequiredCapability(in: caps))
            #expect(GatedPumpWrite.dismissNotification.hasRequiredCapability(in: caps))
        }
        #expect(GatedPumpWrite.deliverBolus.hasRequiredCapability(in: .tslimX2))
        #expect(!GatedPumpWrite.deliverBolus.hasRequiredCapability(in: .mobi))
        #expect(!GatedPumpWrite.deliverBolus.hasRequiredCapability(in: .unknown))
        #expect(!GatedPumpWrite.deliverExtendedBolus.hasRequiredCapability(in: .tslimX2))
    }

    /// The management writes need a pump managed that way: a Mobi, never a t:slim or an unknown pump.
    @Test func managementNeedsAMobi() {
        for w in [GatedPumpWrite.acknowledgeMalfunction, .unpairOnPump, .findMyPump, .setPumpClock] {
            #expect(w.hasRequiredCapability(in: .mobi), "\(w)")
            #expect(!w.hasRequiredCapability(in: .tslimX2), "\(w)")
            #expect(!w.hasRequiredCapability(in: .unknown), "\(w)")
            #expect(w.isPhoneOnly)
        }
    }
}

/// What the notice and the logbook say a clock change moved.
@Suite struct PumpClockChangeTests {
    @Test func theMovementIsInHoursAndMinutes() {
        let at = Date(timeIntervalSince1970: 0)
        #expect(PumpClockChange(movedBySeconds: 3600, at: at).movement == "Moved forward 1 h")
        #expect(PumpClockChange(movedBySeconds: -7500, at: at).movement == "Moved back 2 h 5 min")
        #expect(PumpClockChange(movedBySeconds: 61, at: at).movement == "Moved forward 1 min")
        #expect(PumpClockChange(movedBySeconds: -20, at: at).movement == "Moved back 1 min")
        #expect(
            PumpClockChange(movedBySeconds: 3 * 3600, at: at).notice
                == "faBolus set the pump's clock to this phone's time. Moved forward 3 h.")
    }
}
