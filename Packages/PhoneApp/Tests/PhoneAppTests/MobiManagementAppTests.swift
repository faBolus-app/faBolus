import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Managing a pump with no screen from the app: Find My Pump, with its button locked for 10 s after a press,
/// and unpairing that tells the pump first. A t:slim gets neither.
@MainActor
@Suite struct MobiManagementAppTests {
    func connected(_ profile: ScriptedPump.Profile) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        return (phone, model)
    }

    /// A press the pump takes makes it beep, says so and locks the button for 10 s; a press
    /// while locked sends nothing.
    @Test func findMyPumpLocksForTenSeconds() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.offersFindMyPump)
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.soundsPlayed == 1)
        #expect(FindMyPumpCopy.message(model.findMyPumpResult) == FindMyPumpCopy.sent)
        #expect(model.findMyPumpLocked)
        await model.findMyPump()
        #expect(phone.mock.pump.arrivals(of: FindMyPumpRequest.self).count == 1, "locked")
        #expect(await phone.until(model) { !model.findMyPumpLocked })
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.soundsPlayed == 2)
    }

    /// A refusal shows the error and leaves the button unlocked, as Tandem's app does.
    @Test func aRefusedFindMyPumpShowsTheError() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.playSoundStatus = 1
        await phone.driving(model) { await model.findMyPump() }
        #expect(FindMyPumpCopy.message(model.findMyPumpResult) == FindMyPumpCopy.failed)
        #expect(!model.findMyPumpLocked)
        phone.mock.pump.playSoundStatus = 0
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.soundsPlayed == 1)
    }

    /// Unpairing a Mobi tells it first, then forgets it.
    @Test func unpairingAMobiTellsIt() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.pumpWording.forgetButton == "Unpair this pump")
        #expect(model.pumpWording.forgetSecondQuestion?.confirm == "Unpair now")
        await phone.driving(model) { await model.forgetPump() }
        #expect(phone.mock.pump.toldToUnpair)
        #expect(model.pairing == nil)
    }

    /// While an extended bolus's later part runs, which blocks no bolus all now, a Mobi isn't unpaired: only the
    /// app can stop that bolus. Once it is cancelled, the Mobi is unpaired.
    @Test func aMobiIsNotUnpairedWhileABolusRuns() async throws {
        let phone = Phone(profile: .mobi())
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        let flow = BolusFlow(model: model)
        flow.mode = .units
        flow.unitsTyped("2")
        await phone.driving(model) { await flow.confirm() }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.driving(model) { await flow.deliver(extended: .initial) }
        await phone.run(model, for: phone.mock.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(phone.mock.pump.activeExtended != nil && phone.mock.pump.activeBolus == nil)
        await model.refreshBolusBlock()
        #expect(model.bolusBlock == nil, "the later part blocks no bolus all now")

        #expect(await model.forgetPump() == model.pumpWording.forgetRefusal)
        #expect(model.pairing != nil)
        #expect(!phone.mock.pump.toldToUnpair)

        let extended = try #require(model.cancellableBoluses.first)
        #expect(await model.cancelBolus(bolusId: extended.bolusId) == .cancelled)
        await phone.run(model, for: 30, step: 1)
        var refusal: String? = "not run"
        await phone.driving(model) { refusal = await model.forgetPump() }
        #expect(refusal == nil)
        #expect(phone.mock.pump.toldToUnpair)
        #expect(model.pairing == nil)
        await model.shutdown()
    }

    /// A Mobi that can't be reached, its last bolus unknown, is unpaired only after the warning, and the unknown
    /// outcome stays blocking.
    @Test func anUnreachableMobiIsLeftOnlyAfterTheWarning() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        let request = DoseRequest(id: "lost", origin: .phone, shape: .now(units: 1))
        _ = try await model.ledger.begin(request, usedIncludedStaleBG: false, now: model.now)
        _ = try await model.ledger.markAccepted(request.ledgerKey, bolusId: 9, pumpKey: "mobi", now: model.now)
        _ = try await model.ledger.markUnknown(request.ledgerKey, now: model.now)
        // Just gone, it may only be reconnecting: it is still held as a pump that can be reached.
        #expect(await model.leavePumpBlock() == .bolusOnReachablePump)
        #expect(await model.forgetPump() == model.pumpWording.forgetRefusal)
        // A new code for that same pump is never held: it is the way back to the bolus on it. Another pump waits.
        let paired = try #require(model.pairing)
        let same = AppModel.FoundPump(peripheralID: paired.peripheralID, name: paired.advertisedName, model: .mobi)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        #expect(await model.pairingBlock(for: same) == nil)
        #expect(await model.pairingBlock(for: other) == .bolusOnReachablePump)
        // With the link down, looking for pumps closes nothing, so the pairing sheet opens.
        #expect(await model.pairingScanBlock() == nil)
        // Silent for longer than the window, it counts as dead or lost, whatever the link says.
        await phone.run(model, for: AppModel.reachableWindow + 60, step: 30)
        #expect(model.pump.link != .connected)
        #expect(await model.leavePumpBlock() == .bolusOnUnreachablePump)
        #expect(await model.forgetPump() == PumpWording.unreachableBolusBody)
        #expect(model.pairing != nil)
        var refusal: String? = "not run"
        await phone.driving(model) { refusal = await model.forgetPump(leavingUnsettledBolus: true) }
        #expect(refusal == nil)
        #expect(model.pairing == nil)
        #expect(await model.ledger.block != nil)
        await model.shutdown()
    }

    /// Looking for pumps closes a link that is up, so pairing waits while a linked Mobi has a bolus going or
    /// unsettled; a Mobi that rejects faBolus's pairing counts as unreachable at once, whatever it last answered.
    @Test func pairingWaitsOnALinkedMobiAndARejectingOneIsUnreachable() async throws {
        let (phone, model) = await connected(.mobi())
        let request = DoseRequest(id: "held", origin: .phone, shape: .now(units: 1))
        _ = try await model.ledger.begin(request, usedIncludedStaleBG: false, now: model.now)
        _ = try await model.ledger.markAccepted(request.ledgerKey, bolusId: 9, pumpKey: "mobi", now: model.now)
        _ = try await model.ledger.markUnknown(request.ledgerKey, now: model.now)
        #expect(await model.pairingScanBlock() == PumpWording.pairWhileLinkedRefusal)
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        #expect(await model.leavePumpBlock() == .bolusOnReachablePump)
        model.lastDisconnect = .authenticationFailed
        #expect(await model.leavePumpBlock() == .bolusOnUnreachablePump)
        await model.shutdown()
    }

    /// A t:slim offers no Find My Pump, and forgetting it sends nothing.
    @Test func aTslimHasNeither() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersFindMyPump)
        #expect(model.pumpWording.forgetButton == "Forget this pump")
        #expect(model.pumpWording.forgetSecondQuestion == nil)
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.arrivals(of: FindMyPumpRequest.self).isEmpty)
        await phone.driving(model) { await model.forgetPump() }
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing == nil)
    }
}
