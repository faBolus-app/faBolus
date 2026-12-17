import Foundation
import Testing

@testable import faBolusCore

/// A remote's bolus on a Mobi: the extended bolus by the phone's rules, checked against the split the user
/// confirmed on the remote, and what the remote's status offers.
@Suite struct MobiRemoteBolusCoreTests {
    typealias F = DoseFixtures

    private func mobi<T>(_ body: () throws -> T) rethrows -> T { try F.$under.withValue(.mobi, operation: body) }

    /// 60 g at 180 mg/dL is 7.25 U, of which 6.00 U food (the fixtures' calculator).
    private func request(
        nowPercent: Int = 50, duration: TimeInterval = 7200, now: Double = 4.25, later: Double = 3,
        amount: RemoteDoseRequest.Amount = F.carbs(60, estimate: 7.25), id: String = "watch-ext"
    ) -> RemoteDoseRequest {
        var r = F.remote(amount, id: id)
        r.extended = .init(
            choice: .init(nowPercent: nowPercent, duration: duration), nowUnits: now, laterUnits: later)
        return r
    }

    private func compose(_ request: RemoteDoseRequest, context: DoseContext = F.context()) -> RemoteDoseDecision {
        DoseComposer.composeRemote(request, ledger: RemoteBolusLedger(), context: context)
    }

    @Test func aWatchExtendsTheFoodOnAMobiWithTheCorrectionNow() {
        mobi {
            guard case .deliver(let dose) = compose(request()) else {
                Issue.record("not delivered: \(compose(request()))")
                return
            }
            #expect(dose.request.shape == .extended(nowUnits: 4.25, laterUnits: 3, duration: 7200))
            #expect(dose.request.carbsGrams == 60)
            // Units the user dialed are all food, as on the phone.
            let units = request(nowPercent: 50, now: 2, later: 2, amount: .units(4))
            guard case .deliver(let dialed) = compose(units) else {
                Issue.record("units not delivered: \(compose(units))")
                return
            }
            #expect(dialed.request.shape == .extended(nowUnits: 2, laterUnits: 2, duration: 7200))
        }
    }

