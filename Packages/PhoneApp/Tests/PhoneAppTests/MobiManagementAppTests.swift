import Foundation
import PumpScript
import PumpSession
import TandemLink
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
    /// while locked sends nothing. Once the lock ends, it no longer says the pump is beeping.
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
        #expect(FindMyPumpCopy.message(model.findMyPumpResult) == nil)
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.soundsPlayed == 2)
    }

    /// A refusal shows the error and leaves the button unlocked.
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

    /// Unpairing a Mobi warns first that pairing it again needs its charging pad: the unpair question says so, and
    /// an unpair asked for without the warning sends nothing and forgets nothing. Once warned, it tells the pump
    /// first, then forgets it.
    @Test func unpairingAMobiWarnsAboutTheChargingPadThenTellsIt() async throws {
        let (phone, model) = await connected(.mobi())
        #expect(model.pumpWording.forgetButton == "Unpair this pump")
        #expect(model.pumpWording.forgetSecondQuestion?.confirm == "Unpair now")
        let warning = try #require(model.unpairWarning)
        #expect(warning == UnpairAdvisory.chargingPadWarning(for: .mobi))
        // The questions say it in fewer words than the warning, which the other ways of letting go of a pump show.
        #expect(model.forgetMessage.contains("nothing can change them until it's paired again"))
        #expect(model.forgetMessage.contains("needs its charging pad"))
        #expect(model.forgetMessage.contains(model.pumpWording.unknownOutcomeOutlivesForgetting))
        // The second question, the last before the pump is told, says it again.
        let second = try #require(model.forgetSecondMessage)
        #expect(second.contains("charging pad"))
        #expect(second.contains("any other app"))

        var refusal: String?
        await phone.driving(model) { refusal = await model.forgetPump() }
        #expect(refusal == warning)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing != nil)

        refusal = "not run"
        await phone.driving(model) { refusal = await model.forgetPump(chargingPadWarned: true) }
        #expect(refusal == nil)
        #expect(phone.mock.pump.toldToUnpair)
        #expect(model.pairing == nil)
        #expect(model.unpairWarning == nil, "nothing paired, nothing to warn about")
    }

    /// A full reset forgets the pump, so on a Mobi it is held for the same warning: without it nothing is sent,
    /// forgotten or erased.
    @Test func aFullResetOfAMobiWarnsAboutTheChargingPadFirst() async {
        let (phone, model) = await connected(.mobi())
        let warning = model.unpairWarning
        #expect(warning != nil)
        var result: AppModel.EraseResult = .erased
        await phone.driving(model) { result = await model.fullReset() }
        #expect(result == .refused(warning ?? ""))
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing != nil)

        await phone.driving(model) { result = await model.fullReset(chargingPadWarned: true) }
        #expect(result == .erased)
        #expect(phone.mock.pump.toldToUnpair)
        #expect(model.pairing == nil)
    }

    /// Pairing another pump in place of a Mobi forgets the Mobi, so it is warned about too, even with the Mobi out
    /// of reach (from the stored pairing). A new code for the Mobi itself isn't: it is in pairing mode, on its pad.
    @Test func pairingAnotherPumpInPlaceOfAMobiWarnsAboutTheChargingPad() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let same = AppModel.FoundPump(peripheralID: paired.peripheralID, name: paired.advertisedName, model: .mobi)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        let tslim = AppModel.FoundPump(peripheralID: UUID(), name: "tslim X2 ***123", model: .tslimX2)
        #expect(model.replacingPumpWarning(for: same) == nil)
        #expect(model.replacingPumpWarning(for: other) == model.unpairWarning)
        #expect(model.replacingPumpWarning(for: tslim) == model.unpairWarning)
        #expect(model.unpairWarning != nil)
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        #expect(model.replacingPumpWarning(for: other) != nil)
        #expect(await model.forgetPump() == model.unpairWarning)
        #expect(model.pairing != nil)
        await model.shutdown()
    }

    /// Pairs `found` in place of the paired pump, as the pairing sheet does: what `pair` returned, or what it threw.
    func replace(
        _ phone: Phone, _ model: AppModel, with found: AppModel.FoundPump, leavingUnsettledBolus: Bool = false,
        chargingPadWarned: Bool = true
    ) async -> String? {
        var outcome: String? = "not run"
        await phone.driving(model) {
            do {
                outcome = try await model.pair(
                    found, code: ScriptedPump.mobiCode, leavingUnsettledBolus: leavingUnsettledBolus,
                    chargingPadWarned: chargingPadWarned)
            } catch {
                outcome = "threw \(error)"
            }
        }
        return outcome
    }

    /// Where the session asked for a link to `found`, pairing it; nil if it never did.
    func connectIndex(_ phone: Phone, to found: AppModel.FoundPump) -> Int? {
        phone.mock.transport.commands.firstIndex(of: .connect(found.peripheralID))
    }

    /// Pairing another pump in place of a Mobi that can be reached tells the Mobi to unpair, as the unpair button
    /// does, then forgets it, and only then pairs the new one. The pairing scan closed the Mobi's link, so it is
    /// reconnected for that. Without the charging-pad warning nothing is sent or forgotten.
    @Test func pairingAnotherPumpTellsAReachableMobiToUnpairFirst() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        #expect(model.pumpRecentlyReachable, "it answered moments ago")

        #expect(await replace(phone, model, with: other, chargingPadWarned: false) == model.unpairWarning)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing?.peripheralID == paired.peripheralID)
        #expect(connectIndex(phone, to: other) == nil)
        // A code the new pump can't take is refused before the Mobi is let go.
        await #expect(throws: PumpSession.PairingRefusal.invalidCode) {
            try await model.pair(other, code: "12", chargingPadWarned: true)
        }
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing?.peripheralID == paired.peripheralID)

        #expect(await replace(phone, model, with: other) == nil)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).count == 1)
        #expect(phone.mock.pump.toldToUnpair)
        #expect(model.pairing == nil, "the Mobi is forgotten; the new pump isn't paired until it identifies")
        let connect = try #require(connectIndex(phone, to: other))
        let lastWrite = try #require(
            phone.mock.transport.commands.lastIndex {
                if case .write = $0 { return true }
                return false
            })
        #expect(lastWrite < connect, "the DisconnectPump went before the new pump was asked for")
        await model.shutdown()
    }

    /// A Mobi out of reach (silent past the window) is forgotten with nothing sent, and the new pump is paired.
    @Test func pairingAnotherPumpForgetsAMobiOutOfReachWithNothingSent() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        phone.mock.transport.pumpWalksAway()
        _ = await phone.until(model) { model.pump.link != .connected }
        await phone.run(model, for: AppModel.reachableWindow + 60, step: 30)
        #expect(!model.pumpRecentlyReachable)
        await model.scanForPumps()

        #expect(await replace(phone, model, with: other) == nil)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(!phone.mock.pump.toldToUnpair)
        #expect(model.pairing?.peripheralID != paired.peripheralID)
        #expect(connectIndex(phone, to: other) != nil)
        await model.shutdown()
    }

    /// While a bolus is in flight on a Mobi, an extended bolus's later part included, another pump isn't paired in
    /// its place: nothing is sent, and the Mobi stays paired, even with the user's choice to leave a bolus.
    @Test func aMobiIsNotReplacedWhileABolusRuns() async throws {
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
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)

        #expect(await replace(phone, model, with: other) == PumpWording.pairOtherRefusal)
        let leaving = await replace(phone, model, with: other, leavingUnsettledBolus: true)
        #expect(leaving == PumpWording.pairOtherRefusal, "a pump that can be reached is never left mid-bolus")
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing?.peripheralID == paired.peripheralID)
        #expect(connectIndex(phone, to: other) == nil)
        await model.shutdown()
    }

    /// A bolus started on the Mobi itself while the pairing scan had its link closed isn't known until the
    /// reconnected link reads it. The Mobi isn't told to unpair before that read, and the read refuses it.
    @Test func aBolusFoundOnlyOnceTheMobiIsBackRefusesTheReplace() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        phone.mock.pump.startBolus(id: 4242, milliunits: 20_000)

        #expect(await replace(phone, model, with: other) == PumpWording.pairOtherRefusal)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing?.peripheralID == paired.peripheralID)
        #expect(connectIndex(phone, to: other) == nil)
        await model.shutdown()
    }

    /// An extended bolus's later part running on the Mobi, started from another app so faBolus's ledger doesn't have
    /// it, is named only by ExtendedBolusStatus. The reconnected link's read finds it, and the replace is refused.
    @Test func anExtendedLaterPartFoundOnceTheMobiIsBackRefusesTheReplace() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        phone.mock.pump.startExtended(id: 4343, milliunits: 3000, seconds: 3600)

        #expect(await replace(phone, model, with: other) == PumpWording.pairOtherRefusal)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing?.peripheralID == paired.peripheralID)
        #expect(connectIndex(phone, to: other) == nil)
        await model.shutdown()
    }

    /// A Mobi heard from moments ago that doesn't come back within the wait is forgotten with nothing sent, and the
    /// new pump is paired: the sheet isn't held for a pump that has gone.
    @Test func aMobiThatDoesNotComeBackInTimeIsForgottenUntold() async throws {
        let (phone, model) = await connected(.mobi())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        phone.mock.transport.pumpWalksAway()
        #expect(model.pumpRecentlyReachable, "it answered moments ago")

        #expect(await replace(phone, model, with: other) == nil)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(!phone.mock.pump.toldToUnpair)
        #expect(model.pairing?.peripheralID != paired.peripheralID)
        #expect(connectIndex(phone, to: other) != nil)
        await model.shutdown()
    }

    /// A second pairing while a first lets the paired Mobi go (here, waiting for it to come back) is refused at once,
    /// with nothing changed; the first goes on and lets it go once.
    @Test func aSecondPairingWaitsForTheLetGo() async throws {
        let (phone, model) = await connected(.mobi())
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        phone.mock.transport.pumpWalksAway()
        var first: String? = "not run"
        var second: String? = "not run"
        await phone.driving(model) {
            let firstPairing = Task { @MainActor () -> String? in
                do { return try await model.pair(other, code: ScriptedPump.mobiCode, chargingPadWarned: true) } catch {
                    return "threw \(error)"
                }
            }
            for _ in 0..<1000 where !model.lettingGoOfPump { await Task.yield() }
            #expect(model.lettingGoOfPump, "the first pairing is letting the Mobi go")
            second = try? await model.pair(other, code: ScriptedPump.mobiCode, chargingPadWarned: true)
            #expect(model.pairing != nil, "the second changed nothing")
            first = await firstPairing.value
        }
        #expect(second == PumpWording.unpairUnderWay)
        #expect(first == nil)
        #expect(!model.lettingGoOfPump)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty, "it never came back to be told")
        #expect(connectIndex(phone, to: other) != nil)
        await model.shutdown()
    }

    /// Pairing another pump in place of a t:slim lets nothing go first: the t:slim isn't reconnected or told, and
    /// the new pump is asked for at once, as before.
    @Test func replacingATslimLetsNothingGoFirst() async throws {
        let (phone, model) = await connected(.tslimX2())
        let paired = try #require(model.pairing)
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "tslim X2 ***999", model: .tslimX2)
        #expect(!model.pairingLetsGoOfPairedPump(for: other))
        await model.scanForPumps()
        _ = await phone.until(model) { model.pump.link != .connected }
        let connectsBefore = phone.mock.transport.commands.filter { $0 == .connect(paired.peripheralID) }.count
        var outcome: String? = "not run"
        await phone.driving(model) { outcome = try? await model.pair(other, code: ScriptedPump.code) }
        #expect(outcome == nil)
        #expect(phone.mock.transport.commands.filter { $0 == .connect(paired.peripheralID) }.count == connectsBefore)
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(connectIndex(phone, to: other) != nil)
        await model.shutdown()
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
        await phone.driving(model) { refusal = await model.forgetPump(chargingPadWarned: true) }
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
        // Past the bolus warning, the charging-pad warning still holds it.
        #expect(await model.forgetPump(leavingUnsettledBolus: true) == model.unpairWarning)
        #expect(model.pairing != nil)
        var refusal: String? = "not run"
        await phone.driving(model) {
            refusal = await model.forgetPump(leavingUnsettledBolus: true, chargingPadWarned: true)
        }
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

    /// A t:slim offers no Find My Pump, and forgetting it sends nothing. It pairs from its own screen, so it gets no
    /// charging-pad warning: its unpair question reads as it did, and it is forgotten without one.
    @Test func aTslimHasNeither() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersFindMyPump)
        #expect(model.pumpWording.forgetButton == "Forget this pump")
        #expect(model.pumpWording.forgetSecondQuestion == nil)
        #expect(model.unpairWarning == nil)
        let w = model.pumpWording
        #expect(model.forgetMessage == "\(w.forgetBody) \(w.pairingAgain) " + w.unknownOutcomeOutlivesForgetting)
        #expect(model.forgetSecondMessage == nil, "asked once")
        let other = AppModel.FoundPump(peripheralID: UUID(), name: "Tandem Mobi 2", model: .mobi)
        #expect(model.replacingPumpWarning(for: other) == nil)
        await phone.driving(model) { await model.findMyPump() }
        #expect(phone.mock.pump.arrivals(of: FindMyPumpRequest.self).isEmpty)
        await phone.driving(model) { await model.forgetPump() }
        #expect(phone.mock.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(model.pairing == nil)
    }
}
