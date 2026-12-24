import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")

@MainActor
private func deliver(_ rig: Rig, _ dose: ComposedDose, for seconds: Double = 2) async -> DeliveryResult? {
    let session = rig.session
    return await rig.run(for: seconds, upTo: seconds + 120) { await session.deliver(dose) }
}

/// How each way a delivery can end is recorded. Ported from the old app's suite; the changes from it are
/// noted where they apply.
@MainActor
@Suite struct DeliveryOutcomeTests {
    @Test(arguments: TestPump.allCases) func aDoseThePumpCantBeToldWritesNothing(_ model: TestPump) async {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        // An extended bolus: a t:slim is never sent one; a Mobi takes one, but not with a duration the pump
        // can't be told (whole seconds). Changed from the old app, where no model took an extended bolus.
        let extended = ComposedDose(
            request: DoseRequest(
                id: "x", origin: .phone,
                shape: .extended(nowUnits: 1, laterUnits: 1, duration: model == .mobi ? 600.5 : 600)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        #expect(
            await rig.session.deliver(extended)
                == .notStarted(model == .mobi ? .invalidDose : .extendedNotOffered))
        #expect(rig.pump.arrivals.filter { $0.characteristic == .control }.isEmpty)
        #expect(await rig.ledger.ledger.allEntries.isEmpty)
    }

    @Test(arguments: TestPump.allCases) func noAnswerToInitiateIsUnknown(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(InitiateBolusRequest.self)] = .silent
            })
        await rig.startHeld()
        guard case .started(_, .unknown) = await deliver(rig, composed(1.0), for: 62) else {
            Issue.record("expected unknown")
            return
        }
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 1)
    }

    /// Changed from the old app: an InitiateBolus NACK is now always HMAC-verified (the link refuses an
    /// unverified one as unknown), so it is a definite refusal, not an unknown outcome.
    @Test(arguments: TestPump.allCases) func anAuthenticatedInitiateNackIsRefused(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(InitiateBolusRequest.self)] = .cargo([0x01, 0x9a, 0x29, 0x00, 0x00, 0x01])
            })
        await rig.startHeld()
        guard case .started(_, .refused) = await deliver(rig, composed(1.0)) else {
            Issue.record("expected refused")
            return
        }
        #expect(await rig.ledger.block == nil)
    }

    @Test(arguments: TestPump.allCases) func anInitiateReplyNamingAnotherBolusIsUnknown(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(InitiateBolusRequest.self)] = .cargo([0x00, 0x0f, 0x27, 0x00, 0x00, 0x00])
            })
        await rig.startHeld()
        guard case .started(_, .unknown) = await deliver(rig, composed(1.0)) else {
            Issue.record("expected unknown")
            return
        }
    }

    @Test(arguments: TestPump.allCases) func aBolusWhoseStatusGoesSilentBecomesUnknown(_ model: TestPump) async {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = .silent
        await rig.run(for: 150, step: 2)
        #expect(await rig.outcomes(key).contains { $0.isUnknown })
    }

    @Test(arguments: TestPump.allCases) func aDropWhileDeliveringIsUnknownUntilHistorySettlesIt(_ model: TestPump) async
    {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        rig.transport.drop()
        await rig.settle()
        #expect(await rig.ledger.ledger.outcome(key)?.isUnknown == true)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 25, step: 1)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    @Test(arguments: TestPump.allCases) func aFullCompletionDeliversTheAmountThePumpReports(_ model: TestPump) async {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 5)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// One pump answers LastBolusStatusV2 with op-77: the amount comes from history instead.
    @Test(arguments: TestPump.allCases) func aLastBolusThePumpWontReadIsSettledFromHistory(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(LastBolusStatusV2Request.self)] = .error(code: 6, drops: false)
            })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 10)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// Changed from the old app (which called it unknown): a last-bolus record naming another bolus means
    /// it can't speak for this one, so history settles it.
    @Test(arguments: TestPump.allCases) func aLastBolusNamingAnotherBolusIsSettledFromHistory(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                var v = [UInt8](repeating: 0, count: 24)
                v[1] = 0x0f
                v[2] = 0x27
                $0.answers[MessageKey(LastBolusStatusV2Request.self)] = .cargo(v)
            })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 10)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// The InitiateBolus sent carries the dose and inputs the composer approved, and the BG entry goes
    /// before the carb entry.
    @Test(arguments: TestPump.allCases) func theSentBolusCarriesTheApprovedInputs(_ model: TestPump) async throws {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0, carbs: 45, bg: 180, iob: 0.5, carbUnits: 2.0))
        let sent = try #require(rig.pump.arrivals(of: InitiateBolusRequest.self).first)
        let expected = try InitiateBolusRequest(
            validating: 2000, bolusID: 10650, bolusTypeBitmask: 1, foodVolume: 2000, correctionVolume: 0,
            bolusCarbs: 45,
            bolusBG: 180, bolusIOB: 500, extendedVolume: 0, extendedSeconds: 0, extended3: 0)
        #expect(sent.cargo == expected.cargo)
        let control = rig.pump.arrivals.filter { $0.characteristic == .control }.map(\.opCode)
        #expect(
            control == [
                BolusPermissionRequest.props.opCode, RemoteBgEntryRequest.props.opCode,
                RemoteCarbEntryRequest.props.opCode, InitiateBolusRequest.props.opCode
            ])
        // The entries carry the pump's seconds since boot from the clock read after permission.
        let carb = try #require(rig.pump.arrivals(of: RemoteCarbEntryRequest.self).first)
        let uptime = (0..<4).reduce(UInt32(0)) { $0 | UInt32(carb.cargo[3 + $1]) << (8 * UInt32($1)) }
        #expect(abs(Double(uptime) - Double(rig.pump.uptime)) < 15)
    }

    /// Changed from the old app: a refused permission reports the pump's own reason. The old guess that
    /// reason 1 with a low reservoir reading meant "out of insulin" is gone.
    @Test(arguments: TestPump.allCases) func aRefusedPermissionReportsThePumpsReason(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.cartridgeLoaded = false
                $0.reservoirUnits = 0
            })
        await rig.startHeld()
        guard case .started(_, .refused(let reason)) = await deliver(rig, composed(1.0)) else {
            Issue.record("expected refused")
            return
        }
        #expect(reason.contains("reason 1"))
        #expect(!reason.lowercased().contains("insulin"))
    }

    /// A cartridge the pump reports mid-change refuses the dose in the composer, before anything is sent.
    @Test(arguments: TestPump.allCases) func aCartridgeMidChangeRefusesBeforeAnySignedFrame(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.cartridgeLoaded = false
            })
        await rig.startHeld()
        let prepared = await rig.session.prepareDose()
        #expect(prepared.pump.cartridgeReadiness == .notReady)
        let access = AccessPolicy.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false, capabilities: .tslimX2, garminBolusEnabled: true)
        let decision = DoseComposer.composePhone(
            PhoneDoseEntry(id: "phone-1", amount: .units(1)),
            context: prepared.context(access: access, remoteSizeLimitUnits: nil, oddCarbs: nil))
        #expect(decision == .refused(.unavailable(.noCartridge)))
        #expect(rig.pump.arrivals.filter { $0.characteristic == .control }.isEmpty)
    }

    /// An InitiateBolus reply too short to read says nothing about what the pump did: unknown, and new
    /// boluses wait until history settles it.
    @Test(arguments: TestPump.allCases) func aMalformedInitiateReplyIsUnknownAndBlocks(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(InitiateBolusRequest.self)] = .cargo([0x00])
            })
        await rig.startHeld()
        guard case .started(_, .unknown) = await deliver(rig, composed(1.0), for: 12) else {
            Issue.record("expected unknown")
            return
        }
        guard case .unknownOutcome = await rig.ledger.block else {
            Issue.record("expected bolusing blocked")
            return
        }
    }

    /// A cancel that reaches the pump as the bolus finishes: the pump says it didn't cancel, and the
    /// outcome is the full amount it reports, never "stopped".
    @Test(arguments: TestPump.allCases) func aCancelRacingTheCompletionIsDelivered(_ model: TestPump) async {
        // A fast pump: the bolus finishes in 20 s, inside the session's status-silence limit.
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.deliveryMilliunitsPerSecond = 100
                $0.pendingSeconds = 0
            })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: 18, step: 1)
        // The session doesn't see the bolus finish before its cancel arrives: one status reply is lost, and
        // the cancel waits behind that read for its 60 s deadline.
        rig.pump.nextAnswers[MessageKey(CurrentBolusStatusRequest.self)] = [.silent]
        await rig.run(for: 1, step: 1)
        let session = rig.session
        let cancel = Task { await session.cancelBolus() }
        await rig.run(for: 62, step: 2)
        #expect(await rig.value(of: cancel) == .notCancelled)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == 1)
        await rig.run(for: 5)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
        #expect(await rig.ledger.block == nil)
    }

    /// The pump confirms a cancel, then stops answering the bolus status: the amount that went in isn't
    /// known, so the outcome is unknown and blocks until history settles it as stopped.
    @Test(arguments: TestPump.allCases) func aCancelFollowedByASilentStatusIsUnknownUntilHistorySettlesIt(
        _ model: TestPump
    ) async {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: rig.pump.pendingSeconds + 5)
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = .silent
        #expect(await rig.session.cancelBolus() == .cancelled)
        func isStopped(_ o: BolusOutcome) -> Bool { if case .stopped = o { true } else { false } }
        for _ in 0..<100 where !(await rig.outcomes(key)).contains(where: \.isUnknown) {
            await rig.run(for: 2, step: 2)
        }
        // Never settled from a guess: the status reads said nothing, so the cancel isn't taken as the amount
        // before the outcome is unknown. (A Mobi's history can settle it within the same step.)
        let seen = await rig.outcomes(key)
        let unknownAt = seen.firstIndex(where: \.isUnknown)
        #expect(unknownAt != nil)
        #expect(
            seen.firstIndex(where: isStopped).map { stoppedAt in unknownAt.map { $0 < stoppedAt } ?? false } ?? true)
        if await rig.ledger.ledger.outcome(key)?.isUnknown == true {
            var blockedWhileUnknown = false
            if case .unknownOutcome = await rig.ledger.block { blockedWhileUnknown = true }
            #expect(blockedWhileUnknown)
        }
        await rig.run(for: 240, step: 2)
        guard case .stopped(let delivered, let requested) = await rig.ledger.ledger.outcome(key) else {
            Issue.record("expected stopped, from history")
            return
        }
        #expect(delivered > 0 && delivered < 2.0)
        #expect(requested == 2.0)
        #expect(await rig.ledger.block == nil)
    }

    /// A cancel with no answer from the pump doesn't stop the bolus as far as the app knows: the cancel is
    /// unconfirmed, and the outcome is whatever the pump reports, here the full amount.
    @Test(arguments: TestPump.allCases) func aCancelThatFailsLeavesTheDoseToItsOutcome(_ model: TestPump) async {
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                $0.answers[MessageKey(CancelBolusRequest.self)] = .silent
            })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: 3)
        let session = rig.session
        let cancel = Task { await session.cancelBolus() }
        await rig.run(for: 62)
        #expect(await rig.value(of: cancel) == .unconfirmed)
        #expect(rig.pump.activeBolus != nil)
        await rig.run(for: max(5, rig.pump.deliverySeconds(milliunits: 2000) - 65 + 5))
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// A cancel that never goes out (the link drops while it waits behind a status read) says so, and the
    /// bolus runs on: its outcome is the full amount the pump reports once it's back.
    @Test(arguments: TestPump.allCases) func aCancelThatIsNeverSentSaysNotConnected(_ model: TestPump) async throws {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = .silent
        let statusReadsBefore = rig.pump.arrivals(of: CurrentBolusStatusRequest.self).count
        // The cancel must be queued while the silent status read holds the wire, or it outranks that read in
        // the queue and goes out first. How soon the read gets there depends on what else is queued (a Mobi
        // queues more after a bolus) and how many turns the actors get, so wait for it rather than for a
        // fixed time. One request is on the wire at a time: the session sending, with a status read asked
        // since it went silent as the pump's latest arrival, is that read unanswered.
        let statusKey = MessageKey(CurrentBolusStatusRequest.self)
        let isStatusRead = { (a: ScriptedPump.Arrival) in
            a.characteristic == statusKey.characteristic && a.opCode == statusKey.opCode
        }
        var statusReadOnTheWire = false
        for _ in 0..<20 {
            await rig.run(for: 0.5)
            statusReadOnTheWire =
                await rig.session.sending
                && rig.pump.arrivals(of: CurrentBolusStatusRequest.self).count > statusReadsBefore
                && rig.pump.arrivals.last.map(isStatusRead) == true
            if statusReadOnTheWire { break }
        }
        try #require(statusReadOnTheWire)
        let session = rig.session
        let cancel = Task { await session.cancelBolus() }
        // Drop only once the cancel is waiting in the session. A fixed settle can end before a loaded machine
        // has run the cancel's task at all.
        try #require(await rig.until { await session.cancelsUnderWay > 0 })
        rig.pump.answers[MessageKey(CurrentBolusStatusRequest.self)] = nil
        // Out of range, not a plain drop: a Mobi's link comes straight back, and the queued cancel would go out
        // on the new link if the read's failure is handled before the drop.
        rig.transport.pumpWalksAway()
        let result = await rig.value(of: cancel)
        let link = await session.state.link
        let cancelsSent = rig.pump.arrivals(of: CancelBolusRequest.self).count
        #expect(
            result == .notConnected,
            "got \(result.map { String(describing: $0) } ?? "no result"), \(cancelsSent) cancel(s) at the pump, link \(String(describing: link))"
        )
        #expect(cancelsSent == 0)
        rig.transport.pumpComesBack()
        await rig.untilConnected(limit: 90)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 25, step: 2)
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// The pump acts on a cancel and the link drops before its answer: the cancel is unconfirmed, and the
    /// dose is never taken as delivered. It ends stopped, from what the pump reports once it's back.
    @Test(arguments: TestPump.allCases) func aCancelThePumpActedOnWithTheAnswerLostEndsStopped(_ model: TestPump) async
    {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await deliver(rig, composed(2.0))
        await rig.run(for: rig.pump.pendingSeconds + 5)
        rig.pump.nextAnswers[MessageKey(CancelBolusRequest.self)] = [.drop(acted: true)]
        #expect(await rig.session.cancelBolus() == .unconfirmed)
        #expect(rig.pump.activeBolus == nil)
        await rig.run(for: 60, step: 2)
        guard case .stopped(let delivered, let requested) = await rig.ledger.ledger.outcome(key) else {
            Issue.record("expected stopped")
            return
        }
        #expect(delivered > 0 && delivered < 2.0)
        #expect(requested == 2.0)
        #expect(!(await rig.outcomes(key)).contains(.delivered(units: 2.0)))
        #expect(await rig.ledger.block == nil)
    }
}