    @Test func aSplitOtherThanThePhonesIsRefusedWithThePhonesSplit() {
        mobi {
            // The user saw 4.00 now and 3.25 later; the phone's split is 4.25 and 3.00.
            #expect(
                compose(request(now: 4, later: 3.25))
                    == .refused(.extendedBolus(.splitChanged(.init(nowUnits: 4.25, laterUnits: 3, duration: 7200)))))
        }
    }

    @Test func theRulesAreThePhonesOnARemote() {
        mobi {
            // Over 2 hours with Control-IQ not read.
            #expect(
                compose(request(duration: 3 * 3600))
                    == .refused(.extendedBolus(.durationOutOfRange(900...7200))))
            // A share the screen doesn't offer.
            #expect(compose(request(nowPercent: 55)) == .refused(.extendedBolus(.nowShareNotAllowed)))
        }
    }

    /// A correction only has no food to spread: the correction always goes now.
    @Test func aCorrectionOnlyIsNeverExtended() {
        mobi {
            #expect(
                compose(request(nowPercent: 0, now: 0, later: 1.25, amount: F.carbs(0, estimate: 1.25)))
                    == .refused(.extendedBolus(.tooLittleFood)))
        }
    }

    /// While an extended bolus is being delivered a remote's second extended bolus is refused, as the phone's is;
    /// a bolus all now still composes (the ledger decides whether it may start beside the later part).
    @Test func aSecondExtendedBolusIsRefusedFromARemote() {
        mobi {
            var context = F.context()
            context.extendedBolusRunning = true
            #expect(compose(request(), context: context) == .refused(.extendedBolus(.extendedBolusRunning)))
            var now = request()
            now.extended = nil
            guard case .deliver(let dose) = compose(now, context: context) else {
                Issue.record("a bolus all now not delivered: \(compose(now, context: context))")
                return
            }
            #expect(dose.request.shape == .now(units: 7.25))
        }
    }

    /// A watch app that doesn't say it handles a pump with no screen is refused one, with the phone-only words;
    /// a t:slim, with its own screen, takes it as before.
    @Test func aWatchThatDoesntHandleANoScreenPumpIsRefusedOne() {
        mobi {
            let old = F.remote(.units(2), id: "old-watch", handlesNoScreenPump: false)
            #expect(compose(old) == .refused(.unavailable(.accessDenied(.remoteBolusNotOffered))))
            guard case .deliver = compose(F.remote(.units(2), id: "new-watch")) else {
                Issue.record("a watch that handles it was refused")
                return
            }
        }
        guard case .deliver = compose(F.remote(.units(2), id: "old-watch", handlesNoScreenPump: false)) else {
            Issue.record("a t:slim refused an older watch")
            return
        }
    }

    /// An extended bolus may still be running while in flight, and while unknown within its own times (30
    /// minutes plus its duration from when it turned unknown); one confirmed, or past its times, isn't. A bolus all
    /// now never counts: only an extended bolus lets two run.
    @Test func anExtendedBolusMayBeRunningWhileUnknownWithinItsTimes() {
        let start = F.now
        func ledger(extended: Bool, confirm: Bool = false) -> RemoteBolusLedger {
            var ledger = RemoteBolusLedger()
            let request = DoseRequest(
                id: "e", origin: .remote(peerId: "garmin", sentAt: start),
                shape: extended ? .extended(nowUnits: 1, laterUnits: 1, duration: 3600) : .now(units: 1),
                carbsGrams: nil, bgMgdl: nil)
            _ = ledger.begin(request, usedIncludedStaleBG: false, now: start)
            _ = ledger.markAccepted(request.ledgerKey, bolusId: 3, pumpKey: "p", pumpClock: nil, now: start)
            _ = ledger.markDelivering(request.ledgerKey, now: start)
            #expect(ledger.extendedMayBeRunning(now: start) == extended)
            _ = ledger.markUnknown(request.ledgerKey, now: start)
            if confirm { _ = ledger.confirmOnPump(request.ledgerKey, now: start) }
            return ledger
        }
        #expect(ledger(extended: true).extendedMayBeRunning(now: start.addingTimeInterval(1800 + 3600)))
        #expect(!ledger(extended: true).extendedMayBeRunning(now: start.addingTimeInterval(1800 + 3600 + 1)))
        #expect(!ledger(extended: true, confirm: true).extendedMayBeRunning(now: start))
        #expect(!ledger(extended: false).extendedMayBeRunning(now: start))
    }

    @Test func aTslimIsNeverSentAnExtendedBolusFromARemote() {
        #expect(compose(request()) == .refused(.extendedBolus(.notOffered)))
    }

    @Test func aWatchWithBolusingOffGetsNoExtendedBolus() {
        mobi {
            var access = F.openAccess
            access.garminBolusEnabled = false
            #expect(
                compose(request(), context: F.context(access: access))
                    == .refused(.unavailable(.accessDenied(.remoteBolusDisabled))))
            #expect(DoseComposer.remoteExtendedOffer(surface: .garmin, pump: F.pump(), access: access) == nil)
        }
    }

    @Test func theRemoteLimitCountsEveryUnitOfAnExtendedBolus() {
        mobi {
            #expect(compose(request(), context: F.context(remoteSizeLimitUnits: 5)) == .refused(.aboveRemoteLimit(5)))
        }
    }

    @Test func aResendIsTheSameRequestOnlyWithTheSameSplit() {
        mobi {
            guard case .deliver(let dose) = compose(request()) else {
                Issue.record("not delivered")
                return
            }
            #expect(request().isSameRequest(as: dose.request))
            #expect(!request(nowPercent: 40, now: 4.85, later: 2.4).isSameRequest(as: dose.request))
            var allNow = request()
            allNow.extended = nil
            #expect(!allNow.isSameRequest(as: dose.request))
            // One all now isn't the same as an extended one under its ID.
            guard case .deliver(let now) = compose(allNow) else {
                Issue.record("all now not delivered")
                return
            }
            #expect(!request().isSameRequest(as: now.request))
            // Units the user dialed, split: the same request by its total, so a resend gets its outcome back.
            let units = request(nowPercent: 50, now: 2, later: 2, amount: .units(4))
            guard case .deliver(let dialed) = compose(units) else {
                Issue.record("units not delivered")
                return
            }
            #expect(units.isSameRequest(as: dialed.request))
            #expect(!request(nowPercent: 50, now: 2, later: 2, amount: .units(5)).isSameRequest(as: dialed.request))
            // A split whose parts don't sum exactly in floating point still matches its total.
            let uneven = DoseRequest(
                id: "watch-ext", origin: .remote(peerId: "garmin", sentAt: Date()),
                shape: .extended(nowUnits: 0.1, laterUnits: 0.2, duration: 7200), carbsGrams: nil, bgMgdl: 180)
            #expect(0.1 + 0.2 != 0.3)
            #expect(request(nowPercent: 30, now: 0.1, later: 0.2, amount: .units(0.3)).isSameRequest(as: uneven))
        }
    }

    @Test func theStatusOffersTheLongestDurationControlIQAllows() throws {
        try mobi {
            var pump = F.pump()
            let unread = try #require(
                DoseComposer.remoteExtendedOffer(surface: .garmin, pump: pump, access: F.openAccess))
            #expect(unread.longest == 7200 && unread.step == 0.05)
            pump.controlIQ = F.observed(ControlIQStatus(isEnabled: false, activity: .normal), age: 2)
            #expect(
                DoseComposer.remoteExtendedOffer(surface: .garmin, pump: pump, access: F.openAccess)?.longest == 28_800)
            // Not while one is being delivered: the composer refuses a second.
            #expect(
                DoseComposer.remoteExtendedOffer(
                    surface: .garmin, pump: pump, access: F.openAccess, extendedBolusRunning: true) == nil)
            // Never to the phone's own surface, which offers it in its review.
            #expect(DoseComposer.remoteExtendedOffer(surface: .phoneUI, pump: pump, access: F.openAccess) == nil)
        }
        // Never for a t:slim.
        #expect(DoseComposer.remoteExtendedOffer(surface: .garmin, pump: F.pump(), access: F.openAccess) == nil)
    }
}
