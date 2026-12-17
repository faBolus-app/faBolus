import Foundation
import Testing

@testable import faBolusCore

/// The capability value is derived from the model, the API version and the feature bits, and is the one
/// place a model's differences live. The t:slim's values are what the app did before the value was derived.
struct PumpCapabilitiesTests {
    private static func api(_ major: Int, _ minor: Int) -> PumpAPIVersion { PumpAPIVersion(major: major, minor: minor) }

    /// The API versions a t:slim is known at, with nil for "not reported yet".
    private static let tslimVersions: [PumpAPIVersion?] = [
        nil, api(2, 1), api(2, 5), api(3, 0), api(3, 1), api(3, 2), api(3, 5), api(4, 0), api(4, 1), api(4, 2)
    ]

    @Test func aTslimConnectsAndDeliversAtEveryVersion() {
        for version in Self.tslimVersions {
            let caps = PumpCapabilities.derive(model: .tslimX2, apiVersion: version, features: [])
            #expect(caps.canConnect, "\(String(describing: version))")
            #expect(caps.canDeliverBolus, "\(String(describing: version))")
            #expect(caps.bolusMinimumUnits == 0.05)
            #expect(caps.bolusStepUnits == 0.05)
            #expect(caps.bolusMaximumUnits == nil, "only the pump's own max applies")
            #expect(!caps.supportsExtendedBolus)
            #expect(caps.pairingCodes == [.legacy16, .jpake6])
            #expect(!caps.hasReusablePairingCode)
            #expect(!caps.repairNeedsChargingPad)
            #expect(caps.hasOwnScreen)
            #expect(caps.controls == .ownScreen)
            #expect(caps.maxAlertEscalation == .none)
            #expect(caps.managementActions.isEmpty)
            #expect(!caps.acknowledgesAlertsOnDismiss, "a t:slim is cleared on its own screen")
            #expect(!caps.sendsUserInteractionOnForeground)
        }
    }

    /// The read forms t:connect asks a t:slim for, as PumpSession asked them before.
    @Test func aTslimsReadFormsFollowItsVersion() {
        func caps(_ v: PumpAPIVersion?) -> PumpCapabilities {
            PumpCapabilities.derive(model: .tslimX2, apiVersion: v, features: [])
        }
        // Last bolus: none before the version is known, B below 3.1, C from 3.1.
        #expect(caps(nil).lastBolusForm == nil)
        #expect(caps(Self.api(2, 5)).lastBolusForm == .b)
        #expect(caps(Self.api(3, 0)).lastBolusForm == .b)
        #expect(caps(Self.api(3, 1)).lastBolusForm == .c)
        #expect(caps(Self.api(4, 0)).lastBolusForm == .c)
        // CGM status: A, then B from 3.2, then A again from 4.1 (where t:connect reads C, which faBolus doesn't).
        #expect(caps(nil).cgmStatusForm == .a)
        #expect(caps(Self.api(3, 1)).cgmStatusForm == .a)
        #expect(caps(Self.api(3, 2)).cgmStatusForm == .b)
        #expect(caps(Self.api(4, 0)).cgmStatusForm == .b)
        #expect(caps(Self.api(4, 1)).cgmStatusForm == .a)
        // The grace period's time left: B below 4.1 with no floor, C from 4.1, nothing before the version.
        #expect(caps(nil).gracePeriodStatusForm == nil)
        #expect(caps(Self.api(2, 5)).gracePeriodStatusForm == .b)
        #expect(caps(Self.api(4, 0)).gracePeriodStatusForm == .b)
        #expect(caps(Self.api(4, 1)).gracePeriodStatusForm == .c)
        // UserInteraction on the bolus screen from 3.0.
        #expect(!caps(nil).sendsUserInteractionOnBolusScreen)
        #expect(!caps(Self.api(2, 5)).sendsUserInteractionOnBolusScreen)
        #expect(caps(Self.api(3, 0)).sendsUserInteractionOnBolusScreen)
        #expect(caps(Self.api(4, 0)).sendsUserInteractionOnBolusScreen)
    }

    /// This build connects and delivers to a Mobi inside Tandem's window (the owner's decision of 2026-12-16), and
    /// to none outside it; a remote boluses it too, its watch flow being built.
    @Test func thisBuildTakesAMobiInsideTandemsWindow() {
        for version in [Self.api(3, 8), Self.api(3, 11)] {
            let caps = PumpCapabilities.derive(model: .mobi, apiVersion: version, features: [])
            #expect(caps.canConnect && caps.canDeliverBolus, "\(String(describing: version))")
            #expect(caps.offersRemoteBolus, "\(String(describing: version))")
        }
        for version in [Self.api(3, 5), Self.api(4, 0)] {
            let caps = PumpCapabilities.derive(model: .mobi, apiVersion: version, features: [])
            #expect(!caps.canConnect && !caps.canDeliverBolus, "\(String(describing: version))")
        }
        // Before its version is known a Mobi may connect, and the version is checked then; no dose till it is.
        #expect(PumpCapabilities.mobi.canConnect && !PumpCapabilities.mobi.canDeliverBolus)
    }

