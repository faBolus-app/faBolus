import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let ext = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")
private let now = RemoteBolusLedger.Key(peerId: "phone", requestId: "now")

private func extended(now: Double, later: Double, over duration: TimeInterval, id: String = "phone-1") -> ComposedDose {
    ComposedDose(
        request: DoseRequest(
            id: id, origin: .phone, shape: .extended(nowUnits: now, laterUnits: later, duration: duration)),
        calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil, usedIncludedStaleGlucose: false,
        notices: [])
}

/// A bolus all now during an extended bolus's later part, on the scripted Mobi under the real session and link:
/// both followed at once, each settled on its own (after a drop and a relaunch too), either cancelled by its own
/// bolus ID, a second extended bolus refused, and a t:slim unchanged. How a Mobi runs the two together is the
/// scripted pump's guess (docs/ASSUMPTIONS.md).
@MainActor
@Suite struct StandardDuringExtendedTests {
    private func outcome(_ rig: Rig, _ key: RemoteBolusLedger.Key) async -> BolusOutcome? {
        await rig.session.ledger.ledger.outcome(key)
    }

    /// A Mobi delivering an extended bolus (0.5 U now, `later` U over `duration`), past its now part, with the
    /// later part recorded as running.
    private func rigInTheLaterPart(later: Double = 2, over duration: TimeInterval = 1800) async -> Rig {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(
            await rig.session.deliver(extended(now: 0.5, later: later, over: duration)) == .started(ext, .delivering))
        // While the now part runs nothing new starts.
        guard case .notStarted(.blocked(.bolusInProgress)) = await rig.session.deliver(composed(1.0, id: "now")) else {
            Issue.record("a bolus during the now part must be refused")
            return rig
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(rig.pump.activeExtended != nil && rig.pump.activeBolus == nil)
        return rig
    }

    @Test func aBolusAllNowGoesDuringTheLaterPartAndEachIsSettled() async throws {
        let rig = await rigInTheLaterPart()
        let ledger = await rig.session.ledger.ledger
        #expect(ledger.laterParts.map(\.key) == [ext])
        #expect(ledger.entry(ext)?.nowPartDeliveredUnits == 0.5)
        #expect(await rig.session.ledger.block == nil)

        #expect(await rig.session.deliver(composed(1.0, id: "now")) == .started(now, .delivering))
        #expect(rig.pump.activeBolus != nil && rig.pump.activeExtended != nil)
        // The pump took it as a bolus of its own, beside the extended one.
        let ids = await (rig.session.ledger.ledger.entry(ext)?.bolusId, rig.session.ledger.ledger.entry(now)?.bolusId)
        #expect(ids.0 != nil && ids.1 != nil && ids.0 != ids.1)

        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 30, step: 1)
        #expect(await outcome(rig, now) == .delivered(units: 1.0))
        #expect(await outcome(rig, ext) == .delivering)
        // The pump's last-bolus record now names the bolus all now, not the extended bolus's now part: the
        // extended bolus is settled with the now part's amount recorded when it ended.
        await rig.run(for: 1800 + 120, step: 5)
        #expect(await outcome(rig, ext) == .delivered(units: 2.5))
        #expect(await rig.session.ledger.block == nil)
    }

    @Test func aSecondExtendedBolusIsRefusedAndTheBolusAllNowBlocksTheNext() async throws {
        let rig = await rigInTheLaterPart()
        let permissions = rig.pump.arrivals(of: BolusPermissionRequest.self).count
        guard
            case .notStarted(.blocked(.bolusInProgress)) = await rig.session.deliver(
                extended(now: 0.5, later: 1, over: 900, id: "second"))
        else {
            Issue.record("a second extended bolus must be refused")
            return
        }
        #expect(rig.pump.arrivals(of: BolusPermissionRequest.self).count == permissions)

        #expect(await rig.session.deliver(composed(3.0, id: "now")) == .started(now, .delivering))
        guard case .notStarted(.blocked(.bolusInProgress)) = await rig.session.deliver(composed(0.5, id: "third"))
        else {
            Issue.record("a bolus while the bolus all now runs must be refused")
            return
        }
    }

