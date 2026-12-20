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
        #expect(GatedPumpWrite.allCases.count == 24)
        for w in GatedPumpWrite.allCases { _ = w.gate }  // exhaustive switch → also proves no crash
    }

    @Test func gatePartitionsMatchTheFunnels() {
        #expect(names(.ledgeredDelivery) == ["deliverBolus", "deliverExtendedBolus"])
        // Cancel is a safety stop and dismiss is low-risk: neither is ever blocked by a gate.
        #expect(
            names(.alwaysAllowed) == [
                "cancelBolus", "dismissNotification", "acknowledgeMalfunction", "unpairOnPump", "suspendInsulin"
            ])
        #expect(
            names(.pumpManagement) == [
                "findMyPump", "setPumpClock", "manageCGMSession", "calibrateCGM", "resumeInsulin", "cartridgeAndFill",
                "setTempBasal", "stopTempBasal", "setControlIQActivity", "editSleepSchedule", "editProfiles",
                "activateProfile", "editPumpAlerts", "editDeliveryLimits", "editControlIQSettings", "editQuickBolus",
                "debugPumpWrite"
            ])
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
        for w in [
            GatedPumpWrite.acknowledgeMalfunction, .unpairOnPump, .findMyPump, .setPumpClock, .manageCGMSession,
            .calibrateCGM, .suspendInsulin, .resumeInsulin, .cartridgeAndFill, .setTempBasal, .stopTempBasal,
            .setControlIQActivity, .editSleepSchedule, .editProfiles, .activateProfile, .editPumpAlerts,
            .editDeliveryLimits, .editControlIQSettings, .editQuickBolus
        ] {
            #expect(w.hasRequiredCapability(in: .mobi), "\(w)")
            #expect(!w.hasRequiredCapability(in: .tslimX2), "\(w)")
            #expect(!w.hasRequiredCapability(in: .unknown), "\(w)")
            #expect(w.isPhoneOnly)
        }
    }

    /// The developer writes need their own capability, which a Mobi lacks until a DEBUG build turns it on, and a
    /// t:slim never has.
    @Test func theDeveloperWritesNeedTheirOwnCapability() {
        #expect(GatedPumpWrite.debugPumpWrite.isPhoneOnly)
        for caps in [PumpCapabilities.tslimX2, .mobi, .unknown] {
            #expect(!GatedPumpWrite.debugPumpWrite.hasRequiredCapability(in: caps))
        }
        var caps = PumpCapabilities.mobi
        caps.managementActions.insert(.developerWrites)
        #expect(GatedPumpWrite.debugPumpWrite.hasRequiredCapability(in: caps))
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

/// The Dexcom entries, checked as Tandem's Mobi app checks them.
@Suite struct DexcomSensorEntryTests {
    @Test func transmitterIDs() {
        #expect(DexcomSensorEntry.isTransmitterID("8ABC12"))
        #expect(!DexcomSensorEntry.isTransmitterID("7ABC12"), "starts with 8")
        for letter in ["I", "O", "V", "Z"] {
            #expect(!DexcomSensorEntry.acceptsTransmitterIDInput("8A\(letter)"), "no \(letter)")
        }
        #expect(DexcomSensorEntry.acceptsTransmitterIDInput("8ab"), "upper-cased as typed")
        #expect(!DexcomSensorEntry.acceptsTransmitterIDInput("8ABC123"), "at most 6")
        #expect(!DexcomSensorEntry.transmitterIsSet("000001"))
        #expect(!DexcomSensorEntry.transmitterIsSet(" "))
        #expect(DexcomSensorEntry.transmitterIsSet("8ABC12"))
    }

    @Test func sensorCodes() {
        #expect(DexcomSensorEntry.sensorCode("") == 0)
        #expect(DexcomSensorEntry.sensorCode("9311") == 9311)
        #expect(DexcomSensorEntry.sensorCode("931") == nil)
        #expect(DexcomSensorEntry.sensorCode("93a1") == nil)
    }

    @Test func g7PairingCodes() {
        #expect(DexcomSensorEntry.invalidG7PairingCodes.count == 240)
        #expect(DexcomSensorEntry.isG7PairingCode("1234"))
        #expect(!DexcomSensorEntry.isG7PairingCode("6666"))
        #expect(!DexcomSensorEntry.isG7PairingCode("123"))
        #expect(DexcomSensorEntry.invalidG7PairingCodes.allSatisfy { $0.allSatisfy("0689".contains) })
        // A code that reads the same upside down can't be mistaken for another, so it is taken.
        #expect(DexcomSensorEntry.isG7PairingCode("0690") && DexcomSensorEntry.isG7PairingCode("8888"))
        #expect(!DexcomSensorEntry.isG7PairingCode("0686"))
    }
}

@Suite struct CannulaFillTests {
    @Test func theFillIsTandemsRange() {
        #expect(CannulaFill.milliunits(0.3) == 300)
        #expect(CannulaFill.milliunits(1.0) == 1000)
        #expect(CannulaFill.milliunits(0.1) == 100)
        #expect(CannulaFill.milliunits(1.05) == nil)
        #expect(CannulaFill.milliunits(0.05) == nil)
    }
}