/// Unknown outcomes settled from the paired pump's history. Ported from the old app's suite.
@MainActor
@Suite struct ReconcileByHistoryTests {
    private func unknown(_ id: Int, units: Double, pumpKey: String = "tandem|1693", clock: UInt32? = nil)
        -> RemoteBolusLedger
    {
        var saved = RemoteBolusLedger()
        _ = saved.begin(DoseRequest(id: "phone-1", origin: .phone, shape: .now(units: units)))
        saved.markAccepted(key, bolusId: id, pumpKey: pumpKey, pumpClock: clock)
        saved.markUnknown(key)
        return saved
    }

    private func completed(_ pump: ScriptedPump, id: Int, delivered: Float, requested: Float, status: Int = 3) {
        pump.appendHistory(
            typeId: 20,
            body: ScriptedPump.bolusCompletedBody(
                bolusId: id, completionStatus: status, iob: 0, delivered: delivered, requested: requested))
    }

    private func settled(_ model: TestPump, _ saved: RemoteBolusLedger, _ configure: @escaping (ScriptedPump) -> Void)
        async
        -> Rig
    {
        let rig = Rig(
            model: model, ledger: saved,
            configure: {
                $0.unsupportedReads = []
                configure($0)
            })
        await rig.startHeld()
        await rig.run(for: 10)
        return rig
    }

