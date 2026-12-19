import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")

private func isFailed(_ outcome: BolusOutcome) -> Bool {
    if case .failed = outcome { return true }
    return false
}

private func isRefused(_ outcome: BolusOutcome) -> Bool {
    if case .refused = outcome { return true }
    return false
}

/// The scripted Mobi under the real session and link, with a test-only support that connects to and
/// delivers to it, and the same pump in the app's build, which takes it too.
@MainActor
@Suite struct MobiProfileTests {
    /// The app's build takes a Mobi (the owner's decision of 2026-12-16): one found by the pairing scan pairs
    /// with its 6-digit code, identifies as a Mobi at API 3.8, is trusted and may take a bolus.
    @Test func theAppsBuildPairsAMobi() async throws {
        let rig = Rig(model: .mobi, asShipped: true, paired: false, configure: { $0.unsupportedReads = [] })
        await rig.start()
        await rig.session.scanForPairing()
        await rig.settle()
        let found = await rig.events.compactMap { e -> (UUID, String?)? in
            if case .pumpFound(let id, let name, .mobi, _, _) = e { return (id, name) }
            return nil
        }
        let pump = try #require(found.first)
        try await rig.session.pair(peripheralID: pump.0, advertisedName: pump.1, code: ScriptedPump.mobiCode)
        await rig.run(for: rig.model.holdSeconds, step: 1)
        await rig.untilConnected()
        #expect(await rig.session.state.link == .connected)
        #expect(rig.store.load()?.pairing?.model == .mobi)
        #expect(await rig.session.state.capabilities.canDeliverBolus)
    }

