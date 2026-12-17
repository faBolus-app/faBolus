import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")

private func readU32(_ b: [UInt8], _ i: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << (8 * UInt32($1)) }
}
private let earlier = RemoteBolusLedger.Key(peerId: "phone", requestId: "earlier")

/// An extended dose as the composer builds one.
private func extended(now: Double, later: Double, over duration: TimeInterval, id: String = "phone-1") -> ComposedDose {
    ComposedDose(
        request: DoseRequest(
            id: id, origin: .phone, shape: .extended(nowUnits: now, laterUnits: later, duration: duration)),
        calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil, usedIncludedStaleGlucose: false,
        notices: [])
}

/// A bolus on the scripted Mobi under the real session and link: the unknown outcome settled from the pump's
/// records, the block they can't lift, and the extended bolus a t:slim is never sent.
@MainActor
@Suite struct MobiBolusTests {
    /// A Mobi with one bolus delivered and settled, so its last-bolus record names a finished bolus.
    private func rigWithAnEarlierBolus(_ model: TestPump = .mobi) async -> Rig {
        let rig = Rig(model: model, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(composed(0.5, id: "earlier"))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 5)
        #expect(await rig.session.ledger.ledger.outcome(earlier) == .delivered(units: 0.5))
        await rig.run(for: 5 * 60, step: 5)
        return rig
    }

    // MARK: - The unknown outcome