    @Test(arguments: TestPump.allCases) func aNewerBolusSinceDoesntHideTheOneSought(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.5)) {
            completed($0, id: 500, delivered: 1.5, requested: 1.5)
            completed($0, id: 900, delivered: 3, requested: 3)
        }
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 1.5))
    }

    @Test(arguments: TestPump.allCases) func aCompleteDeliveryWithinAFloatStepIsDelivered(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 2.0)) {
            completed($0, id: 500, delivered: 2.0, requested: 2.000001)
        }
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// Changed from the old app: a short delivery is `stopped(delivered, requested)`, whatever its
    /// completion status. pumpx2 doesn't name the status, so "cancelled" isn't claimed.
    @Test(arguments: TestPump.allCases) func aShortDeliveryIsStopped(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 2.0)) {
            completed($0, id: 500, delivered: 1.0, requested: 2.0, status: 0)
        }
        #expect(await rig.ledger.ledger.outcome(key) == .stopped(delivered: 1.0, requested: 2.0))
    }

    @Test(arguments: TestPump.allCases) func aZeroUnitRecordStillSettles(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) {
            completed($0, id: 500, delivered: 0, requested: 1.0, status: 0)
        }
        #expect(await rig.ledger.ledger.outcome(key) == .stopped(delivered: 0, requested: 1.0))
    }

    @Test(arguments: TestPump.allCases) func theLaterOfTwoRecordsForOneBolusWins(_ model: TestPump) async {
        let rig = await settled(model, unknown(505, units: 2.5)) {
            completed($0, id: 505, delivered: 1.0, requested: 2.5)
            completed($0, id: 505, delivered: 2.5, requested: 2.5)
        }
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 2.5))
    }

    /// New: a record whose own requested amount isn't this request's is a different bolus.
    @Test(arguments: TestPump.allCases) func aRecordForADifferentAmountDoesntSettleIt(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) { completed($0, id: 500, delivered: 3, requested: 3) }
        #expect(await rig.ledger.ledger.outcome(key)?.isUnknown == true)
    }

    @Test(arguments: TestPump.allCases) func anotherPumpsHistoryIsNeverUsed(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.5, pumpKey: "tandem|42")) {
            completed($0, id: 500, delivered: 1.5, requested: 1.5)
        }
        #expect(await rig.ledger.ledger.outcome(key)?.isUnknown == true)
    }

    @Test(arguments: TestPump.allCases) func aSearchWithNoMatchStaysUnknown(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) { completed($0, id: 400, delivered: 1, requested: 1) }
        #expect(await rig.ledger.ledger.outcome(key)?.isUnknown == true)
    }

    /// A long history is searched a bounded number of pages, never walked to the start.
    @Test(arguments: TestPump.allCases) func theSearchStopsAtItsPageLimit(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) { pump in
            for i in 0..<3000 {
                pump.appendHistory(typeId: 16, at: pump.wallClockAtStart - UInt32(3000 - i), body: [0, 0])
            }
        }
        let config = PumpSession.Configuration()
        // A search page asks for more records than a sync request. None reaches back further than the
        // search's page limit from the newest record.
        let searchPages = rig.pump.arrivals(of: HistoryLogRequest.self).filter {
            Int($0.cargo[4]) > config.historySyncBatch
        }
        let oldest = searchPages.map { readStart($0.cargo) - UInt32($0.cargo[4]) + 1 }
        let reach = UInt32(config.reconcileMaxPages * config.historyPageSize)
        #expect(!searchPages.isEmpty)
        #expect(oldest.allSatisfy { $0 > rig.pump.lastSequence! - reach })
        #expect(await rig.ledger.ledger.outcome(key)?.isUnknown == true)
    }

    /// Routine syncs, every minute, bring no search while the pump's log stays the same: the tries keep
    /// their own interval, and one goes after a sync that saved records.
    @Test(arguments: TestPump.allCases) func aSyncWithNothingNewBringsNoSearch(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) { _ in }
        let tries = await rig.session.reconcileAttempts
        // Two routine syncs fall in this time; the tries' own interval is 2 minutes.
        await rig.run(for: 110, step: 5)
        #expect(await rig.session.reconcileAttempts <= tries + 1)
        // A record the pump adds is saved by the next sync, which asks for a try.
        rig.pump.appendHistory(typeId: 16, body: [0, 0])
        let before = await rig.session.reconcileAttempts
        await rig.run(for: 70, step: 1)
        #expect(await rig.session.reconcileAttempts > before)
    }

    /// Tries are bounded each connection and start again on the next.
    @Test(arguments: TestPump.allCases) func triesAreBoundedPerConnection(_ model: TestPump) async {
        let rig = await settled(model, unknown(500, units: 1.0)) { _ in }
        await rig.run(for: 15 * 60, step: 30)
        #expect(await rig.session.reconcileAttempts == PumpSession.Configuration().reconcileAttemptsPerConnection)
        rig.transport.drop()
        await rig.settle()
        await rig.run(for: 20, step: 1)
        // The connection's first try, and the one the sync finishing asks for if it ends while the first runs:
        // a try asked for during another isn't dropped.
        #expect(await (1...2).contains(rig.session.reconcileAttempts))
    }
}