    /// With a Mobi supported, a paired one connects on its kept J-PAKE secret, identifies as a Mobi at API
    /// 3.8 and is trusted.
    @Test func aSupportedMobiConnectsAndIsTrusted() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        #expect(await rig.session.state.link == .connected)
        #expect(await rig.events.contains(.identified(.mobi)))
        #expect(await rig.session.state.apiVersion?.value == PumpAPIVersion(major: 3, minor: 8))
        #expect(await rig.session.identityTrusted)
        #expect(await rig.session.state.capabilities.canDeliverBolus)
        #expect(rig.pump.arrivals(of: Jpake1aRequest.self).isEmpty)
        #expect(!rig.pump.arrivals(of: Jpake3SessionKeyRequest.self).isEmpty)
    }

    /// A bolus stays `requesting` for 15 s, then delivers at 1 U per 28.75 s below 10 U, and is settled
    /// from LastBolusStatus C.
    @Test func aBolusRequestsFor15SecondsThenDeliversAtTheMobisRate() async throws {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        #expect(await rig.session.deliver(composed(1.0)) == .started(key, .delivering))
        let bolus = try #require(rig.pump.activeBolus)
        #expect(bolus.deliversFrom - bolus.startedAt == 15)
        #expect(abs(rig.pump.deliverySeconds(milliunits: 1000) - (15 + 28.745858684009523)) < 1e-6)
        #expect(abs(rig.pump.deliverySeconds(milliunits: 10_000) - (15 + 112.00233479381131)) < 1e-6)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 5)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 1.0))
        #expect(!rig.pump.arrivals(of: LastBolusStatusV3Request.self).isEmpty)
    }

    /// LastBolusStatus C comes in the layout captured from a Mobi: the type bits, the end in seconds since
    /// reset, and an extended half with no bolus.
    @Test func lastBolusStatusCIsInTheCapturedLayout() async throws {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        _ = await rig.session.deliver(composed(0.4))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 400) + 3)
        let reply = await rig.session.exchange(LastBolusStatusV3Request(), priority: .user)
        guard case .reply(let r) = reply, let last = r.message as? LastBolusStatusV3Response else {
            Issue.record("no LastBolusStatus C")
            return
        }
        let bolus = try #require(rig.pump.completed.last)
        #expect(last.lastBolusTypeBitmask == 1)
        #expect(last.standardBolusStatus == .finished)
        #expect(last.standardBolusDeliveredVolume == 400)
        #expect(last.standardBolusEndReasonId == 3)
        #expect(last.standardBolusSourceId == 8)
        #expect(last.standardBolusTypeBitmask == bolus.typeBitmask)
        #expect(last.standardBolusSecondsSincePumpReset > 0)
        #expect(last.extendedBolusId == 0 && last.extendedBolusSecondsSincePumpReset == 4_294_967_295)
    }

    /// A second BolusPermission while one is granted is refused with status 1, as on record.
    @Test func aSecondPermissionWhileABolusStartsIsRefused() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        _ = await rig.session.exchange(TimeSinceResetRequest(), priority: .user)
        let first = BolusPermissionRequest()
        guard
            case .reply(let granted) = await rig.session.exchange(first, allowing: first.operationRisk, priority: .user)
        else {
            Issue.record("no answer")
            return
        }
        #expect((granted.message as? BolusPermissionResponse)?.granted == true)
        guard
            case .reply(let second) = await rig.session.exchange(first, allowing: first.operationRisk, priority: .user)
        else {
            Issue.record("no answer")
            return
        }
        let refusal = second.message as? BolusPermissionResponse
        #expect(refusal?.granted == false)
        #expect(refusal?.status == 1)
        // How long a Mobi holds a permission nothing follows isn't on record: past the knob's time a new
        // request is granted, so a lost answer doesn't refuse every later bolus in a test.
        await rig.run(for: (rig.pump.heldPermissionRefusesFor ?? 0) + 1, step: 5)
        guard
            case .reply(let later) = await rig.session.exchange(first, allowing: first.operationRisk, priority: .user)
        else {
            Issue.record("no answer")
            return
        }
        #expect((later.message as? BolusPermissionResponse)?.granted == true)
    }

    /// A cancel while the pump still answers `requesting` is taken, and the pump keeps no record of the
    /// bolus: LastBolusStatus names the one before. With nothing running, that record's bolus coming before
    /// this one on the pump's counter settles it as never started.
    @Test func aCancelWhileRequestingLeavesNoRecordAndIsSettledAsNeverStarted() async throws {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        let earlier = RemoteBolusLedger.Key(peerId: "phone", requestId: "earlier")
        _ = await rig.session.deliver(composed(0.5, id: "earlier"))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 3)
        #expect(await rig.session.ledger.ledger.outcome(earlier) == .delivered(units: 0.5))
        let previous = try #require(rig.pump.completed.last)

        await rig.run(for: 5 * 60, step: 5)
        #expect(await rig.session.deliver(composed(1.0)) == .started(key, .delivering))
        await rig.run(for: 3)
        #expect(await rig.session.cancelBolus() == .cancelled)
        #expect(rig.pump.cancelledWhileRequesting.count == 1)
        #expect(rig.pump.completed.last == previous)
        #expect(rig.pump.activeBolus == nil)
        await rig.run(for: 10)
        #expect(
            await rig.session.ledger.ledger.outcome(key) == .failed(reason: RemoteBolusLedger.neverStartedReason))
    }

    /// A wrong code: the Mobi drops the link at key confirmation, twice, and the pairing stops as dropped.
    @Test func aWrongCodeDropsAtKeyConfirmation() async throws {
        let rig = Rig(model: .mobi, paired: false)
        await rig.start()
        try await rig.session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: rig.pump.name, code: "135-791")
        await rig.run(for: 30, step: 0.5)
        #expect(rig.pump.arrivals(of: Jpake4KeyConfirmationRequest.self).count >= 2)
        #expect(rig.pump.jpakeSecret == nil)
        #expect(rig.store.load()?.pairing == nil)
        #expect(await rig.events.contains(.linkFailed(.pairingDropped)))
    }

    /// The right code pairs, and the pairing keeps the J-PAKE secret for the next connection.
    @Test func theFixedCodePairs() async throws {
        let rig = Rig(model: .mobi, paired: false)
        await rig.start()
        try await rig.session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: rig.pump.name, code: ScriptedPump.mobiCode)
        await rig.run(for: 3, step: 0.5)
        #expect(rig.store.load()?.pairing?.model == .mobi)
        #expect(rig.store.load()?.pairing?.scheme == .jpake)
        #expect(rig.pump.jpakeSecret != nil)
        #expect(await rig.session.state.link == .connected)
    }

    /// A Mobi pairs only with a 6-digit code: a 16-character one is refused before anything is sent.
    @Test func aLegacyCodeIsRefusedForAMobi() async {
        let rig = Rig(model: .mobi, paired: false)
        await rig.start()
        await #expect(throws: PumpSession.PairingRefusal.invalidCode) {
            try await rig.session.pair(
                peripheralID: ScriptedPump.peripheralID, advertisedName: rig.pump.name, code: ScriptedPump.code)
        }
        #expect(rig.pump.arrivals.allSatisfy { $0.characteristic != .authorization })
    }

    /// The pairing step: a Mobi not yet double-pressed advertises 0x11 and doesn't answer the code; once
    /// ready it advertises 0x12.
    @Test func thePairingStepIsAdvertisedAndAMobiOnThePadDoesntAnswer() async throws {
        let rig = Rig(model: .mobi, paired: false, configure: { $0.pairingStep = .onChargingPad })
        #expect(rig.pump.manufacturerData?.last == 0x11)
        await rig.start()
        try await rig.session.pair(
            peripheralID: ScriptedPump.peripheralID, advertisedName: rig.pump.name, code: ScriptedPump.mobiCode)
        await rig.run(for: 3, step: 0.5)
        #expect(!rig.pump.arrivals(of: Jpake1aRequest.self).isEmpty)
        #expect(rig.pump.jpakeSecret == nil)
        rig.pump.pairingStep = .readyForCode
        #expect(rig.pump.manufacturerData?.last == 0x12)
        #expect(Rig(model: .tslim).pump.manufacturerData == nil)
    }

    /// Outside Tandem's window (3.8 up to below 4.0) a Mobi is refused, and the user is told why.
    @Test func aMobiOutsideTheAPIWindowIsRefused() async {
        let rig = Rig(model: .mobi, configure: { $0.apiVersion = (3, 6) })
        await rig.start()
        await rig.run(for: 5, step: 0.5)
        #expect(await rig.session.state.link != .connected)
        #expect(
            await rig.events.contains(.linkFailed(.unsupportedAPI(.mobi, PumpAPIVersion(major: 3, minor: 6)))))
    }

    /// A pump named a Mobi that reports a t:slim's model number is refused, never taken for another model.
    @Test func aMobiReportingAnotherModelNumberIsRefused() async {
        let rig = Rig(model: .mobi, configure: { $0.modelNumber = 1_000_354 })
        await rig.start()
        await rig.run(for: 5, step: 0.5)
        #expect(await rig.session.state.link != .connected)
        #expect(await rig.events.contains(.linkFailed(.modelNumberMismatch(.mobi))))
        #expect(!(await rig.events.contains(.identified(.tslimX2))))
    }

    /// The charging byte follows `charging`, and a Mobi logs each change.
    @Test func chargingIsReadAndLogged() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        let before = rig.pump.historyRecords.count
        rig.pump.charging = true
        rig.pump.charging = false
        let types = rig.pump.historyRecords.dropFirst(before).map { Int($0[0]) | Int($0[1]) << 8 }
        #expect(types == [ChargingStartedHistoryLog.typeId, ChargingStoppedHistoryLog.typeId])
        rig.pump.charging = true
        _ = await rig.session.exchange(CurrentBatteryV2Request(), priority: .user)
        #expect(await rig.session.state.battery?.value.isCharging == true)
    }

    /// A notice raised while the link is down is never sent, on that connection or the next.
    @Test func aNoticeMissedDuringADropIsNeverReplayed() async {
        let rig = Rig(model: .mobi, configure: { $0.raisesNotices = true })
        await rig.startHeld()
        // Out of range, so the link can't come straight back (a Mobi's first drop reconnects at once).
        rig.transport.pumpWalksAway()
        rig.pump.alertBitmap = 1 << 7
        #expect(rig.pump.noticesMissed == [.alert])
        rig.transport.pumpComesBack()
        await rig.untilConnected(limit: 60)
        #expect(await rig.session.state.link == .connected)
        #expect(!rig.pump.noticesSent.contains(.alert))
    }

    /// The scripted Mobi is strict by default about the reads Tandem's Mobi app never sends (each draws an op-77
    /// and a drop), and the Mobi read plan sends none of them: not on connecting, not over a quarter hour of
    /// timed reads and notices, and not when the glucose is refreshed or a dose's inputs are read.
    @Test func theMobiReadPlanSendsNoReadTheMobiAppNeverSends() async {
        let rig = Rig(model: .mobi, configure: { $0.raisesNotices = true })
        #expect(rig.pump.unsupportedReads == ScriptedPump.readsNotOnRecordForMobi)
        await rig.startHeld()
        rig.pump.tempRatePercent = 150
        rig.pump.basalMilliunitsPerHour = 1200
        rig.pump.glucose = (140, 30)
        rig.pump.alertBitmap = 1 << 7
        rig.transport.qualifyingEvents([.basalChange, .homeScreenChange, .cgmChange, .timeChange, .bolusChange])
        await rig.run(for: 15 * 60, step: 5)
        await rig.session.refreshGlucose()
        _ = await rig.session.prepareDose()
        for key in ScriptedPump.readsNotOnRecordForMobi {
            #expect(
                !rig.pump.arrivals.contains { MessageKey(characteristic: $0.characteristic, opCode: $0.opCode) == key })
        }
        #expect(!(await rig.events.contains { if case .disconnected = $0 { true } else { false } }))
        #expect(await rig.session.state.link == .connected)
    }

    /// Bit 19: the link holds every request not yet written until a notice without it, and then sends it.
    @Test func bit19PausesRequestsUntilItClears() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        rig.pump.suspendCommunications()
        await rig.settle()
        let before = rig.pump.arrivals.count
        let session = rig.session
        let read = Task { await session.exchange(CurrentBatteryV2Request(), priority: .user) }
        await rig.run(for: 5, step: 0.5)
        #expect(rig.pump.arrivals.count == before)
        rig.pump.resumeCommunications()
        let result = await rig.value(of: read)
        guard case .reply = result else {
            Issue.record("expected the read answered after bit 19 cleared")
            return
        }
        #expect(rig.pump.arrivals.count > before)
    }
}

