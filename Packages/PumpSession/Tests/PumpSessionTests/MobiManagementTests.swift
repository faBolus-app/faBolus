import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A pump with no screen is managed from the phone: its malfunction is acknowledged to it, it is told to
/// unpair before it is forgotten, and Find My Pump makes it beep. A t:slim gets none of these writes.
@MainActor
@Suite struct MobiManagementTests {
    /// Malfunction 9 is the motor's.
    static let motor = 9

    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func malfunction(_ rig: Rig) async -> PumpAlert? {
        (await rig.session.state.alerts?.value ?? []).first { $0.isMalfunction && $0.id == Self.motor }
    }

    func acknowledge(_ rig: Rig, _ alert: PumpAlert) async -> DismissOutcome? {
        let session = rig.session
        return await rig.run(upTo: 30) { await session.acknowledgeMalfunction(alert) }
    }

    func motorRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in })
        async -> Rig
    {
        await heldRig(model) {
            $0.highestAam = (UInt32(Self.motor), 0x1234)
            $0.malfunctionBitmap = 1 << UInt64(Self.motor)
            configure($0)
        }
    }

    // MARK: - The malfunction acknowledgement

    /// The acknowledgement names the malfunction HighestAAM names, kind 4 with no extra action, and counts only
    /// once the pump's unacknowledged malfunctions no longer have it. The malfunction itself stays: it stops the
    /// pump for good.
    @Test func aMobisMalfunctionIsAcknowledgedOnceItsUnacknowledgedBitClears() async throws {
        let rig = await motorRig()
        #expect(rig.pump.unacknowledgedMalfunctions == 1 << UInt64(Self.motor))
        let alert = try #require(await malfunction(rig))
        #expect(await acknowledge(rig, alert) == .cleared)
        let sent = rig.pump.arrivals(of: DismissNotificationRequest.self).map { Array($0.cargo.prefix(6)) }
        #expect(sent == [[9, 0, 0, 0, 4, 0]])
        #expect(rig.pump.arrivals(of: ActiveAamBitsRequest.self).map(\.cargo) == [[4]])
        #expect(rig.pump.unacknowledgedMalfunctions == 0)
        #expect(await malfunction(rig) != nil, "a malfunction stays after its acknowledgement")
    }

    /// The pump refuses it: refused, and still unacknowledged.
    @Test func aRefusedAcknowledgementIsRefused() async throws {
        let rig = await motorRig { $0.malfunctionAcknowledgementStatus = 1 }
        let alert = try #require(await malfunction(rig))
        #expect(await acknowledge(rig, alert) == .refused)
        #expect(rig.pump.arrivals(of: ActiveAamBitsRequest.self).isEmpty)
        #expect(rig.pump.unacknowledgedMalfunctions != 0)
    }

    /// The pump takes it but its read still has the bit: not acknowledged.
    @Test func aBitStillSetAfterTheAcknowledgementIsNotCleared() async throws {
        let rig = await motorRig()
        let alert = try #require(await malfunction(rig))
        let stillSet = [UInt8](le64Bytes(1 << UInt64(Self.motor))) + le64Bytes(1 << UInt64(Self.motor)) + [4]
        rig.pump.answers[MessageKey(ActiveAamBitsRequest.self)] = .cargo(stillSet)
        #expect(await acknowledge(rig, alert) == .notCleared)
    }

    /// Nothing is sent when HighestAAM names another malfunction than the one acknowledged, or names
    /// something other than a malfunction: the user acknowledges the malfunction they were shown, and an
    /// alarm's id is never sent as a malfunction's.
    @Test func nothingIsSentUnlessHighestAAMNamesThisMalfunction() async throws {
        for variant in 0..<3 {
            let rig = await motorRig()
            let alert = try #require(await malfunction(rig))
            switch variant {
            case 0: rig.pump.highestAam = (3, 0x10)
            case 1: rig.pump.highestAamKind = 2
            default: rig.pump.highestAam = (30, 0)
            }
            #expect(await acknowledge(rig, alert) == .unsupported)
            #expect(rig.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        }
    }

    /// A t:slim's malfunction isn't acknowledged from the phone: nothing is sent.
    @Test func aTslimsMalfunctionGetsNothing() async throws {
        let rig = await motorRig(.tslim)
        let alert = try #require(await malfunction(rig))
        #expect(await acknowledge(rig, alert) == .unsupported)
        #expect(rig.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: HighestAamRequest.self).isEmpty)
    }

    // MARK: - Find My Pump

    /// A Mobi is asked to play its sound (op 244, no cargo), and its status says whether it did.
    @Test func findMyPumpMakesAMobiBeep() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.findMyPump() } == .accepted)
        #expect(rig.pump.arrivals(of: FindMyPumpRequest.self).map(\.cargo) == [[]])
        #expect(rig.pump.soundsPlayed == 1)

        rig.pump.playSoundStatus = 1
        #expect(await rig.run(upTo: 30) { await session.findMyPump() } == .refused)
    }

    /// A press whose clock read is still out when a bolus starts is never sent: the write is checked again
    /// when its turn comes, so the pump doesn't beep during the bolus, or after it, long after the press.
    @Test func aFindMyPumpPressWaitingWhenABolusStartsIsNeverSent() async {
        let rig = await heldRig()
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.silent]
        let press = Task { await session.findMyPump() }
        await rig.run(for: 1)
        let bolus = Task { await session.deliver(composed(1.0)) }
        await rig.run(for: 70, step: 1)
        #expect(await rig.value(of: press) == .notSent)
        guard case .started = await rig.value(of: bolus) else {
            Issue.record("the bolus should start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 30, step: 1)
        #expect(rig.pump.arrivals(of: FindMyPumpRequest.self).isEmpty)
        #expect(rig.pump.soundsPlayed == 0)
    }

    /// A second press while the first is under way sends nothing more.
    @Test func aSecondFindMyPumpPressWhileTheFirstGoesSendsNothing() async {
        let rig = await heldRig { $0.answers[MessageKey(FindMyPumpRequest.self)] = .silent }
        let session = rig.session
        let first = Task { await session.findMyPump() }
        await rig.run(for: 2)
        #expect(await rig.run(upTo: 5) { await session.findMyPump() } == .notSent)
        await rig.run(for: 70, step: 1)
        #expect(await rig.value(of: first) == .unconfirmed)
        #expect(rig.pump.arrivals(of: FindMyPumpRequest.self).count == 1)
    }

    // MARK: - Unpairing

    /// A Mobi is told to forget the phone (DisconnectPump), then the pairing is forgotten.
    @Test func unpairingTellsAMobiFirst() async {
        let rig = await heldRig()
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.unpair() } == .forgotten(.accepted))
        #expect(rig.pump.toldToUnpair)
        #expect(await rig.session.pairing == nil)
    }

    /// The pump never answers: it is forgotten all the same, after a short wait.
    @Test func anUnansweredUnpairStillForgetsThePump() async {
        let rig = await heldRig { $0.answers[MessageKey(DisconnectPumpRequest.self)] = .silent }
        let session = rig.session
        #expect(await rig.run(upTo: 15, step: 1) { await session.unpair() } == .forgotten(.unconfirmed))
        #expect(await rig.session.pairing == nil)
    }

    /// A Mobi whose last bolus has an unknown outcome isn't unpaired: only its records, read from it, can
    /// settle that bolus. Nothing is sent, and the pairing is kept.
    @Test func aMobiWithAnUnknownOutcomeIsNotUnpaired() async {
        let rig = await heldRig()
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)]
        guard case .started(_, .unknown) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("expected an unknown outcome")
            return
        }
        #expect(await rig.run(upTo: 30) { await session.unpair() } == .refusedForBolus)
        #expect(!rig.pump.toldToUnpair)
        #expect(await rig.session.pairing != nil)
    }

    /// No bolus starts while an unpair is under way: one asked for while the DisconnectPump waits for its
    /// answer is refused, nothing recorded or sent, so the pump is never forgotten with a bolus just begun.
    @Test func noBolusStartsWhileAnUnpairIsUnderWay() async {
        let rig = await heldRig { $0.answers[MessageKey(DisconnectPumpRequest.self)] = .silent }
        let session = rig.session
        let unpair = Task { await session.unpair() }
        await rig.run(for: 2)
        #expect(rig.pump.arrivals(of: DisconnectPumpRequest.self).count == 1)
        #expect(await rig.session.deliver(composed(1.0)) == .notStarted(.pumpBusy))
        #expect(await rig.run(upTo: 5) { await session.unpair() } == .alreadyUnderWay)
        await rig.run(for: 15, step: 1)
        #expect(await rig.value(of: unpair) == .forgotten(.unconfirmed))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        #expect(await rig.session.ledger.ledger.allEntries.isEmpty)
    }

    /// Another pump isn't paired in place of a Mobi whose last bolus is unsettled, as an unpair is refused
    /// then; pairing that same pump again (a new code) still is.
    @Test func anotherPumpIsNotPairedWhileABolusIsUnsettled() async throws {
        let rig = await heldRig()
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)]
        guard case .started(_, .unknown) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("expected an unknown outcome")
            return
        }
        await #expect(throws: PumpSession.PairingRefusal.bolusOnPairedPump) {
            try await rig.session.pair(
                peripheralID: UUID(), advertisedName: TestPump.mobi.advertisedName, code: TestPump.mobi.code)
        }
        #expect(await rig.session.pairing != nil)
    }

    /// No pairing starts while an unpair is under way: that unpair would forget it.
    @Test func noPairingWhileAnUnpairIsUnderWay() async throws {
        let rig = await heldRig { $0.answers[MessageKey(DisconnectPumpRequest.self)] = .silent }
        let session = rig.session
        let unpair = Task { await session.unpair() }
        await rig.run(for: 2)
        await #expect(throws: PumpSession.PairingRefusal.unpairUnderWay) {
            try await session.pair(
                peripheralID: UUID(), advertisedName: TestPump.mobi.advertisedName, code: TestPump.mobi.code)
        }
        await rig.run(for: 15, step: 1)
        _ = await rig.value(of: unpair)
    }

    /// A Mobi that can't be reached, with its last bolus unsettled, is unpaired only when the user chooses to
    /// leave it: a dead or lost pump can't stop or settle it either. The ledger keeps the bolus blocking.
    @Test func anUnreachableMobiIsUnpairedOnlyWhenTheUserChooses() async throws {
        let rig = await heldRig()
        let session = rig.session
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)]
        guard case .started(let key, .unknown) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("expected an unknown outcome")
            return
        }
        rig.transport.pumpWalksAway()
        await rig.run(for: 30, step: 1)
        #expect(await !rig.session.state.link.isConnected)
        #expect(await rig.run(upTo: 30) { await session.unpair() } == .refusedForBolus)
        #expect(await rig.session.pairing != nil)
        #expect(
            await rig.run(upTo: 30) { await session.unpair(leavingUnsettledBolus: true) } == .forgotten(.notSent))
        #expect(await rig.session.pairing == nil)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        #expect(await rig.session.ledger.block != nil)
    }

    /// Asked to leave it while the pump is connected, it is still refused: a pump that can be reached is used
    /// to stop or settle the bolus.
    @Test func aReachableMobiIsNotLeftWithABolusUnsettled() async throws {
        let rig = await heldRig()
        let session = rig.session
        guard case .started = await rig.session.deliver(composed(5.0)) else {
            Issue.record("the bolus should start")
            return
        }
        #expect(await rig.session.state.link.isConnected)
        #expect(await rig.run(upTo: 30) { await session.unpair(leavingUnsettledBolus: true) } == .refusedForBolus)
        #expect(await rig.session.pairing != nil)
    }

    // MARK: - A t:slim is unchanged

    /// A write whose clock read waits its turn too long is answered as not sent and never goes: it would act long after
    /// the press. Stopping insulin goes all the same.
    @Test func aWriteWhoseClockReadWaitsTooLongNeverGoes() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        await rig.run(for: 5)
        let session = rig.session
        // A read the pump leaves unanswered holds the link for a minute.
        rig.pump.nextAnswers[MessageKey(PumpVersionRequest.self)] = [.silent]
        let held = Task { await session.exchange(PumpVersionRequest(), priority: .user) }
        await rig.settle()
        let press = Task { await session.findMyPump() }
        let stop = Task { await session.suspendInsulin() }
        await rig.run(for: 90, step: 1)
        _ = await rig.value(of: held)
        #expect(await rig.value(of: press) == .notSent)
        #expect(await rig.value(of: stop) == .accepted)
        #expect(rig.pump.arrivals(of: FindMyPumpRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: SuspendPumpingRequest.self).count == 1)
    }

    /// A t:slim is sent neither Find My Pump nor DisconnectPump, and unpairing forgets it as before.
    @Test func aTslimGetsNoManagementWrite() async {
        let rig = await heldRig(.tslim)
        let session = rig.session
        #expect(await rig.run(upTo: 30) { await session.findMyPump() } == .notSent)
        #expect(await rig.run(upTo: 30) { await session.unpair() } == .forgotten(.notSent))
        #expect(rig.pump.arrivals(of: FindMyPumpRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: DisconnectPumpRequest.self).isEmpty)
        #expect(await rig.session.pairing == nil)
    }
}

private func le64Bytes(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) } }