    @Test func theExtendedBolussOwnCancelStopsOnlyItsLaterPart() async throws {
        let rig = await rigInTheLaterPart()
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        let nowId = try #require(await rig.session.ledger.ledger.entry(now)?.bolusId)

        let cancel = await rig.session.cancelBolus(onlyIf: extendedId)
        #expect(cancel.result == .cancelled && cancel.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
        #expect(rig.pump.activeBolus?.id == nowId)
        await rig.run(for: 60, step: 1)
        guard case .stopped(let delivered, let requested)? = await outcome(rig, ext) else {
            Issue.record("expected the extended bolus stopped")
            return
        }
        #expect(requested == 2.5 && delivered >= 0.5 && delivered < 2.5)
        #expect(await outcome(rig, now) == .delivering)
    }

    @Test func theBolusAllNowsCancelLeavesTheLaterPartRunning() async throws {
        let rig = await rigInTheLaterPart()
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        let nowId = try #require(await rig.session.ledger.ledger.entry(now)?.bolusId)
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)

        // A cancel naming no bolus goes to the bolus all now.
        let cancel = await rig.session.cancelBolus(onlyIf: nil)
        #expect(cancel.result == .cancelled && cancel.bolusId == nowId)
        #expect(rig.pump.activeBolus == nil)
        #expect(rig.pump.activeExtended?.id == extendedId)
        await rig.run(for: 30, step: 1)
        guard case .stopped? = await outcome(rig, now) else {
            Issue.record("expected the bolus all now stopped")
            return
        }
        #expect(await outcome(rig, ext) == .delivering)