/// A signed reply whose signature doesn't verify (possible only on a Mobi, whose link takes such replies)
/// says nothing the pump said: a dose request answered by one has an unknown outcome, never a success or a
/// refusal.
@MainActor
@Suite struct UnverifiedReplyTests {
    /// InitiateBolus's reply doesn't verify: the bolus may be running, so the outcome is unknown and blocks.
    @Test func anUnverifiedInitiateReplyIsUnknown() async {
        let rig = Rig(model: .mobi, configure: { $0.answers[MessageKey(InitiateBolusRequest.self)] = .badSignature })
        await rig.startHeld()
        guard case .started(_, let outcome) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("not started")
            return
        }
        #expect(outcome.isUnknown)
        #expect(rig.pump.activeBolus != nil)
        #expect(!(await rig.outcomes(key)).contains { isFailed($0) || isRefused($0) || $0 == .delivering })
    }

    /// Another app's refusal arriving first on CONTROL, which can't verify, isn't taken as the pump refusing.
    @Test func anotherAppsRefusalIsNotTakenAsTheBolusRefused() async {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.otherAppReplies[MessageKey(InitiateBolusRequest.self)] = .before(cargo: [1, 0, 0, 0, 0, 1])
            })
        await rig.startHeld()
        guard case .started(_, let outcome) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("not started")
            return
        }
        #expect(outcome.isUnknown)
        #expect(!(await rig.outcomes(key)).contains { isRefused($0) })
    }

    /// BolusPermission's reply doesn't verify: as with no answer, InitiateBolus is never sent, so nothing
    /// was delivered; the grant in it isn't taken.
    @Test func anUnverifiedPermissionReplyStartsNothing() async {
        let rig = Rig(model: .mobi, configure: { $0.answers[MessageKey(BolusPermissionRequest.self)] = .badSignature })
        await rig.startHeld()
        guard case .started(_, let outcome) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("not started")
            return
        }
        #expect(isFailed(outcome))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
        #expect(rig.pump.activeBolus == nil)
        #expect(!(await rig.outcomes(key)).contains { isRefused($0) })
    }

    /// A refusal in an unverified permission reply isn't the pump's refusal either.
    @Test func anUnverifiedPermissionRefusalIsNotARefusal() async {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.cartridgeLoaded = false
                $0.answers[MessageKey(BolusPermissionRequest.self)] = .badSignature
            })
        await rig.startHeld()
        guard case .started(_, let outcome) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("not started")
            return
        }
        #expect(isFailed(outcome))
        #expect(!(await rig.outcomes(key)).contains { isRefused($0) })
    }

    /// CancelBolus's reply doesn't verify: the cancel is unconfirmed, and the bolus's outcome still comes
    /// from the pump.
    @Test func anUnverifiedCancelReplyIsUnconfirmed() async {
        let rig = Rig(model: .mobi, configure: { $0.answers[MessageKey(CancelBolusRequest.self)] = .badSignature })
        await rig.startHeld()
        #expect(await rig.session.deliver(composed(2.0)) == .started(key, .delivering))
        await rig.run(for: 20)
        #expect(await rig.session.cancelBolus() == .unconfirmed)
    }

    /// The BG and carb entries' replies don't verify: the bolus goes on, as for any failed entry, and its
    /// outcome comes from InitiateBolus.
    @Test func unverifiedEntryRepliesDontStopTheBolus() async {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.answers[MessageKey(RemoteBgEntryRequest.self)] = .badSignature
                $0.answers[MessageKey(RemoteCarbEntryRequest.self)] = .badSignature
            })
        await rig.startHeld()
        let dose = composed(1.0, carbs: 10, bg: 150, carbUnits: 1.0)
        #expect(await rig.session.deliver(dose) == .started(key, .delivering))
        #expect(rig.pump.arrivals(of: RemoteBgEntryRequest.self).count == 1)
        #expect(rig.pump.arrivals(of: RemoteCarbEntryRequest.self).count == 1)
    }

    /// With no reply verifying, no bolus starts: BolusPermission's grant can't be taken, so InitiateBolus is
    /// never sent. Until a bench shows a Mobi's replies verify, this is what a Mobi whose don't would get.
    @Test func aMobiWhoseRepliesNeverVerifyStartsNoBolus() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        rig.pump.repliesVerify = false
        guard case .started(_, let outcome) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("not started")
            return
        }
        #expect(isFailed(outcome))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
    }

    /// The rule only touches unverified replies: a reply that verifies, and every reply on a t:slim, is
    /// taken as before.
    @Test func aVerifiedReplyIsTakenAsBefore() {
        let reply = LinkReply(
            characteristic: .control, txId: 1, message: InitiateBolusResponse(cargo: [0, 1, 0, 0, 0, 0]),
            signedPumpTime: 5)
        #expect(PumpSession.authenticated(.reply(reply)) == .reply(reply))
        let unverified = LinkReply(
            characteristic: .control, txId: 1, message: InitiateBolusResponse(cargo: [0, 1, 0, 0, 0, 0]),
            signedPumpTime: nil, unverifiedSignature: true)
        #expect(PumpSession.authenticated(.reply(unverified)) == .unknown(.invalidReply))
        #expect(PumpSession.authenticated(.unknown(.timedOut)) == .unknown(.timedOut))
    }
}

/// The link's new failures, mapped to what the app says.
@Suite struct LinkFailureMappingTests {
    @Test func theNewFailuresMapToTheirOwnCases() {
        #expect(
            PumpSession.failure(.modelNumberMismatch(model: .mobi, reported: 1_000_354)) == .modelNumberMismatch(.mobi))
        #expect(PumpSession.failure(.modelNumberMismatch(model: .mobi, reported: nil)) == .modelNumberMismatch(.mobi))
        #expect(
            PumpSession.failure(.unsupportedAPI(model: .mobi, ApiVersion(major: 3, minor: 6)))
                == .unsupportedAPI(.mobi, PumpAPIVersion(major: 3, minor: 6)))
        #expect(PumpSession.failure(.unsupportedAPI(model: .mobi, nil)) == .unsupportedAPI(.mobi, nil))
        #expect(PumpSession.failure(.pairingSchemeNotAllowed(.mobi)) == .pairingSchemeNotAllowed(.mobi))
    }
}