/// A remote dose that asks to include a stale reading, end to end through the session. Ported from the old
/// app's host tests; the composer holds the rules, and these check the dose that reaches the pump.
@MainActor
@Suite struct StaleRemoteDoseHostTests {
    private let access = AccessPolicy.AccessContext(
        phoneReadOnly: false, remotesReadOnly: false, capabilities: .tslimX2, garminBolusEnabled: true)

    private func remote(_ rig: Rig, carbs: Double, estimate: Double, glucose: Int?, includeStale: Bool) async
        -> RemoteDoseDecision
    {
        let prepared = await rig.session.prepareDose()
        let request = RemoteDoseRequest(
            id: "watch-1", peerId: "garmin", surface: .garmin, sentAt: rig.clock.date.addingTimeInterval(-3),
            amount: .calculator(carbsGrams: carbs, estimateUnits: estimate), glucoseMgdl: glucose,
            includeStaleGlucose: includeStale)
        return DoseComposer.composeRemote(
            request, ledger: prepared.ledger,
            context: prepared.context(access: access, remoteSizeLimitUnits: nil, oddCarbs: nil))
    }

    private func rig(glucoseAge: Double) async -> Rig {
        let rig = Rig(configure: {
            $0.unsupportedReads = []
            $0.glucose = (200, glucoseAge)
        })
        await rig.startHeld()
        return rig
    }