        // With only the later part left, a cancel goes to it.
        let last = await rig.session.cancelBolus(onlyIf: nil)
        #expect(last.result == .cancelled && last.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
    }

    /// A bolus started on the pump itself during the later part, once a status read has reported it: the one shown
    /// as running.
    private func startThePumpsOwnBolus(_ rig: Rig, id: Int = 4300) async {
        rig.pump.startBolus(id: id, milliunits: 10_000)
        for _ in 0..<90 where await rig.session.activeBolusThisConnection != id { await rig.run(for: 1, step: 1) }
        #expect(await rig.session.activeBolusThisConnection == id)
        #expect(rig.pump.activeBolus?.id == id && rig.pump.activeExtended != nil)
    }

    /// A bolus started on the pump itself during the later part is shown as running, and then as ended, though the
    /// phone's own follow of the later part never reads its status.
    @Test func thePumpsOwnBolusDuringTheLaterPartIsShown() async throws {
        let rig = await rigInTheLaterPart()
        await startThePumpsOwnBolus(rig)
        guard case .inProgress(let shown)? = await rig.session.state.bolusState?.value else {
            Issue.record("expected the pump's own bolus shown")
            return
        }
        #expect(shown.syncIdentifier == "4300")
        rig.pump.stopBolus(completionStatus: ScriptedPump.CompletionStatus.cancelled)
        await rig.run(for: 90, step: 1)
        #expect(await rig.session.state.bolusState?.value == .noBolus)
        #expect(await outcome(rig, ext) == .delivering)
    }

    /// A cancel naming no bolus (a remote's, say) goes to the bolus started on the pump itself, the one shown as
    /// running, before the later part followed beside it; the next one goes to the later part.
    @Test func aCancelNamingNoBolusStopsThePumpsOwnBolusBeforeTheLaterPart() async throws {
        let rig = await rigInTheLaterPart()
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        await startThePumpsOwnBolus(rig)

        let first = await rig.session.cancelBolus(onlyIf: nil)
        #expect(first.result == .cancelled && first.bolusId == 4300)
        #expect(rig.pump.activeBolus == nil)
        #expect(rig.pump.activeExtended?.id == extendedId)
        await rig.run(for: 30, step: 1)
        #expect(await outcome(rig, ext) == .delivering)

        let second = await rig.session.cancelBolus(onlyIf: nil)
        #expect(second.result == .cancelled && second.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
    }

    /// A cancel that names one of the two stops that one, whichever it is.
    @Test(arguments: [true, false])
    func aNamedCancelBesideThePumpsOwnBolusStopsTheOneItNames(namesTheLaterPart: Bool) async throws {
        let rig = await rigInTheLaterPart()
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        await startThePumpsOwnBolus(rig)

        let named = namesTheLaterPart ? extendedId : 4300
        let cancel = await rig.session.cancelBolus(onlyIf: named)
        #expect(cancel.result == .cancelled && cancel.bolusId == named)
        #expect((rig.pump.activeExtended == nil) == namesTheLaterPart)
        #expect((rig.pump.activeBolus == nil) == !namesTheLaterPart)
    }

    /// The last bolus status may still name the extended bolus itself, from its now part: that is the later part's
    /// own bolus, so one cancel stops it, and a refusal is the pump's word on a bolus known to be running.
    @Test func aStatusStillNamingTheExtendedBolusLeavesItsLaterPartTheOneCancelled() async throws {
        let rig = await rigInTheLaterPart()
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        await rig.session.reportActiveBolus(extendedId)
        let cancel = await rig.session.cancelBolus(onlyIf: nil)
        #expect(cancel.result == .cancelled && cancel.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
    }

    /// The pump's own bolus has ended since the last status read, so only the later part runs: the pump answers that
    /// the bolus is over, and the same cancel goes on to the later part.
    @Test func aCancelForAPumpsOwnBolusThatJustEndedGoesOnToTheLaterPart() async throws {
        let rig = await rigInTheLaterPart()
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        await rig.session.reportActiveBolus(4300)
        let cancel = await rig.session.cancelBolus(onlyIf: nil)
        #expect(cancel.result == .cancelled && cancel.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
    }

    /// A cancel naming the extended bolus reaches it while a bolus all now is still starting, even once the later
    /// part has left the session's following (given up as unknown while it may still run): it asks the pump, which
    /// names the later part, and stops it, rather than answering "no bolus" for the bolus that is starting.
    @Test func aCancelNamingTheExtendedBolusReachesItWhileABolusAllNowStarts() async throws {
        var configuration = PumpSession.Configuration()
        // Silence (one and a half deadlines) then comes before a held request's own deadline ends.
        configuration.requestDeadline = 40
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] }, configuration: configuration)
        await rig.startHeld()
        #expect(await rig.session.deliver(extended(now: 3, later: 2, over: 1800)) == .started(ext, .delivering))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 3000) + 60, step: 1)
        #expect(await rig.session.ledger.ledger.laterParts.map(\.key) == [ext])
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)

        // The bolus all now's permission goes unanswered and holds the wire; the later part's poll waits behind it
        // until the later part is given up as unknown.
        rig.pump.answers[MessageKey(BolusPermissionRequest.self)] = .silent
        let session = rig.session
        let delivery = Task { await session.deliver(composed(1.0, id: "now")) }
        for _ in 0..<80 where await outcome(rig, ext)?.isUnknown != true {
            await rig.run(for: 0.5, step: 0.5)
            await rig.settle()
        }
        #expect(await outcome(rig, ext)?.isUnknown == true)
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 1)
        #expect(rig.pump.activeExtended != nil)

        let cancel = Task { await session.cancelBolus(onlyIf: extendedId) }
        await rig.run(for: 60, step: 1)
        let result = await rig.value(of: cancel)
        #expect(result?.result == .cancelled && result?.bolusId == extendedId)
        #expect(rig.pump.activeExtended == nil)
        _ = await rig.value(of: delivery)
    }

    /// A cancel whose extended-status read gets no answer doesn't say no bolus runs: the later part may.
    @Test func aCancelWhoseExtendedReadFailsIsUnconfirmed() async throws {
        let rig = await rigInTheLaterPart()
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        await rig.untilConnected(limit: 30)
        #expect(await outcome(rig, ext)?.isUnknown == true)
        rig.pump.answers[MessageKey(ExtendedBolusStatusRequest.self)] = .silent
        let session = rig.session
        let cancel = Task { await session.cancelBolus() }
        await rig.run(for: 90, step: 1)
        #expect(await rig.value(of: cancel) == .unconfirmed)
        #expect(rig.pump.activeExtended != nil)
    }

    /// An old tap naming a bolus that has ended stops nothing, even with another bolus running.
    @Test func aCancelNamingAnEndedBolusSendsNothing() async throws {
        let rig = await rigInTheLaterPart()
        #expect(await rig.session.deliver(composed(1.0, id: "now")) == .started(now, .delivering))
        let nowId = try #require(await rig.session.ledger.ledger.entry(now)?.bolusId)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 30, step: 1)
        #expect(await outcome(rig, now) == .delivered(units: 1.0))
        let cancels = rig.pump.arrivals(of: CancelBolusRequest.self).count
        let cancel = await rig.session.cancelBolus(onlyIf: nowId)
        #expect(cancel.result == .noBolus)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        #expect(rig.pump.activeExtended != nil)
    }

    /// A cancel aimed at a request goes to that request's bolus only: while the bolus all now runs it stops that,
    /// and once it has ended it stops nothing, the later part beside it running on.
    @Test func aCancelForARequestStopsOnlyItsOwnBolus() async throws {
        let rig = await rigInTheLaterPart()
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        let nowId = try #require(await rig.session.ledger.ledger.entry(now)?.bolusId)
        let cancel = await rig.session.cancelBolus(for: now)
        #expect(cancel.result == .cancelled && cancel.bolusId == nowId)
        #expect(rig.pump.activeBolus == nil && rig.pump.activeExtended != nil)
        await rig.run(for: 30, step: 1)

        let cancels = rig.pump.arrivals(of: CancelBolusRequest.self).count
        let again = await rig.session.cancelBolus(for: now)
        #expect(again.result == .noBolus && again.bolusId == nil)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        #expect(rig.pump.activeExtended != nil)
    }

    /// A cancel aimed at a request still being started stops it before InitiateBolus, with nothing sent to the
    /// pump for the later part; one aimed at a request that hasn't reached the session yet stops it when it does.
    @Test func aCancelForARequestStartingOrNotYetArrivedStopsItBeforeInitiateBolus() async throws {
        let rig = await rigInTheLaterPart()
        let initiates = rig.pump.arrivals(of: InitiateBolusRequest.self).count
        let cancels = rig.pump.arrivals(of: CancelBolusRequest.self).count
        rig.pump.nextAnswers[MessageKey(BolusPermissionRequest.self)] = [.late(seconds: 5)]
        let session = rig.session
        let delivery = Task { await session.deliver(composed(1.0, id: "now")) }
        for _ in 0..<40 where rig.pump.arrivals(of: BolusPermissionRequest.self).count < 2 {
            await rig.run(for: 0.25, step: 0.25)
            await rig.settle()
        }
        #expect(await session.cancelBolus(for: now).result == .stoppedBeforeStart)
        await rig.run(for: 20, step: 1)
        #expect(await rig.value(of: delivery) == .started(now, .failed(reason: PumpSession.cancelledBeforeStartReason)))

        let late = RemoteBolusLedger.Key(peerId: "phone", requestId: "late")
        #expect(await session.cancelBolus(for: late).result == .stoppedBeforeStart)
        #expect(
            await session.deliver(composed(1.0, id: "late"))
                == .started(late, .failed(reason: PumpSession.cancelledBeforeStartReason)))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == initiates)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        #expect(rig.pump.activeExtended != nil)
    }

    /// A cancel for a request whose entry may still run but has no bolus ID cancels the bolus all now the pump
    /// reports running, which may be that request's, never the later part; with none running it sends nothing.
    @Test func aCancelForARequestWithNoBolusIDStopsTheReportedBolusAllNowOnly() async throws {
        let rig = await rigInTheLaterPart()
        let request = DoseRequest(id: "no-id", origin: .phone, shape: .now(units: 1))
        guard case .proceed = try await rig.session.ledger.begin(request, now: rig.clock.date) else {
            Issue.record("the request should be recorded")
            return
        }
        let cancels = rig.pump.arrivals(of: CancelBolusRequest.self).count
        #expect(await rig.session.cancelBolus(for: request.ledgerKey).result == .noBolus)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == cancels, "nothing runs but the later part")

        rig.pump.startBolus(id: 4242, milliunits: 3000)
        let cancel = await rig.session.cancelBolus(for: request.ledgerKey)
        #expect(cancel.result == .cancelled && cancel.bolusId == 4242)
        #expect(rig.pump.activeBolus == nil && rig.pump.activeExtended != nil)
    }

    /// With the ledger unreadable no request's bolus ID can be known: a cancel for one cancels the bolus all now
    /// the pump reports running, never the later part, and with none running sends nothing.
    @Test func withTheLedgerUnreadableACancelForARequestStopsTheReportedBolusAllNowOnly() async throws {
        let store = MemoryLedgerStore()
        store.corrupt = true
        let rig = Rig(model: .mobi, ledgerStore: store, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.ledger.block == .ledgerUnreadable)
        rig.pump.startExtended(id: 4100, milliunits: 2000, seconds: 3600)
        let key = RemoteBolusLedger.Key(peerId: "liveActivity", requestId: "before-the-relaunch")
        let cancels = rig.pump.arrivals(of: CancelBolusRequest.self).count
        #expect(await rig.session.cancelBolus(for: key).result == .stoppedBeforeStart)
        #expect(rig.pump.arrivals(of: CancelBolusRequest.self).count == cancels)
        #expect(rig.pump.activeExtended != nil)

        rig.pump.startBolus(id: 4101, milliunits: 3000)
        let cancel = await rig.session.cancelBolus(for: key)
        #expect(cancel.result == .cancelled && cancel.bolusId == 4101)
        #expect(rig.pump.activeBolus == nil && rig.pump.activeExtended != nil)
    }

    /// A bolus all now cancelled during the later part, on a pump whose history pages haven't been read yet on
    /// this pairing, is settled from history at once, with what went in: its search's page request goes while
    /// the later part is followed. A sync asked for meanwhile still sends no untested page request then, and
    /// steps aside rather than hold the stream; left waiting, it would hold the bolus "delivering", blocking the
    /// next bolus, until the later part ended.
    @Test func aBolusAllNowCancelledBeforeHistoryIsReadIsSettledFromHistoryAtOnce() async throws {
        let rig = await rigInTheLaterPart(later: 2, over: 3 * 3600)
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "no history page read yet")
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        // A sync asked for now (a notice, or the user's "Sync history now") steps aside, sending no page.
        let session = rig.session
        let sync = Task { await session.syncHistory() }
        await rig.run(for: 5, step: 1)
        #expect(await rig.value(of: sync, within: 10) != nil, "the sync returned")
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "no untested page from a sync")
        // The pump's last-bolus record doesn't settle it, so only history can.
        rig.pump.answers[MessageKey(LastBolusStatusV3Request.self)] = .cargo(
            Array(repeating: 0, count: LastBolusStatusV3Response.props.size))
        #expect(await session.cancelBolus(for: now).result == .cancelled)
        await rig.run(for: 30, step: 1)
        guard case .stopped(let delivered, let requested)? = await outcome(rig, now) else {
            Issue.record("expected it stopped, from history, got \(String(describing: await outcome(rig, now)))")
            return
        }
        #expect(requested == 5 && delivered > 0 && delivered < 5)
        #expect(!rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "the search read the pump's log")
        #expect(rig.pump.activeExtended != nil)
        #expect(await rig.session.ledger.block == nil, "nothing left blocking the next bolus all now")
    }

    /// A sync whose first page request was still queued, behind a delivery, when the bolus came to be followed
    /// withdraws it and steps aside: it doesn't hold the stream, and a search settling a bolus behind it, until
    /// the bolus followed ends.
    @Test func aSyncPageQueuedWhenABolusComesToBeFollowedIsWithdrawn() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "no history page read yet")
        // The sync's log-bounds read answers late, so the delivery claims the link before the sync's page goes.
        rig.pump.nextAnswers[MessageKey(HistoryLogStatusRequest.self)] = [.late(seconds: 3)]
        let session = rig.session
        let sync = Task { await session.syncHistory() }
        for _ in 0..<40 where rig.pump.arrivals(of: HistoryLogStatusRequest.self).isEmpty {
            await rig.run(for: 0.1, step: 0.1)
            await rig.settle()
        }
        let delivery = Task { await session.deliver(extended(now: 0.5, later: 2, over: 3600)) }
        await rig.run(for: 30, step: 1)
        #expect(await rig.value(of: delivery) == .started(ext, .delivering))
        #expect(await rig.value(of: sync, within: 10) != nil, "the sync stepped aside")
        #expect(await session.historyBusy == false, "the stream is free for a search")
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "no untested page from a sync")
        #expect(await session.followingBolus)
    }

    /// A search's history page this pump's class is suspected of rejecting goes as a probe, and is held while the
    /// later part is followed as every untested probe is: the exemption is for a page with nothing against it.
    @Test func aSuspectedSearchPageIsHeldWhileTheLaterPartIsFollowed() async throws {
        let rig = await rigInTheLaterPart(later: 2, over: 3 * 3600)
        await rig.session.recordStrikeForTest(MessageKey(HistoryLogRequest.self))
        #expect(await rig.session.isSuspected(HistoryLogRequest(startLog: 0, numberOfLogs: 1)))
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        rig.pump.answers[MessageKey(LastBolusStatusV3Request.self)] = .cargo(
            Array(repeating: 0, count: LastBolusStatusV3Response.props.size))
        #expect(await rig.session.cancelBolus(for: now).result == .cancelled)
        await rig.run(for: 30, step: 1)
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "no suspected page while followed")
        #expect(rig.pump.activeExtended != nil)
    }

    /// A search's untested page that goes while the later part is followed has a short deadline: a pump silent on
    /// it holds the later part's cancel queued behind it for seconds, not a whole request deadline.
    @Test func aSilentSearchPageHoldsTheLaterPartsCancelOnlyBriefly() async throws {
        let rig = await rigInTheLaterPart(later: 2, over: 3 * 3600)
        let extendedId = try #require(await rig.session.ledger.ledger.entry(ext)?.bolusId)
        #expect(await rig.session.deliver(composed(5.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        rig.pump.answers[MessageKey(LastBolusStatusV3Request.self)] = .cargo(
            Array(repeating: 0, count: LastBolusStatusV3Response.props.size))
        rig.pump.answers[MessageKey(HistoryLogRequest.self)] = .silent
        let session = rig.session
        #expect(await session.cancelBolus(for: now).result == .cancelled)
        for _ in 0..<60 where rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty {
            await rig.run(for: 0.25, step: 0.25)
            await rig.settle()
        }
        #expect(!rig.pump.arrivals(of: HistoryLogRequest.self).isEmpty, "the search's page is on the wire")
        let cancel = Task { await session.cancelBolus(onlyIf: extendedId) }
        await rig.run(for: 10, step: 1)
        #expect(rig.pump.activeExtended == nil, "the later part's cancel went within seconds")
        #expect(await rig.value(of: cancel, within: 10)?.result == .cancelled)
    }

    /// A t:slim's history pages are on record for its class, so a bolus followed never holds them: nothing changes
    /// for a t:slim's syncs or searches.
    @Test func aTSlimsHistoryPagesAreNeverHeld() async throws {
        let rig = Rig(model: .tslim, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.deliver(composed(3.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 5, step: 1)
        #expect(await rig.session.followingBolus)
        #expect(await rig.session.historyPagesHeld == false)
    }

    /// A link drop with both running: each is unknown, and each is settled from the pump's records once it
    /// ends, the extended one with the now part's recorded amount.
    @Test func aDropWithBothRunningSettlesEachFromThePumpsRecords() async throws {
        let rig = await rigInTheLaterPart()
        #expect(await rig.session.deliver(composed(3.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        #expect(await outcome(rig, now)?.isUnknown == true)
        #expect(await outcome(rig, ext)?.isUnknown == true)
        #expect(await rig.session.ledger.block != nil)
        await rig.untilConnected(limit: 30)

        await rig.run(for: rig.pump.deliverySeconds(milliunits: 3000) + 60, step: 1)
        #expect(await outcome(rig, now) == .delivered(units: 3.0))
        #expect(await outcome(rig, ext)?.isUnknown == true)
        await rig.run(for: 1800 + 5 * 60, step: 5)
        #expect(await outcome(rig, ext) == .delivered(units: 2.5))
        #expect(await rig.session.ledger.block == nil)
    }

    /// A relaunch with both running: both restart unknown, and each is settled from the pump's records, the
    /// extended one with the now part's amount saved before the relaunch.
    @Test func aRelaunchWithBothRunningSettlesEach() async throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let clock: UInt32 = 512_442_842  // the scripted pump's clock at its start
        var saved = RemoteBolusLedger()
        _ = saved.begin(
            DoseRequest(id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            now: at)
        saved.markAccepted(ext, bolusId: 20, pumpKey: "tandem|1693", pumpClock: clock &- 600, now: at)
        saved.markDelivering(ext, now: at)
        saved.markLaterPart(ext, nowDelivered: 0.5, now: at)
        _ = saved.begin(DoseRequest(id: "now", origin: .phone, shape: .now(units: 3)), now: at)
        saved.markAccepted(now, bolusId: 21, pumpKey: "tandem|1693", pumpClock: clock &- 5, now: at)
        saved.markDelivering(now, now: at)

        let rig = Rig(
            model: .mobi, ledger: saved,
            configure: {
                $0.unsupportedReads = []
                $0.startExtended(id: 20, milliunits: 2000, seconds: 1200)
                $0.startBolus(id: 21, milliunits: 3000)
            })
        #expect(await rig.ledger.ledger.outcome(ext)?.isUnknown == true)
        #expect(await rig.ledger.ledger.outcome(now)?.isUnknown == true)
        await rig.startHeld()

        await rig.run(for: rig.pump.deliverySeconds(milliunits: 3000) + 60, step: 1)
        #expect(await outcome(rig, now) == .delivered(units: 3.0))
        await rig.run(for: 1200 + 5 * 60, step: 5)
        #expect(await outcome(rig, ext) == .delivered(units: 2.5))
        #expect(await rig.session.ledger.block == nil)
    }

    // MARK: - The IOB check

    @Test func theIOBCheckAllowsForWhatTheLaterPartDelivers() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let readings = [
            IOBReading(units: 1.0, readAt: at.addingTimeInterval(-60)), IOBReading(units: 1.1, readAt: nil)
        ]
        // 4 U over 15 minutes: the timed reading is raised by what 60 s of it delivers.
        let raised = PumpSession.iobSizedFrom(readings, laterUnitsPerSecond: 4.0 / 900, now: at)
        #expect(abs(raised - (1.0 + 60 * 4.0 / 900)) < 1e-9)
        // A reading with no time gets nothing added, and with no later part the largest reading is used, as
        // before.
        #expect(
            PumpSession.iobSizedFrom(readings, laterUnitsPerSecond: 4.0 / 900, now: at.addingTimeInterval(-59)) == 1.1)
        #expect(PumpSession.iobSizedFrom(readings, laterUnitsPerSecond: 0, now: at) == 1.1)
        // A reading from the future (a clock step) adds nothing.
        #expect(
            PumpSession.iobSizedFrom(
                [IOBReading(units: 1.0, readAt: at.addingTimeInterval(30))], laterUnitsPerSecond: 1, now: at) == 1.0)
    }

    // MARK: - The t:slim

    /// A t:slim is never sent an extended bolus, so it never has a later part: one bolus at a time, with no
    /// extended status read and no later part recorded.
    @Test func aTslimKeepsOneBolusAtATime() async throws {
        let rig = Rig(model: .tslim, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.deliver(composed(2.0, id: "now")) == .started(now, .delivering))
        await rig.run(for: 20, step: 1)
        guard case .notStarted(.blocked(.bolusInProgress)) = await rig.session.deliver(composed(0.5, id: "next")) else {
            Issue.record("a second bolus on a t:slim must be refused")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 2000) + 30, step: 1)
        #expect(await outcome(rig, now) == .delivered(units: 2.0))
        #expect(await rig.session.ledger.ledger.laterParts.isEmpty)
        #expect(rig.pump.arrivals(of: ExtendedBolusStatusRequest.self).isEmpty)
    }
}

extension PumpSession {
    /// One error-0 drop recorded for `key` on this unit: the request is then untested and suspected.
    func recordStrikeForTest(_ key: MessageKey) {
        guard let unit = identity?.unit else { return }
        record.support.record(.droppedAfterError, for: key, on: unit, note: "test strike")
    }
}

extension PumpSession {
    /// Stands in for a bolus status read just now that names `bolusId`.
    fileprivate func reportActiveBolus(_ bolusId: Int) { activeBolusSeen = (bolusId, uptime()) }
}
