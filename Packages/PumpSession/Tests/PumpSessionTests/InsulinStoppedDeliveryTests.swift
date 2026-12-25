import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")

/// The last check before a bolus goes: insulin stopped after the dose was reviewed holds it.
@MainActor
@Suite struct InsulinStoppedDeliveryTests {
    /// The stop came after the session's last read of the basal: a Mobi is asked again, so nothing is sent.
    @Test func aStopSinceTheReviewHoldsTheBolus() async {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        rig.pump.suspended = true
        #expect(await rig.session.state.basalDeliveryState?.value != .suspended)
        _ = await rig.session.deliver(composed(1.0))
        #expect(
            await rig.session.ledger.ledger.outcome(key) == .failed(reason: PumpSession.insulinStoppedReason))
        #expect(rig.pump.arrivals(of: BolusPermissionRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        // Nothing went in, so nothing is left to settle.
        #expect(await rig.session.ledger.block == nil)
    }

    /// Resumed, the same pump takes one.
    @Test func aBolusGoesOnceInsulinIsResumed() async {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        rig.pump.suspended = true
        _ = await rig.session.deliver(composed(1.0))
        rig.pump.suspended = false
        _ = await rig.session.deliver(composed(1.0, id: "phone-2"))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 1)
    }

    /// Basal-IQ's pause stops the basal alone.
    @Test func basalIQsPauseHoldsNothing() async {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.unsupportedReads = []
                $0.basalIcon = 5
            })
        await rig.startHeld()
        _ = await rig.session.deliver(composed(1.0))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 1)
    }

    /// A pump with its own screen isn't asked again: what it last reported decides.
    @Test func aTslimsReportedStopHoldsTheBolus() async {
        let rig = Rig(configure: { $0.basalIcon = 4 })
        await rig.startHeld()
        #expect(await rig.session.state.basalDeliveryState?.value == .suspended)
        _ = await rig.session.deliver(composed(1.0))
        #expect(
            await rig.session.ledger.ledger.outcome(key) == .failed(reason: PumpSession.insulinStoppedReason))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
    }
}