    private func initiateBG(_ rig: Rig) -> Int? {
        rig.pump.arrivals(of: InitiateBolusRequest.self).first.map { Int($0.cargo[19]) | Int($0.cargo[20]) << 8 }
    }

    /// 30 g at a 10-minute-old 200 mg/dL: 3.00 + 90/40 − 0.50 = 4.75 U, with the reading recorded.
    @Test func includingAStaleReadingDeliversTheCorrectedDoseAndRecordsIt() async throws {
        let rig = await rig(glucoseAge: 600)
        let dose = try #require(await remote(rig, carbs: 30, estimate: 4.75, glucose: 200, includeStale: true).dose)
        _ = await deliver(rig, dose)
        #expect(initiateBG(rig) == 200)
        #expect(await rig.ledger.ledger.entry(dose.request.ledgerKey)?.usedIncludedStaleBG == true)
    }

    @Test func withoutTheAskItIsCarbsOnly() async throws {
        let rig = await rig(glucoseAge: 600)
        let dose = try #require(await remote(rig, carbs: 30, estimate: 3.0, glucose: 200, includeStale: false).dose)
        _ = await deliver(rig, dose)
        #expect(initiateBG(rig) == 0)
        #expect(await rig.ledger.ledger.entry(dose.request.ledgerKey)?.usedIncludedStaleBG == false)
    }