    /// InitiateBolus never reached the pump and the link dropped: on reconnecting, nothing is running and the
    /// pump's last bolus comes before this one on its counter, so it never started. Settled from the pump's
    /// status records, without a history search reaching back past it.
    @Test func aBolusTheMobiNeverGotIsSettledFromItsCounter() async throws {
        let rig = await rigWithAnEarlierBolus()
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        guard case .started(_, .unknown) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("expected an unknown outcome")
            return
        }
        await rig.run(for: 30, step: 1)
        #expect(
            await rig.session.ledger.ledger.outcome(key) == .failed(reason: RemoteBolusLedger.neverStartedReason))
        #expect(await rig.session.ledger.block == nil)
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 2)
    }

    /// The pump ran the bolus and its reply was lost: the records say it is running, then its last-bolus
    /// record names it finished, with what went in.
    @Test func aLostReplyToABolusTheMobiRanIsSettledFromItsLastBolusRecord() async throws {
        let rig = await rigWithAnEarlierBolus()
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)]
        _ = await rig.session.deliver(composed(1.0))
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 1.0))
        #expect(await rig.session.ledger.block == nil)
    }

    /// A cancel while the pump still answers `requesting`: the pump keeps no record of the bolus, and its
    /// last-bolus record goes on naming the one before. With nothing running, the counter settles it as
    /// never started.
    @Test func aBolusCancelledWhileRequestingIsSettledAsNeverStarted() async throws {
        let rig = await rigWithAnEarlierBolus()
        _ = await rig.session.deliver(composed(1.0))
        await rig.run(for: 3)
        #expect(await rig.session.cancelBolus() == .cancelled)
        #expect(rig.pump.cancelledWhileRequesting.count == 1)
        await rig.run(for: 30, step: 1)
        #expect(
            await rig.session.ledger.ledger.outcome(key) == .failed(reason: RemoteBolusLedger.neverStartedReason))
    }

    /// With no finished bolus on the pump (or history that doesn't reach back), the records can't say: the
    /// block stays, across the connection, and the user clears it in the app beside a fresh read.
    @Test func whenThePumpCantSayTheBlockStaysUntilClearedBesideAFreshRead() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        _ = await rig.session.deliver(composed(1.0))
        await rig.run(for: 10 * 60, step: 5)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        guard case .unknownOutcome = await rig.session.ledger.block else {
            Issue.record("expected the block")
            return
        }
        rig.pump.insulinOnBoardMilliunits = 1250
        let review = try #require(await rig.session.readForUnknownOutcomeReview())
        #expect(review.insulinOnBoardUnits == 1.25)
        #expect(review.lastBolus == nil)
        #expect(try await rig.session.ledger.confirmOnPump(key, now: rig.clock.date))
        #expect(await rig.session.ledger.block == nil)
        // It stays unknown, for the pump's records to settle later.
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
    }

    /// The review shows the pump's last finished bolus, read just now.
    @Test func theReviewShowsThePumpsLastBolus() async throws {
        let rig = await rigWithAnEarlierBolus()
        let review = try #require(await rig.session.readForUnknownOutcomeReview())
        #expect(review.lastBolus?.deliveredUnits == 0.5)
        #expect(review.lastBolus?.syncIdentifier == "\(rig.pump.completed.last?.id ?? -1)")
        // Not on a pump that isn't connected.
        rig.transport.pumpWalksAway()
        await rig.run(for: 10)
        #expect(await rig.session.readForUnknownOutcomeReview() == nil)
    }

    /// A t:slim keeps its rule: its counter and last-bolus record settle nothing, and history that doesn't
    /// reach back leaves the outcome unknown for the user to confirm on the pump.
    @Test func aTslimNeverSettlesFromItsCounter() async throws {
        let rig = await rigWithAnEarlierBolus(.tslim)
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: false)]
        _ = await rig.session.deliver(composed(1.0))
        await rig.run(for: 60, step: 1)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        #expect(await rig.session.readForUnknownOutcomeReview() == nil)
    }

    /// The verdict's rules, one by one.
    @Test func theRecordsVerdict() throws {
        func entry(_ shape: DoseRequest.Shape, bolusId: Int = 100) throws -> RemoteBolusLedger.Entry {
            var ledger = RemoteBolusLedger()
            let request = DoseRequest(id: "r", origin: .phone, shape: shape)
            _ = ledger.begin(request)
            ledger.markAccepted(request.ledgerKey, bolusId: bolusId, pumpKey: "p")
            ledger.markUnknown(request.ledgerKey)
            return try #require(ledger.entry(request.ledgerKey))
        }
        func current(active: Bool, id: Int) -> CurrentBolusStatusResponse {
            CurrentBolusStatusResponse(cargo: [active ? 1 : 0] + le16(id) + [UInt8](repeating: 0, count: 12))
        }
        func last(
            id: Int, status: UInt8 = 4, delivered: UInt32 = 1000, requested: UInt32 = 1000,
            extended: (Int, UInt32)? = nil, at time: UInt32 = 1050
        ) -> LastBolusStatusV3Response {
            var v = [UInt8](repeating: 0, count: 53)
            v[1] = status
            v.replaceSubrange(2..<4, with: le16(id))
            v.replaceSubrange(6..<10, with: le32(time))
            v.replaceSubrange(30..<34, with: le32(time))
            v.replaceSubrange(10..<14, with: le32(delivered))
            v.replaceSubrange(17..<21, with: le32(requested))
            if let (xid, xdelivered) = extended {
                v[25] = 4
                v.replaceSubrange(26..<28, with: le16(xid))
                v.replaceSubrange(34..<38, with: le32(xdelivered))
                v.replaceSubrange(41..<45, with: le32(2000))
            }
            return LastBolusStatusV3Response(cargo: v)
        }
        // Records from pump time 1050: after the earliest this bolus's could be (1000), before its acceptance (1100).
        func verdict(
            _ entry: RemoteBolusLedger.Entry, _ current: CurrentBolusStatusResponse, _ last: LastBolusStatusV3Response,
            _ notBefore: UInt32? = 1000, _ restarted: Bool, acceptedAt: UInt32? = 1100
        ) -> PumpSession.PumpRecordsVerdict {
            PumpSession.pumpRecordsVerdict(
                for: entry, current: current, last: last, notBefore: notBefore, acceptedAt: acceptedAt,
                logRestarted: restarted)
        }
        let one = try entry(.now(units: 1))
        #expect(verdict(one, current(active: true, id: 100), last(id: 99), 1000, false) == .running)
        #expect(
            verdict(one, current(active: false, id: 0), last(id: 100, delivered: 600), 1000, false) == .delivered(0.6))
        // Another amount under the same ID is another bolus.
        #expect(
            verdict(one, current(active: false, id: 0), last(id: 100, requested: 2000), 1000, false) != .delivered(1))
        #expect(verdict(one, current(active: false, id: 0), last(id: 99), 1000, false) == .neverStarted)
        // A record naming an extended bolus whose later part ran is its now part, which a bolus all now during the
        // later part may not have replaced: it doesn't say this one never started.
        #expect(
            PumpSession.pumpRecordsVerdict(
                for: one, current: current(active: false, id: 0), last: last(id: 99), notBefore: 1000,
                acceptedAt: 1100, logRestarted: false, laterPartBolusIds: [99]) == .undecided)
        // Wrapping: 65535 comes before 1.
        let wrapped = try entry(.now(units: 1), bolusId: 1)
        #expect(verdict(wrapped, current(active: false, id: 0), last(id: 65535), 1000, false) == .neverStarted)
        // Not while another bolus runs, not past a log restart, not from a record that isn't finished, not when
        // the last bolus comes after it.
        #expect(verdict(one, current(active: true, id: 101), last(id: 99), 1000, false) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 99), 1000, true) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 99, status: 3), 1000, false) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 99, status: 0), 1000, false) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 101), 1000, false) == .undecided)
        // An extended bolus: only both halves finished and naming it.
        let x = try entry(.extended(nowUnits: 1, laterUnits: 2, duration: 3600))
        #expect(
            verdict(x, current(active: false, id: 0), last(id: 100, extended: (100, 1500)), 1000, false)
                == .delivered(2.5))
        #expect(
            verdict(x, current(active: false, id: 0), last(id: 99, extended: (100, 1500)), 1000, false) == .undecided)
        #expect(verdict(x, current(active: false, id: 0), last(id: 99), 1000, false) == .undecided)
        // A record from after this bolus's acceptance, whatever its ID, doesn't say this one never started.
        #expect(verdict(one, current(active: false, id: 0), last(id: 99, at: 1200), 1000, false) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 99), 1000, false, acceptedAt: nil) == .undecided)
        // Without the earliest time a record can carry, or past a log restart, no record settles it.
        #expect(verdict(one, current(active: false, id: 0), last(id: 100, delivered: 600), nil, false) == .undecided)
        #expect(verdict(one, current(active: false, id: 0), last(id: 100, delivered: 600), 1000, true) == .undecided)
        // Nothing is running only on status 0: any other (a pause not on record, say) may be a bolus going on.
        func odd(_ status: UInt8, id: Int) -> CurrentBolusStatusResponse {
            CurrentBolusStatusResponse(cargo: [status] + le16(id) + [UInt8](repeating: 0, count: 12))
        }
        #expect(verdict(one, odd(3, id: 7), last(id: 99), 1000, false) == .undecided)
        #expect(verdict(one, odd(3, id: 100), last(id: 99), 1000, false) == .running)
        #expect(PumpSession.precedes(99, 100) && !PumpSession.precedes(100, 100) && !PumpSession.precedes(101, 100))
    }

    /// History holds a record per part of an extended bolus; neither is the bolus, so neither settles it, even
    /// with a requested amount of 0 that names any bolus all now.
    @Test func historyNeverSettlesAnExtendedBolus() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(
            id: "x", origin: .phone, shape: .extended(nowUnits: 1, laterUnits: 1, duration: 900))
        _ = ledger.begin(request)
        ledger.markAccepted(request.ledgerKey, bolusId: 100, pumpKey: "p", pumpClock: 1000)
        ledger.markUnknown(request.ledgerKey)
        let entry = try #require(ledger.entry(request.ledgerKey))
        for requested in [0.0, 1, 2] {
            let found = HistoryBolus(
                sequence: 1, bolusId: 100, pumpTime: 1100, deliveredUnits: 1, requestedUnits: requested)
            #expect(!(await rig.session.names(found, entry)))
        }
    }

    /// The review names the bolus the pump still runs, so it can't be cleared: here an extended bolus's later
    /// part after a drop.
    @Test func theReviewNamesABolusStillRunning() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(extended(now: 0.5, later: 2, over: 3600))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        await rig.untilConnected(limit: 30)
        let id = try #require(await rig.session.ledger.ledger.entry(key)?.bolusId)
        let review = try #require(await rig.session.readForUnknownOutcomeReview())
        #expect(review.runningBolusIds.contains(id))
        // Once it ends, it's no longer named, and the extended half shows.
        await rig.run(for: 3600, step: 10)
        let after = await rig.session.readForUnknownOutcomeReview()
        #expect(after?.runningBolusIds.contains(id) == false)
    }

    /// A later part the pump goes on calling running past its own times isn't believed for settling: inside
    /// them the outcome waits, past them the last-bolus record settles it. A cancel still goes to whatever the
    /// pump names running, so a stale status never leaves the user without one.
    @Test func runningPastItsOwnTimesIsntBelievedForSettling() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(extended(now: 0.5, later: 0.5, over: 900))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        let id = try #require(await rig.session.ledger.ledger.entry(key)?.bolusId)
        // From now on the pump's extended status always names this bolus as running, even once it has ended.
        rig.pump.answers[MessageKey(ExtendedBolusStatusRequest.self)] = .cargo(
            [1] + le16(id) + [UInt8](repeating: 0, count: 15))
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        await rig.untilConnected(limit: 30)
        // The later part has ended (900 s) but its times allow it to run: not settled yet.
        await rig.run(for: 900 + 60, step: 15)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        // Past acceptance + duration + the longest a bolus is followed: the record settles it.
        await rig.run(for: 31 * 60, step: 15)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 1.0))
        // A cancel still goes to what the pump names running.
        #expect(await rig.session.cancelBolus(onlyIf: nil).bolusId == id)
    }

    // MARK: - The extended bolus

    /// Half now, half over 15 minutes: InitiateBolus carries both parts as Tandem's Mobi app sends them, the
    /// session follows the later part by ExtendedBolusStatus and settles both halves from LastBolusStatus C.
    @Test func anExtendedBolusDeliversBothPartsAndIsSettled() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.deliver(extended(now: 0.5, later: 0.5, over: 900)) == .started(key, .delivering))
        let sent = try #require(rig.pump.arrivals(of: InitiateBolusRequest.self).last)
        #expect(readU32(sent.cargo, 0) == 500)
        #expect(readU32(sent.cargo, 25) == 500)
        #expect(readU32(sent.cargo, 29) == 900)
        #expect(sent.cargo[8] & 4 != 0)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 30, step: 1)
        // The now part is done; the later part runs, and blocks a second extended bolus (a bolus all now may go
        // alongside it: StandardDuringExtendedTests).
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivering)
        #expect(rig.pump.activeExtended != nil)
        guard
            case .notStarted(.blocked(.bolusInProgress)) = await rig.session.deliver(
                extended(now: 0.5, later: 0.5, over: 900, id: "next"))
        else {
            Issue.record("a second extended bolus during the later part must be refused")
            return
        }
        await rig.run(for: 900 + 60, step: 5)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 1.0))
        #expect(!rig.pump.arrivals(of: ExtendedBolusStatusRequest.self).isEmpty)
        // The later part was polled at its own pace, not every second.
        #expect(rig.pump.arrivals(of: ExtendedBolusStatusRequest.self).count < 60)
    }

    /// All of it later: no now part, so the pump's bolus status never names it, and the later part alone is
    /// followed.
    @Test func anExtendedBolusWithNothingNowIsFollowedToItsEnd() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        #expect(await rig.session.deliver(extended(now: 0, later: 2, over: 900)) == .started(key, .delivering))
        await rig.run(for: 15 + 900 + 60, step: 5)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 2.0))
    }

    /// A cancel in the later part stops it; what went in is settled from the record as a stopped bolus.
    @Test func cancellingTheLaterPartStopsIt() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(extended(now: 0.5, later: 2, over: 3600))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 15 * 60, step: 5)
        #expect(await rig.session.cancelBolus() == .cancelled)
        await rig.run(for: 60, step: 1)
        guard case .stopped(let delivered, let requested)? = await rig.session.ledger.ledger.outcome(key) else {
            Issue.record("expected a stopped bolus")
            return
        }
        #expect(requested == 2.5)
        #expect(delivered > 0.5 && delivered < 2.5)
    }

    /// A link drop during the later part: unknown, then settled from LastBolusStatus C once it has ended.
    @Test func aDropDuringTheLaterPartIsSettledOnceItEnds() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(extended(now: 0.5, later: 0.5, over: 900))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        await rig.run(for: 900 + 5 * 60, step: 5)
        #expect(await rig.session.ledger.ledger.outcome(key) == .delivered(units: 1.0))
    }

    /// After a drop the later part is no longer followed, and the bolus status doesn't name it: a cancel still
    /// finds it by ExtendedBolusStatus and stops it.
    @Test func theLaterPartCanBeCancelledAfterADrop() async throws {
        let rig = Rig(model: .mobi, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        _ = await rig.session.deliver(extended(now: 0.5, later: 2, over: 3600))
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        rig.transport.drop()
        await rig.run(for: 5, step: 1)
        await rig.untilConnected(limit: 30)
        #expect(await rig.session.ledger.ledger.outcome(key)?.isUnknown == true)
        #expect(rig.pump.activeExtended != nil)
        #expect(await rig.session.cancelBolus() == .cancelled)
        await rig.run(for: 5, step: 1)
        #expect(rig.pump.activeExtended == nil)
    }

    /// TandemKit's write table takes an extended InitiateBolus on either model, so the session refuses one for
    /// a t:slim itself: nothing recorded, nothing sent.
    @Test func aTslimIsNeverSentAnExtendedBolus() async throws {
        let rig = Rig(model: .tslim)
        await rig.startHeld()
        #expect(
            await rig.session.deliver(extended(now: 0.5, later: 0.5, over: 900)) == .notStarted(.extendedNotOffered))
        #expect(await rig.session.ledger.ledger.entry(key) == nil)
        #expect(rig.pump.arrivals(of: BolusPermissionRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
    }

    /// The app's build delivers a Mobi a bolus, and an extended one (the owner's decision of 2026-12-16).
    @Test func theAppsBuildDeliversToAMobi() async {
        let rig = Rig(model: .mobi, asShipped: true, configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        guard case .started = await rig.session.deliver(extended(now: 0.5, later: 0.5, over: 900)) else {
            Issue.record("expected the extended bolus started")
            return
        }
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).count == 1)
    }
}