    /// What a Mobi is once a build turns it on: Tandem's window (3.8 up to below 4.0), J-PAKE only with a
    /// fixed code, 0.05 to 25 U in 0.05 U steps, and the phone as its display.
    @Test func aMobiFollowsTandemsMobiApp() {
        let support = PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi])
        func caps(_ v: PumpAPIVersion?, _ f: PumpFeatures = []) -> PumpCapabilities {
            PumpCapabilities.derive(model: .mobi, apiVersion: v, features: f, support: support)
        }
        #expect(caps(nil).canConnect, "the version is checked once the pump says it")
        #expect(!caps(nil).canDeliverBolus, "a dose needs the version known")
        #expect(caps(Self.api(3, 8)).canDeliverBolus)
        #expect(caps(Self.api(3, 11)).canDeliverBolus)
        #expect(!caps(Self.api(3, 7)).canConnect)
        #expect(!caps(Self.api(4, 0)).canConnect)
        #expect(!caps(Self.api(4, 0)).canDeliverBolus)

        let mobi = caps(Self.api(3, 8))
        #expect(mobi.bolusMinimumUnits == 0.05)
        #expect(mobi.bolusStepUnits == 0.05)
        #expect(mobi.bolusMaximumUnits == 25)
        // Offered as Tandem's Mobi app offers it; delivery still needs `canDeliverBolus`.
        #expect(mobi.supportsExtendedBolus)
        #expect(mobi.pairingCodes == [.jpake6])
        #expect(mobi.hasReusablePairingCode)
        #expect(mobi.repairNeedsChargingPad)
        #expect(!mobi.hasOwnScreen)
        #expect(mobi.controls == .phoneIsDisplay)
        #expect(mobi.maxAlertEscalation == .critical, "no screen: its alarms repeat and sound until acknowledged")
        #expect(mobi.acknowledgesAlertsOnDismiss)
        #expect(mobi.sendsUserInteractionOnForeground)
        #expect(
            mobi.managementActions == Set(PumpManagementAction.allCases).subtracting([.developerWrites]),
            "Find My Pump as Tandem's: no feature bit; the developer writes only when a DEBUG build turns them on")
        #expect(mobi.lastBolusForm == .c)
        #expect(caps(nil).lastBolusForm == nil)
        #expect(mobi.cgmStatusForm == .b)
        #expect(caps(Self.api(3, 8), .dynamicCGMWarmUp).cgmStatusForm == .c)
        #expect(mobi.gracePeriodStatusForm == nil, "not known for a Mobi, so not read")
        #expect(!mobi.sendsUserInteractionOnBolusScreen)
    }

    /// A delivering build is never wider than a connecting one.
    @Test func aBuildDeliversOnlyToAModelItConnectsTo() {
        let support = PumpSupport(connects: [.tslimX2], delivers: [.tslimX2, .mobi])
        #expect(support.delivers == [.tslimX2])
        #expect(
            !PumpCapabilities.derive(model: .mobi, apiVersion: Self.api(3, 8), features: [], support: support)
                .canDeliverBolus)
        #expect(PumpSupport.thisBuild.connects == [.tslimX2, .mobi])
        #expect(PumpSupport.thisBuild.delivers == [.tslimX2, .mobi])
        #expect(PumpSupport.thisBuild.remoteDelivers == [.tslimX2, .mobi])
    }

    @Test func anUnknownPumpIsOfferedNothing() {
        for version in [nil, Self.api(3, 2), Self.api(4, 0)] {
            let caps = PumpCapabilities.derive(model: .unknown, apiVersion: version, features: [.dynamicCGMWarmUp])
            #expect(!caps.canConnect)
            #expect(!caps.canDeliverBolus)
            #expect(caps.pairingCodes.isEmpty)
            #expect(caps.lastBolusForm == nil)
            #expect(caps.gracePeriodStatusForm == nil)
            #expect(caps.controls == .unidentified)
            #expect(caps == .unknown)
        }
    }

    /// The state's value is derived from its model and the API version it holds.
    @Test func thePumpStateDerivesItsCapabilities() {
        var state = PumpState()
        #expect(state.capabilities == .unknown)
        state.model = .tslimX2
        #expect(state.capabilities == .tslimX2)
        let now = Date(timeIntervalSince1970: 0)
        state.apiVersion = Observed(Self.api(3, 2), measuredAt: now, receivedAt: now)
        #expect(
            state.capabilities == PumpCapabilities.derive(model: .tslimX2, apiVersion: Self.api(3, 2), features: []))
        #expect(state.capabilities.canDeliverBolus)
        state.model = .mobi
        #expect(!state.capabilities.canDeliverBolus)
    }

    /// Rounding to the pump's step gives what rounding to Tandem's step gave.
    @Test func roundingToTheCapabilityStepMatchesTandemsStep() {
        for hundredths in 0...2_500 {
            let units = Double(hundredths) / 100 + 0.003
            #expect(BolusVolume.roundedDown(units, step: 0.05) == BolusVolume.roundedDown(units))
        }
        #expect(BolusVolume.roundedDown(2.30, step: 0.05) == 2.30)
        #expect(BolusVolume.roundedDown(1, step: 0) == 0)
        #expect(BolusVolume.roundedDown(1, step: 2) == 0)
    }
}