    @Test func aReadingPastTheIncludableAgeIsCarbsOnly() async {
        let rig = await rig(glucoseAge: 20 * 60)
        let decision = await remote(rig, carbs: 30, estimate: 4.75, glucose: 200, includeStale: true)
        #expect(decision.refusal == .doseChanged(estimateUnits: 4.75, doseUnits: 3.0))
    }

    /// A correction with no carbs, from the included reading: 90/40 − 0.50 = 1.75 U.
    @Test func aZeroCarbCorrectionFromAnIncludedReading() async throws {
        let rig = await rig(glucoseAge: 600)
        let dose = try #require(await remote(rig, carbs: 0, estimate: 1.75, glucose: 200, includeStale: true).dose)
        #expect(dose.request.carbsGrams == 0)
        _ = await deliver(rig, dose)
        #expect(initiateBG(rig) == 200)
        #expect(rig.pump.arrivals(of: RemoteCarbEntryRequest.self).isEmpty)
    }
}

@Suite struct CartridgeReadinessFailClosedTests {
    private func readiness(after loadState: Int?) -> CartridgeReadiness {
        var state = PumpState()
        var alerts = PumpAlertLists()
        var basal = PumpBasalParts()
        if let loadState {
            _ = PumpReadings.apply(
                LoadStatusResponse(cargo: [0, UInt8(loadState), 0]), to: &state, alerts: &alerts, basal: &basal,
                context: .init(receivedAt: Date(), anchor: nil))
        }
        return state.cartridgeReadiness
    }

