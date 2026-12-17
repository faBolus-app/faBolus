import Foundation
import Testing

@testable import faBolusCore

/// The pieces of the Mobi monitor that need no pump: the pairing steps, the recall list, the malfunction
/// copy, the bolus timing and the one place the build's support comes from.
struct MobiMonitorCoreTests {
    // MARK: Pairing steps

    @Test func thePairingStepIsTheManufacturerDatasLastByte() {
        #expect(PumpPairingStep(manufacturerData: [0x9D, 0x05, 0x00, 0x01, 0x11]) == .onChargingPad)
        #expect(PumpPairingStep(manufacturerData: [0x9D, 0x05, 0x00, 0x01, 0x12]) == .readyForCode)
        #expect(PumpPairingStep(manufacturerData: [0x9D, 0x05, 0x00]) == nil)
        #expect(PumpPairingStep(manufacturerData: nil) == nil)
        #expect(PumpPairingStep(manufacturerData: []) == nil)
    }

    /// The step shown follows the pumps heard: any ready for its code, else any on its pad; with no step
    /// heard, none is picked and the screen lists all three.
    @Test func thePairingPhaseFollowsThePumpsHeard() {
        #expect(MobiPairingPhase.current(steps: []) == nil)
        #expect(MobiPairingPhase.current(steps: [nil, nil]) == nil)
        #expect(MobiPairingPhase.current(steps: [.onChargingPad]) == .pressButtonTwice)
        #expect(MobiPairingPhase.current(steps: [nil, .onChargingPad, .readyForCode]) == .enterCode)
    }

    @Test func onlyAPumpWithoutAScreenGetsPairingStepsAndHelp() {
        let mobi = PumpWording(.mobi)
        #expect(mobi.pairingSteps?.count == MobiPairingPhase.allCases.count)
        #expect(mobi.pumpNotFoundHelp?.contains("Forget This Device") == true)
        #expect(PumpWording(.tslimX2).pairingSteps == nil)
        #expect(PumpWording(.tslimX2).pumpNotFoundHelp == nil)
        // Nothing about the button beyond picking the pump up and pressing it twice.
        for step in mobi.pairingSteps?.values ?? [:].values {
            #expect(!step.localizedCaseInsensitiveContains("hold"), "\(step)")
            #expect(!step.localizedCaseInsensitiveContains("seconds"), "\(step)")
        }
        #expect(PumpCapabilities.mobi.hasReusablePairingCode)
        #expect(!PumpCapabilities.tslimX2.hasReusablePairingCode)
    }

    // MARK: The recall list

    /// The bundled list loads (a missing file would pass every pump), and holds the FDA's serials.
    @Test func theBundledRecallListLoads() {
        let list = RecalledPumps.bundled
        #expect(list.count > 4000)
        #expect(list.contains(1_283_512))
        #expect(list.contains(1_494_123))
        #expect(!list.contains(1693))
    }

    /// Only a model whose capabilities check the list is checked, and only with a serial.
    @Test func onlyAMobiIsCheckedAgainstTheRecall() {
        let list = RecalledPumps(tsv: "Serial_number\tModel/Catalog\tUDI\r\n1283512\t1010750 \t389152350110\r\n")
        #expect(RecalledPumps.isRecalled(serial: 1_283_512, capabilities: .mobi, list: list))
        #expect(!RecalledPumps.isRecalled(serial: 1_283_513, capabilities: .mobi, list: list))
        #expect(!RecalledPumps.isRecalled(serial: nil, capabilities: .mobi, list: list))
        #expect(!RecalledPumps.isRecalled(serial: 1_283_512, capabilities: .tslimX2, list: list))
        #expect(!RecalledPumps.isRecalled(serial: 1_283_512, capabilities: .unknown, list: list))
    }

    // MARK: Malfunctions

    @Test func aMalfunctionGetsTandemsNameCodeAndNumber() {
        #expect(PumpMalfunctionCopy.code(id: 9, fault: 0x1234) == "9-0x1234")
        let detail = PumpMalfunctionCopy.detail(bit: 9)
        #expect(detail.contains("Motor malfunction"))
        #expect(detail.contains(PumpMalfunctionCopy.supportPhone))
        #expect(PumpMalfunctionCopy.detail(bit: 40).contains("Malfunction 40"))
        #expect(PumpMalfunctionCopy.names.count == 27)
        // The link the screen calls is the number it shows.
        let digits = PumpMalfunctionCopy.supportPhone.filter(\.isNumber)
        #expect(PumpMalfunctionCopy.supportPhoneURL?.absoluteString == "tel:" + digits)
    }

    // MARK: Timing

    /// A Mobi's bolus: 15 s requesting, then 28.75 s a unit below 10 U and 11.2 s a unit from 10 U.
    @Test func aMobisBolusTiming() throws {
        let timing = try #require(PumpReadPlan.mobi.bolusTiming)
        #expect(timing.pendingSeconds == 15)
        #expect(abs(timing.deliverySeconds(units: 2) - 57.49) < 0.01)
        #expect(abs(timing.deliverySeconds(units: 10) - 112.0) < 0.01)
        #expect(PumpReadPlan.tconnect.bolusTiming == nil)
        #expect(PumpReadPlan.tconnect.bolusRereadAfterExpectedEnd == nil)
    }

    // MARK: Support

    /// The build's support reaches an empty state through one initializer, and the shipped build connects
    /// to a t:slim and a Mobi.
    @Test func supportComesFromOnePlace() {
        let wide = PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2])
        #expect(PumpState(support: wide).support == wide)
        #expect(PumpState().support == .thisBuild)
        #expect(PumpSupport.thisBuild.connects == [.tslimX2, .mobi])
        #expect(
            PumpCapabilities.derive(
                model: .mobi, apiVersion: nil, features: [],
                support: PumpSupport(connects: [.tslimX2], delivers: [.tslimX2])
            ).canConnect
                == false)
        #expect(PumpCapabilities.derive(model: .mobi, apiVersion: nil, features: [], support: wide).canConnect)
        #expect(!PumpCapabilities.derive(model: .mobi, apiVersion: nil, features: [], support: wide).canDeliverBolus)
    }
}