    @Test func notReadIsUnknownNotReady() { #expect(readiness(after: nil) == .unknown) }
    @Test func aStateOtherThanLoadingIsReady() {
        for s in [3, 4, 6] { #expect(readiness(after: s) == .ready, "\(s)") }
    }
    @Test func theLoadingStatesAreNotReady() {
        for s in [0, 1, 2] { #expect(readiness(after: s) == .notReady, "\(s)") }
    }
}

/// The ledger's storage rules, seen from the session.
@MainActor
@Suite struct DeliveryLedgerCoordinatorTests {
    @Test(arguments: TestPump.allCases) func anUnreadableLedgerBlocksEveryBolus(_ model: TestPump) async {
        let store = MemoryLedgerStore()
        store.corrupt = true
        let rig = Rig(model: model, ledgerStore: store, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.deliver(composed(1.0)) == .notStarted(.blocked(.ledgerUnreadable)))
        #expect(rig.pump.arrivals.filter { $0.characteristic == .control }.isEmpty)
    }

    @Test(arguments: TestPump.allCases) func aReadableEmptyLedgerDoesntBlock(_ model: TestPump) async {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.ledger.block == nil)
    }

    /// Confirming on the pump lifts the block, the outcome stays unknown, and history can still settle it.
    @Test(arguments: TestPump.allCases) func confirmingOnThePumpLiftsTheBlockAndHistoryStillSettles(_ model: TestPump)
        async throws
    {
        var saved = RemoteBolusLedger()
        _ = saved.begin(DoseRequest(id: "phone-1", origin: .phone, shape: .now(units: 1.0)))
        saved.markAccepted(key, bolusId: 10650, pumpKey: "tandem|1693")
        saved.markUnknown(key)
        let rig = Rig(model: model, ledger: saved, configure: { $0.unsupportedReads = [] })
        try await rig.ledger.confirmOnPump(await rig.ledger.ledger.unresolved.map(\.key))
        #expect(await rig.ledger.block == nil)
        rig.pump.appendHistory(
            typeId: 20,
            body: ScriptedPump.bolusCompletedBody(
                bolusId: 10650, completionStatus: 3, iob: 0, delivered: 1, requested: 1))
        await rig.startHeld()
        #expect(await rig.ledger.ledger.outcome(key) == .delivered(units: 1.0))
    }

    /// A move after the request that can't be saved stays in memory and blocks until a save succeeds.
    @Test(arguments: TestPump.allCases) func anOutcomeThatCantBeSavedBlocks(_ model: TestPump) async {
        let store = MemoryLedgerStore()
        let rig = Rig(model: model, ledgerStore: store, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        store.failFromSave = 3
        _ = await deliver(rig, composed(1.0), for: rig.pump.deliverySeconds(milliunits: 1000) + 5)
        #expect(await rig.ledger.block == .outcomeNotSaved)
        store.failFromSave = nil
        try? await rig.ledger.retrySave()
        #expect(await rig.ledger.block == nil)
    }

    /// The session saves it again on its own: once storage recovers, the block lifts within the retry
    /// interval and the session says so, with no relaunch and nothing for the user to do.
    @Test(arguments: TestPump.allCases) func anOutcomeThatCantBeSavedIsSavedAgainOnItsOwn(_ model: TestPump) async {
        let store = MemoryLedgerStore()
        let rig = Rig(model: model, ledgerStore: store, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        store.failFromSave = 3
        _ = await deliver(rig, composed(1.0), for: rig.pump.deliverySeconds(milliunits: 1000) + 5)
        #expect(await rig.ledger.block == .outcomeNotSaved)
        let saves = store.saveCount
        await rig.run(for: 12, step: 1)
        #expect(await rig.ledger.block == .outcomeNotSaved, "still failing, still blocked")
        // Tried again on the retry interval (5 s), not on every tick.
        #expect((2...3).contains(store.saveCount - saves), "\(store.saveCount - saves) saves in 12 s")
        store.failFromSave = nil
        await rig.run(for: 6, step: 1)
        #expect(await rig.until { await rig.ledger.block == nil })
        #expect(await rig.events.contains(.bolusOutcomesSaved))
        let outcome = await rig.ledger.ledger.outcome(key)
        #expect(outcome != nil)
        #expect(store.saved?.outcome(key) == outcome, "what blocked is now on disk")
    }
}
