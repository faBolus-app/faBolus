@testable import Alerts
import Foundation
import PumpSession
import RemoteProtocol
import Testing
import WatchLink
import faBolusCore

@testable import RemoteHost

@MainActor
@Suite struct RemoteHostBolusTests {
    @Test func aBolusIsAcknowledgedThenDelivered() async {
        let rig = HostRig()
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(rig.transport.outcomes.map(\.outcome) == [.received, .delivering])
        #expect(rig.transport.outcomes.last?.requestedMilliunits == 2000)
        #expect(await rig.services.delivered.count == 1)
        let request = await rig.services.composed.first
        #expect(request?.amount == .units(2))
        #expect(request?.surface == .garmin)
        #expect(request?.peerId == "garmin")
    }

    /// Tia mode reaches the composer with the watch's request, so the phone refuses an even amount whatever
    /// the watch dialed; off, nothing is passed.
    @Test func tiaModeGoesToTheComposer() async {
        var settings = HostRig.settings()
        settings.preferences.oddCarbs = OddCarbs(rounding: .up)
        let rig = HostRig(settings: settings)
        await rig.services.set(decision: .refused(.carbsNotOdd))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(await rig.services.composedOddCarbs == [OddCarbs(rounding: .up)])

        let off = HostRig()
        await off.services.set(decision: .refused(.carbsNotOdd))
        await off.start()
        await off.receive(bolus("b1"))
        #expect(await off.services.composedOddCarbs == [nil])
    }

    /// A resend while the first is still being worked on is answered, not composed again.
    @Test func aDuplicateInFlightIsAnsweredNotDeliveredTwice() async {
        let rig = HostRig()
        let compose = Gate()
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        #expect(await rig.services.composed.count == 1)
        compose.open()
        await rig.settle()
        #expect(await rig.services.composed.count == 1)
        #expect(await rig.services.delivered.count == 1)
    }

    /// Refused before the ledger: the watch is told why and the refusal is announced; a resend gets the
    /// same answer without a second attempt.
    @Test func aRefusalIsAnsweredOnceAndRepeatedOnResend() async {
        let rig = HostRig()
        await rig.services.set(decision: .refused(.unavailable(.accessDenied(.remotesReadOnly))))
        await rig.start()
        await rig.receive(bolus("b2"))
        #expect(rig.transport.outcomes.map(\.outcome) == [.received, .failed])
        #expect(rig.transport.outcomes.last?.message == AccessPolicy.DenialReason.remotesReadOnly.userMessage)
        #expect(await rig.services.refusals == ["b2"])
        await rig.receive(bolus("b2"))
        #expect(await rig.services.composed.count == 1)
        #expect(rig.transport.outcomes.last?.outcome == .failed)
        // And a poll naming it gets it again.
        await rig.receive(
            .poll(
                .init(
                    configRevision: nil, awaitingRequestId: "b2", wantsHistory: false, freshGlucose: false,
                    appVersion: "t")))
        #expect(rig.transport.outcomes.filter { $0.outcome == .failed }.count == 3)
    }

    /// A dose to confirm: the watch is told what, it isn't announced on the phone as a refusal, and a resend
    /// or a poll gets the same list. The request the user sends from it carries what they confirmed.
    @Test func aDoseToConfirmNamesWhatAndTheNewRequestCarriesIt() async {
        let rig = HostRig()
        let needed: [DoseConfirmation] = [
            .tooManyBoluses(.init(hourlyLimit: true, insulinOnBoard: false)),
            .lowInsulin(doseUnits: 2, remainingUnits: 1)
        ]
        await rig.services.set(decision: .refused(.needsConfirmation(needed, units: 2)))
        await rig.start()
        await rig.receive(bolus("c1"))
        let answer = rig.transport.outcomes.last
        #expect(answer?.outcome == .failed)
        #expect(answer?.confirm == [.tooManyBoluses, .lowInsulin])
        #expect(answer?.message == DoseRefusal.needsConfirmation(needed, units: 2).userMessage)
        #expect(await rig.services.refusals.isEmpty)
        await rig.receive(bolus("c1"))
        #expect(await rig.services.composed.count == 1)
        #expect(rig.transport.outcomes.last?.confirm == [.tooManyBoluses, .lowInsulin])
        await rig.receive(
            .poll(
                .init(
                    configRevision: nil, awaitingRequestId: "c1", wantsHistory: false, freshGlucose: false,
                    appVersion: "t")))
        #expect(rig.transport.outcomes.last?.confirm == [.tooManyBoluses, .lowInsulin])

        await rig.services.set(
            decision: .deliver(composed("c2")),
            delivery: .started(.init(peerId: "garmin", requestId: "c2"), .delivering))
        await rig.receive(
            .bolus(
                BolusRequestPayload(
                    requestId: "c2", sentAt: GoldenFixtures.now - 5, amount: .units(milliunits: 2000),
                    glucoseMgdl: nil, includeStaleGlucose: false, confirmed: [.lowInsulin, .tooManyBoluses])))
        #expect(await rig.services.composed.last?.confirmed == [.tooManyBoluses, .lowInsulin])
        #expect(rig.transport.outcomes.last?.outcome == .delivering)
    }

    @Test func aDeliveryThatCantStartIsAFailure() async {
        let rig = HostRig()
        await rig.services.set(
            decision: .deliver(composed("b3")), delivery: .notStarted(.blocked(.unknownOutcome(since: HostRig.now))))
        await rig.start()
        await rig.receive(bolus("b3"))
        #expect(rig.transport.outcomes.last?.outcome == .failed)
        #expect(await rig.services.refusals == ["b3"])
    }

    /// The ledger holds the request already: its outcome, never a second delivery.
    @Test func aRecordedRequestGetsItsOutcome() async {
        let rig = HostRig()
        await rig.services.set(entry: entry("b4", delivered: 2))
        await rig.services.set(decision: .alreadyRecorded(.delivered(units: 2)))
        await rig.start()
        await rig.receive(bolus("b4"))
        #expect(rig.transport.outcomes.last?.outcome == .delivered)
        #expect(rig.transport.outcomes.last?.deliveredMilliunits == 2000)
        #expect(await rig.services.delivered.isEmpty)
    }

    /// The session's later moves for this remote's request reach the watch; another peer's don't.
    @Test func sessionOutcomesForThisRemoteAreSent() async {
        let rig = HostRig()
        await rig.services.set(entry: entry("b5", delivered: 1.5))
        await rig.start()
        await rig.host.pumpEvent(.bolusOutcome(.init(peerId: "garmin", requestId: "b5"), .delivered(units: 1.5)))
        await rig.host.pumpEvent(.bolusOutcome(.init(peerId: "phone", requestId: "p1"), .delivered(units: 3)))
        await rig.settle()
        #expect(rig.transport.outcomes.map(\.requestId) == ["b5"])
        #expect(rig.transport.outcomes.first?.deliveredMilliunits == 1500)
        #expect(rig.transport.outcomes.first?.requestedMilliunits == 2000)
    }

    /// After a relaunch the phone holds nothing in memory; the watch's poll names the request and the
    /// ledger answers.
    @Test func aPollNamingARequestGetsItsOutcomeFromTheLedger() async {
        let rig = HostRig()
        await rig.services.set(entry: entry("b6", delivered: 2))
        await rig.start()
        await rig.receive(fixture: "poll")
        await rig.receive(
            .poll(
                .init(
                    configRevision: nil, awaitingRequestId: "b6", wantsHistory: false, freshGlucose: false,
                    appVersion: "t")))
        #expect(rig.transport.outcomes.map(\.requestId) == ["b6"])
        #expect(rig.transport.outcomes.first?.outcome == .delivered)
    }

    /// A request the phone has never seen isn't called failed: the message carrying it may still arrive.
    @Test func aPollNamingAnUnknownRequestGetsNoOutcome() async {
        let rig = HostRig()
        await rig.start()
        await rig.receive(
            .poll(
                .init(
                    configRevision: nil, awaitingRequestId: "never", wantsHistory: false, freshGlucose: false,
                    appVersion: "t")))
        #expect(rig.transport.outcomes.isEmpty)
    }

    @Test func anUnreadableBolusIsAnsweredAsNotDelivered() async {
        let rig = HostRig()
        await rig.start()
        rig.transport.handler?(
            .received(
                .object([
                    "version": .int(2), "kind": .string("bolus"),
                    "payload": .object(["requestId": .string("bad"), "mode": .string("units"), "mU": .double(2.5)])
                ])))
        await rig.settle()
        #expect(rig.transport.outcomes.map(\.outcome) == [.failed])
        #expect(await rig.services.composed.isEmpty)
    }

    /// The old watch app's bolus request is answered in its own form and never reaches the composer.
    @Test func aVersionOneBolusNeverReachesTheComposer() async {
        let rig = HostRig()
        await rig.start()
        await rig.receive(fixture: "v1-bolusRequest-from-watch")
        #expect(await rig.services.composed.isEmpty)
        let reply = GoldenFixtures.fixtures.first { $0.name == "v1-reply-to-bolusRequest" }!.wire
        #expect(rig.transport.sent.contains(reply))
    }

    /// Cancel is never gated: read-only and bolusing off don't stop it.
    @Test func cancelIsNeverGated() async {
        let rig = HostRig(settings: HostRig.settings(readOnly: true, enabled: false))
        await rig.start()
        await rig.receive(fixture: "cancel")
        #expect(await rig.services.cancels == 1)
    }

    /// A cancel that arrives while one is with the session isn't dropped: the session is asked again once
    /// the first returns, since that one may have found nothing to stop before a delivery started.
    @Test func aCancelDuringACancelRunsAgain() async {
        let rig = HostRig()
        let first = Gate()
        await rig.services.set(cancelGate: first)
        await rig.start()
        await rig.receive(fixture: "cancel")
        // A second press: its own request ID.
        await rig.receive(.cancel(CancelPayload(requestId: "cancel-2", bolusRequestId: nil)))
        #expect(await rig.services.cancels == 1, "the first is still with the session")
        first.open()
        await rig.settle()
        #expect(await rig.services.cancels == 2)
    }

    /// A second copy of the same cancel, during it or after, is the link's repeat, not a press: it's dropped, so
    /// with two boluses running it never stops the one the first left running. The old app sent the same ID on
    /// every press, so each of its cancels is acted on.
    @Test func aRepeatedCopyOfACancelIsDropped() async {
        let rig = HostRig()
        let first = Gate()
        await rig.services.set(cancelGate: first)
        await rig.start()
        await rig.receive(fixture: "cancel")
        await rig.receive(fixture: "cancel")
        first.open()
        await rig.settle()
        await rig.receive(fixture: "cancel")
        #expect(await rig.services.cancels == 1)

        let legacy = HostRig()
        await legacy.start()
        let press = WireValue.object([
            "version": .int(1), "kind": .string("cancelBolus"), "requestId": .string("old-bolus-1")
        ])
        for _ in 0..<2 {
            legacy.transport.handler?(.received(press))
            await legacy.settle()
        }
        #expect(await legacy.services.cancels == 2)
    }

    /// A request refused before the ledger is recorded there, so after a relaunch, with a ledger read back
    /// from its file, its resend gets the same refusal and nothing is composed. However many other requests
    /// were refused in between.
    @Test(arguments: [0, 20])
    func aRefusalSurvivesARelaunch(othersBetween: Int) async throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("host-ledger-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        func bolus(_ id: String) -> BolusRequestPayload {
            BolusRequestPayload(
                requestId: id, sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
                includeStaleGlucose: false)
        }
        let first = HostRig(services: FakeServices(ledgerStore: RemoteBolusLedgerStore(url: url)))
        await first.services.set(decision: .refused(.unavailable(.pumpNotLinked)))
        await first.start()
        await first.receive(.bolus(bolus("x")))
        for i in 0..<othersBetween { await first.receive(.bolus(bolus("other-\(i)"))) }
        let told = try #require(first.transport.outcomes.last { $0.requestId == "x" })
        #expect(told.outcome == .failed)

        let relaunched = HostRig(services: FakeServices(ledgerStore: RemoteBolusLedgerStore(url: url)))
        await relaunched.start()
        await relaunched.receive(.bolus(bolus("x")))
        #expect(await relaunched.services.composed.isEmpty)
        let again = try #require(relaunched.transport.outcomes.last { $0.requestId == "x" })
        #expect(again.outcome == .failed)
        #expect(again.message == told.message)
        // Not announced a second time.
        #expect(await relaunched.services.refusals.isEmpty)
    }

    /// One request's refusal doesn't stop the next one being composed. (That the ledger doesn't block on a
    /// refusal is DurableBolusLedgerTests'.)
    @Test func aRefusalDoesntStopTheNextRequest() async {
        let rig = HostRig()
        await rig.services.set(decision: .refused(.unavailable(.pumpNotLinked)))
        await rig.start()
        await rig.receive(
            .bolus(
                BolusRequestPayload(
                    requestId: "a", sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
                    includeStaleGlucose: false)))
        await rig.receive(
            .bolus(
                BolusRequestPayload(
                    requestId: "b", sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
                    includeStaleGlucose: false)))
        #expect(await rig.services.composed.map(\.id) == ["a", "b"])
    }

    /// A cancel naming a request the phone hasn't seen is recorded in the ledger, so a copy that arrives
    /// after a relaunch is refused and nothing is composed. One the ledger has an entry for is answered from
    /// the entry, never as cancelled: its delivery may have gone in.
    @Test func aCancelNamingALateRequestSurvivesARelaunchButNotADelivery() async throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("host-ledger-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let late = BolusRequestPayload(
            requestId: "late-1", sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
            includeStaleGlucose: false)
        let first = HostRig(services: FakeServices(ledgerStore: RemoteBolusLedgerStore(url: url)))
        await first.start()
        await first.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "late-1")))
        let relaunched = HostRig(services: FakeServices(ledgerStore: RemoteBolusLedgerStore(url: url)))
        await relaunched.start()
        await relaunched.receive(.bolus(late))
        #expect(await relaunched.services.composed.isEmpty)
        #expect(relaunched.transport.outcomes.last { $0.requestId == "late-1" }?.message == RemoteHost.cancelledMessage)

        // A request already delivered, then named by a cancel: its resend gets its own outcome.
        let rig = HostRig()
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(
            id: "done-1", origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: 2))
        _ = ledger.begin(request, now: HostRig.now)
        _ = ledger.markAccepted(request.ledgerKey, bolusId: 7, now: HostRig.now)
        _ = ledger.markDelivered(request.ledgerKey, units: 2, now: HostRig.now)
        await rig.services.set(entry: try #require(ledger.entry(request.ledgerKey)))
        await rig.services.set(decision: .alreadyRecorded(.delivered(units: 2)))
        await rig.start()
        await rig.receive(.cancel(CancelPayload(requestId: "c-2", bolusRequestId: "done-1")))
        await rig.receive(
            .bolus(
                BolusRequestPayload(
                    requestId: "done-1", sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
                    includeStaleGlucose: false)))
        #expect(rig.transport.outcomes.last { $0.requestId == "done-1" }?.outcome == .delivered)
    }

    /// A cancel the session couldn't confirm is tried again, a bounded number of times.
    @Test func anUnconfirmedCancelIsTriedAgain() async {
        let rig = HostRig()
        await rig.services.set(cancelResults: [.notConnected, .unconfirmed, .cancelled])
        await rig.start()
        await rig.host.setCancelRetryDelay(.milliseconds(10))
        await rig.receive(fixture: "cancel")
        await rig.wait { await rig.services.cancels >= 3 }
        // Longer than a retry waits, for one more to show.
        try? await Task.sleep(for: .milliseconds(100))
        await rig.settle()
        #expect(await rig.services.cancels == 3)
        // It stops trying after its retries.
        let stuck = HostRig()
        await stuck.services.set(cancelResults: Array(repeating: .notConnected, count: 10))
        await stuck.start()
        await stuck.host.setCancelRetryDelay(.milliseconds(10))
        await stuck.receive(fixture: "cancel")
        await stuck.wait { await stuck.services.cancels >= 4 }
        // Longer than a retry waits, for one more to show.
        try? await Task.sleep(for: .milliseconds(100))
        await stuck.settle()
        #expect(await stuck.services.cancels == 4)
    }

    /// A retry goes only to the bolus the first try named, so with two running (a bolus all now during an
    /// extended bolus's later part) it never stops the other once the first has ended.
    @Test func cancelRetriesKeepTheFirstTrysBolus() async {
        let rig = HostRig()
        await rig.services.set(cancelResults: [.unconfirmed, .unconfirmed, .noBolus])
        await rig.services.set(cancelNames: 10)
        await rig.start()
        await rig.host.setCancelRetryDelay(.milliseconds(10))
        await rig.receive(fixture: "cancel")
        await rig.wait { await rig.services.cancelTargets.count >= 3 }
        await rig.settle()
        #expect(await rig.services.cancelTargets == [nil, 10, 10])
    }

    /// A press made while a pass is with the session joins it and keeps its bolus, whatever the first's answer:
    /// a repeat or an impatient second press never stops the other of two running. One after the pass is its own.
    @Test func aPressDuringAPassKeepsItsBolus() async {
        let rig = HostRig()
        let first = Gate()
        await rig.services.set(cancelGate: first)
        await rig.services.set(cancelResults: [.cancelled, .noBolus, .cancelled])
        await rig.services.set(cancelNames: 10)
        await rig.start()
        await rig.receive(fixture: "cancel")
        await rig.receive(.cancel(CancelPayload(requestId: "cancel-2", bolusRequestId: nil)))
        #expect(await rig.services.cancelTargets == [nil], "the first is still with the session")
        first.open()
        await rig.settle()
        #expect(await rig.services.cancelTargets == [nil, 10])
        await rig.receive(.cancel(CancelPayload(requestId: "cancel-3", bolusRequestId: nil)))
        #expect(await rig.services.cancelTargets == [nil, 10, nil])
    }

    /// The cancels acted on are kept across a relaunch: a copy of one the link delivers after it is dropped.
    @Test func aCancelsCopyAfterARelaunchIsDropped() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancels-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileHandledCancelStore(url: url)
        let first = HostRig(handledCancels: store)
        await first.start()
        await first.receive(fixture: "cancel")
        #expect(await first.services.cancels == 1)
        let relaunched = HostRig(handledCancels: store)
        await relaunched.start()
        await relaunched.receive(fixture: "cancel")
        #expect(await relaunched.services.cancels == 0)
    }

    /// A cancel that names a request the phone hasn't seen yet refuses it when it arrives, so a copy the
    /// watch was still resending isn't delivered after the user cancelled it.
    @Test func aRequestCancelledBeforeItArrivesIsRefused() async {
        let rig = HostRig()
        await rig.services.set(decision: .refused(.noDoseSpecified))
        await rig.start()
        let bolus = BolusRequestPayload(
            requestId: "late-1", sentAt: GoldenFixtures.now, amount: .units(milliunits: 2000), glucoseMgdl: nil,
            includeStaleGlucose: false)
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "late-1")))
        await rig.receive(.bolus(bolus))
        #expect(await rig.services.composed.isEmpty)
        let outcomes = rig.transport.outcomes.filter { $0.requestId == "late-1" }
        #expect(outcomes.last?.outcome == .failed)
        #expect(outcomes.last?.message == RemoteHost.cancelledMessage)
    }

    @Test func v2RequestsMapExactly() {
        let carbs = BolusRequestPayload(
            requestId: "c", sentAt: GoldenFixtures.now, amount: .calculator(carbsGrams: 45, estimateMilliunits: 6050),
            glucoseMgdl: 142, includeStaleGlucose: true)
        let r = RemoteDoseRequest(v2: carbs, peerId: "garmin", surface: .garmin)
        #expect(r.amount == .calculator(carbsGrams: 45, estimateUnits: 6.05))
        #expect(r.glucoseMgdl == 142)
        #expect(r.includeStaleGlucose)
        #expect(r.sentAt == Date(timeIntervalSince1970: TimeInterval(GoldenFixtures.now)))

        let insulin = BolusRequestPayload(
            requestId: "i", sentAt: GoldenFixtures.now,
            amount: .insulinCalculator(foodMilliunits: 3000, estimateMilliunits: 3800), glucoseMgdl: 142,
            includeStaleGlucose: false)
        #expect(
            RemoteDoseRequest(v2: insulin, peerId: "garmin", surface: .garmin).amount
                == .calculator(food: .insulin(units: 3), estimateUnits: 3.8))
    }
}

@MainActor
@Suite struct RemoteHostDismissTests {
    static let pumpAlert = PumpAlert(id: 2, kind: .alert, title: "Low insulin", remoteClear: .available)
    static func active(_ id: String, pump: PumpAlert?) -> ActiveAlert {
        ActiveAlert(
            AlertRequest(
                identifier: id, category: .pumpAlert, severity: .warning, level: .active, title: "Low insulin",
                body: "", pumpAlert: pump))
    }

    @Test func aPumpAlertIsDismissedOnceAndTheResultKept() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await rig.receive(fixture: "dismiss")
        await rig.receive(fixture: "dismiss")
        #expect(await rig.services.dismissed.count == 1)
        #expect(rig.transport.dismissResults.map(\.result) == [.cleared, .cleared])
    }

    @Test func anUnknownAlertIsNotFound() async {
        let rig = HostRig()
        await rig.start()
        await rig.receive(fixture: "dismiss")
        #expect(rig.transport.dismissResults.map(\.result) == [.notFound])
        #expect(await rig.services.dismissed.isEmpty)
    }

    /// An app alert has nothing on the pump to clear; a malfunction can't be cleared remotely.
    @Test func whatThePumpCantClearIsUnsupported() async {
        let rig = HostRig()
        await rig.start()
        let malfunction = PumpAlert(id: 4, kind: .alarm, title: "Malfunction", isDismissable: false, malfunctionCode: 4)
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: nil), Self.active("m", pump: malfunction)])
        await rig.receive(fixture: "dismiss")
        await rig.receive(.dismiss(.init(requestId: "d2", alertId: "m")))
        #expect(rig.transport.dismissResults.map(\.result) == [.unsupported, .unsupported])
        #expect(await rig.services.dismissed.isEmpty)
    }

    /// An alert the phone may still try clearing isn't offered to the watch, and a dismiss that arrives
    /// anyway sends nothing: the watch is told to clear it on the pump. A pump that answers "cleared" but
    /// leaves the alert is the same answer.
    @Test func theWatchClearsOnlyWhatCanBeClearedRemotely() async {
        let rig = HostRig()
        await rig.start()
        let tryable = PumpAlert(id: 2, kind: .alert, title: "Low insulin", remoteClear: .tryable)
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: tryable)])
        await rig.settle()
        #expect(rig.transport.statuses.last?.alerts.map(\.dismissable) == [false])
        await rig.receive(fixture: "dismiss")
        #expect(rig.transport.dismissResults.map(\.result) == [.unsupported])
        #expect(await rig.services.dismissed.isEmpty)

        let seen = HostRig()
        await seen.services.set(dismissOutcome: .notCleared)
        await seen.start()
        await seen.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await seen.settle()
        #expect(seen.transport.statuses.last?.alerts.map(\.dismissable) == [true])
        await seen.receive(fixture: "dismiss")
        #expect(seen.transport.dismissResults.map(\.result) == [.unsupported])
    }

    /// The file keeps what the host saved; a missing or damaged file, or a result it doesn't know, reads as
    /// nothing rather than a wrong answer.
    @Test func theResultsFileReadsBackWhatWasSaved() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dismiss-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileDismissResultStore(url: url)
        #expect(store.load().isEmpty)
        let saved = [
            DismissResultPayload(requestId: "d1", alertId: "a", result: .cleared),
            DismissResultPayload(requestId: "d2", alertId: "b", result: .refused)
        ]
        try store.save(saved)
        #expect(store.load() == saved)
        try Data(#"[{"requestId":"d3","alertId":"c","result":"someday"},"#.utf8).write(to: url)
        #expect(store.load().isEmpty)
        try Data(#"[{"requestId":"d3","alertId":"c","result":"someday"}]"#.utf8).write(to: url)
        #expect(store.load().isEmpty)
    }

    /// A launch takes the newest results the file holds, at most as many as the host keeps.
    @Test func aLaunchKeepsTheNewestResults() async {
        let saved = (0..<20).map { DismissResultPayload(requestId: "d\($0)", alertId: "a", result: .cleared) }
        let store = MemoryDismissStore(saved)
        let rig = HostRig(dismissResults: store)
        await rig.start()
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await rig.receive(.dismiss(.init(requestId: "d19", alertId: "a")))
        await rig.receive(.dismiss(.init(requestId: "d0", alertId: "pump.alert.2")))
        #expect(rig.transport.dismissResults.map(\.requestId) == ["d19", "d0"])
        // The newest was answered from the file; the oldest, dropped, was judged again.
        #expect(await rig.services.dismissed.count == 1)
        #expect(store.results.count == RemoteHost.maxDismissResults)
    }

    /// A result is saved before the watch is told, so a relaunch right after the answer still has it.
    @Test func aResultIsSavedBeforeItIsSent() async {
        let log = OrderLog()
        let rig = HostRig(dismissResults: MemoryDismissStore([], log: log))
        rig.transport.log = log
        await rig.start()
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await rig.receive(.dismiss(.init(requestId: "d1", alertId: "pump.alert.2")))
        #expect(log.entries == ["saved d1", "sent d1"])
    }

    /// A result that can't be saved is still the truth, and the watch is told: losing it costs only a
    /// late copy being judged again, as before results were kept.
    @Test func aResultThatCantBeSavedIsStillSent() async {
        let store = MemoryDismissStore([])
        store.failSaves = true
        let rig = HostRig(dismissResults: store)
        await rig.start()
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await rig.receive(fixture: "dismiss")
        #expect(rig.transport.dismissResults.map(\.result) == [.cleared])
    }

    /// An unconfirmed dismiss may be tried again.
    @Test func anUnconfirmedDismissIsRetried() async {
        let rig = HostRig()
        await rig.services.set(dismissOutcome: .unconfirmed)
        await rig.start()
        await rig.host.alertsChanged([Self.active("pump.alert.2", pump: Self.pumpAlert)])
        await rig.receive(fixture: "dismiss")
        await rig.receive(fixture: "dismiss")
        #expect(await rig.services.dismissed.count == 2)
    }
}

@MainActor
@Suite struct RemoteHostStatusTests {
    @Test func startingSendsTheConfigAndAStatus() async {
        let rig = HostRig()
        await rig.start()
        #expect(rig.transport.configs.count == 1)
        #expect(rig.transport.statuses.last?.configRevision == rig.transport.configs.first?.revision)
    }

    /// A change to the phone's freshness windows changes the watch's, through the config.
    @Test func aFreshnessChangeResendsTheConfig() async {
        let rig = HostRig()
        await rig.start()
        var settings = HostRig.settings()
        settings.freshness = FreshnessThresholds(glucoseStaleAfter: 12 * 60)
        await rig.host.settingsChanged(settings)
        await rig.settle()
        #expect(rig.transport.configs.count == 2)
        #expect(rig.transport.configs.last?.glucoseStaleMinutes == 12)
    }

    @Test func aSettingsChangeSendsTheNewConfigOnce() async {
        let rig = HostRig()
        await rig.start()
        var settings = HostRig.settings()
        settings.preferences.complicationLabels = true
        await rig.host.settingsChanged(settings)
        await rig.host.settingsChanged(settings)
        await rig.settle()
        #expect(rig.transport.configs.count == 2)
        #expect(rig.transport.configs.last?.complicationLabels == true)
        #expect(rig.transport.statuses.last?.configRevision == rig.transport.configs.last?.revision)
    }

    /// Turning remotes read-only reaches the watch's status at once, not only its config.
    @Test func readOnlyBlocksBolusingInTheStatus() async {
        let rig = HostRig()
        var state = PumpState()
        state.link = .connected
        state.model = .tslimX2
        await rig.services.set(state: state)
        await rig.start()
        #expect(rig.transport.statuses.last?.bolusBlock == nil)
        await rig.host.settingsChanged(HostRig.settings(readOnly: true))
        await rig.settle()
        #expect(rig.transport.statuses.last?.bolusBlock == .readOnly)
    }

    /// An outcome the phone couldn't save locks delivery on the watch; once it's saved, the watch is told.
    @Test func aSavedOutcomeUnlocksTheWatch() async {
        let rig = HostRig()
        var state = PumpState()
        state.link = .connected
        state.model = .tslimX2
        await rig.services.set(state: state)
        await rig.services.set(block: .outcomeNotSaved)
        await rig.start()
        #expect(rig.transport.statuses.last?.bolusBlock == .deliveryLocked)
        await rig.services.set(block: nil)
        await rig.host.pumpEvent(.bolusOutcomesSaved)
        await rig.settle()
        #expect(rig.transport.statuses.last?.bolusBlock == nil)
    }

    @Test func historyIsSentWhenAsked() async {
        let rig = HostRig()
        await rig.services.set(
            history: (0..<200).map {
                faBolusCore.GlucoseReading(date: HostRig.now.addingTimeInterval(TimeInterval(-300 * $0)), mgdl: 120)
            })
        await rig.start()
        await rig.receive(fixture: "poll")
        let history = rig.transport.messages.compactMap { m -> HistoryPayload? in
            if case .history(let h) = m { return h } else { return nil }
        }
        #expect(history.count == 1)
        #expect(history.first?.points.count == WireLimits.maxHistoryPoints)
        #expect(history.first?.points.last?.at == GoldenFixtures.now)
    }

    /// A watch that holds the chart up to a time gets only what came after, and all of it when that wouldn't fit.
    @Test func onlyWhatTheWatchMissedIsSent() async {
        func answer(after seconds: Int) async -> HistoryPayload? {
            let rig = HostRig()
            await rig.services.set(
                history: (0..<200).map {
                    faBolusCore.GlucoseReading(
                        date: HostRig.now.addingTimeInterval(TimeInterval(-300 * $0)), mgdl: 120)
                })
            await rig.start()
            await rig.receive(
                .poll(
                    PollPayload(
                        configRevision: nil, awaitingRequestId: nil, wantsHistory: true, freshGlucose: false,
                        appVersion: "0.4.0", historyAfter: GoldenFixtures.now - seconds)))
            return rig.transport.messages.compactMap { if case .history(let h) = $0 { h } else { nil } }.last
        }
        let missed = await answer(after: 900)
        #expect(missed?.after == GoldenFixtures.now - 900)
        #expect(missed?.points.map(\.at) == [600, 300, 0].map { GoldenFixtures.now - $0 })
        let none = await answer(after: 0)
        #expect(none?.after == GoldenFixtures.now && none?.points.isEmpty == true, "an answer, though empty")
        for whole in [await answer(after: 180 * 300), await answer(after: -600)] {
            #expect(whole?.after == nil)
            #expect(whole?.points.count == WireLimits.maxHistoryPoints)
        }
    }
}

/// The review's findings, each pinned.
@MainActor
@Suite struct RemoteHostReviewTests {
    /// A cancel while the bolus is still being composed has no session bolus to stop; the host stops it
    /// before the hand-off, and doesn't announce it as a refusal.
    @Test func aCancelDuringComposeStopsTheBolus() async {
        let rig = HostRig()
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(fixture: "cancel")
        compose.open()
        await rig.settle()
        #expect(await rig.services.delivered.isEmpty)
        #expect(await rig.services.cancels == 1)
        #expect(rig.transport.outcomes.last?.outcome == .failed)
        #expect(rig.transport.outcomes.last?.message == RemoteHost.cancelledMessage)
        #expect(await rig.services.refusals.isEmpty)
    }

    /// Beside an extended bolus, a cancel for a bolus still being composed asks the pump nothing: one naming no
    /// bolus would stop the later part the new bolus was going beside. A press naming none after that is a
    /// cancel of its own, and goes to the pump.
    @Test func besideAnExtendedBolusACancelDuringComposeAsksThePumpNothing() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "b1")))
        compose.open()
        await rig.settle()
        #expect(rig.transport.outcomes.last?.outcome == .failed)
        #expect(await rig.services.delivered.isEmpty)
        #expect(await rig.services.cancels == 0)
        await rig.receive(.cancel(CancelPayload(requestId: "c-2", bolusRequestId: nil)))
        #expect(await rig.services.cancelTargets == [nil])
    }

    /// Beside an extended bolus, a cancel naming a request that hasn't reached the phone (lost, or late) refuses
    /// it when it comes and asks the pump nothing: the later part runs on.
    @Test func besideAnExtendedBolusACancelForARequestNotArrivedAsksThePumpNothing() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        await rig.start()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "z-1")))
        #expect(await rig.services.cancels == 0)
        await rig.receive(bolus("z-1"))
        #expect(rig.transport.outcomes.last { $0.requestId == "z-1" }?.message == RemoteHost.cancelledMessage)
        #expect(await rig.services.delivered.isEmpty)
    }

    /// A cancel naming a bolus being delivered goes to it by its ID, whatever else is being composed meanwhile
    /// (here another request, which is stopped before its hand-off as every dose not yet handed over is).
    @Test func aCancelNamingABolusGoingStopsItByIDWhileAnotherIsComposed() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        await rig.services.set(entry: Self.goingEntry("e-1", bolusId: 12))
        await rig.services.set(decision: .refused(.unavailable(.pumpNotLinked)))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("x-1").wire))
        await rig.settle()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "e-1")))
        #expect(await rig.services.cancelTargets == [12], "while the other is still composed")
        compose.open()
        await rig.settle()
        #expect(await rig.services.cancelTargets == [12])
    }

    /// A cancel naming a request just handed to the session, before its ledger entry is written, goes to the
    /// session at once, aimed at that request: its delivery is stopped before InitiateBolus rather than cancelled
    /// after it, and the cancel's ID is saved only once it has acted.
    @Test(arguments: [true, false]) func aCancelInTheHandOffWindowStopsItsDeliveryAtOnce(beside: Bool) async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancels-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileHandledCancelStore(url: url)
        let rig = HostRig(handledCancels: store)
        if beside { await rig.services.set(extended: Self.later) }
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        let delivery = Gate()
        await rig.services.set(deliverGate: delivery, entry: Self.goingEntry("b1", bolusId: 7))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(await rig.services.delivered.count == 1)
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "b1")))
        // With one bolus at a time it follows the cancel for whatever runs, still within the delivery's start.
        #expect(await rig.services.keyedCancels == ["b1"])
        #expect(await rig.services.stoppedBeforeStart.map(\.requestId) == ["b1"])
        delivery.open()
        await rig.settle()
        #expect(rig.transport.outcomes.last { $0.requestId == "b1" }?.outcome == .failed)
        #expect(!(await rig.services.cancelTargets.contains(7)), "nothing went to the pump for it")
        #expect(store.load() == ["c-1"])
    }

    /// A cancel naming a request that was composing, beside an extended bolus, keeps its ID unsaved until the
    /// compose has said whether the pump has anything of it to stop, and that follow-up has acted: a relaunch in
    /// between takes it again from a redelivered copy. A second press meanwhile is kept and saved the same way.
    @Test func aCancelDuringComposeIsSavedOnlyOnceItsFollowUpHasActed() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancels-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileHandledCancelStore(url: url)
        let rig = HostRig(handledCancels: store)
        await rig.services.set(extended: Self.later)
        await rig.services.set(entry: Self.goingEntry("b1", bolusId: 7))
        await rig.services.set(decision: .alreadyRecorded(.delivering))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        let cancel = Gate()
        await rig.services.set(cancelGate: cancel)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "b1")))
        await rig.receive(.cancel(CancelPayload(requestId: "c-2", bolusRequestId: "b1")))
        #expect(store.load().isEmpty, "the compose hasn't said yet")
        compose.open()
        await rig.settle()
        #expect(await rig.services.cancelTargets == [7])
        #expect(store.load().isEmpty, "its cancel is with the session")
        cancel.open()
        await rig.settle()
        #expect(await rig.services.cancelTargets == [7])
        #expect(store.load().sorted() == ["c-1", "c-2"])
    }

    /// Beside an extended bolus, a cancel for a request still being started stays aimed at that request through
    /// its retries, and once that request has gone (refused, or failed before InitiateBolus) it stops nothing: a
    /// try or retry naming no bolus would find the later part and stop it.
    @Test func aCancelForAStartThatEndedStopsNothing() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        var ledger = RemoteBolusLedger()
        let starting = DoseRequest(
            id: "s-1", origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: 1), carbsGrams: nil,
            bgMgdl: nil)
        _ = ledger.begin(starting, usedIncludedStaleBG: false, now: HostRig.now)
        await rig.services.set(entry: ledger.entry(starting.ledgerKey)!)
        await rig.services.set(keyedResults: [.notConnected])
        let firstTry = Gate()
        await rig.services.set(cancelGate: firstTry)
        await rig.services.set(cancelNames: 9)
        await rig.start()
        await rig.host.setCancelRetryDelay(.milliseconds(10))
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "s-1")))
        #expect(await rig.services.keyedCancels == ["s-1"])
        // The start fails before the retry: its entry no longer runs.
        _ = ledger.markFailed(starting.ledgerKey, reason: "Nothing was sent.", now: HostRig.now)
        await rig.services.set(entry: ledger.entry(starting.ledgerKey)!)
        firstTry.open()
        await rig.wait { await rig.services.keyedCancels.count >= 2 }
        await rig.settle()
        #expect(await rig.services.keyedCancels == ["s-1", "s-1"])
        #expect(await rig.services.cancelTargets.isEmpty, "the later part was never asked for")
    }

    /// While the bolus record can't be read, a cancel naming a request can't be aimed: it stops whatever runs,
    /// never nothing, as the request may be one whose dose is going in.
    @Test func withTheRecordUnreadableANamedCancelStopsWhateverRuns() async {
        let rig = HostRig()
        await rig.services.set(mayRun: true)
        await rig.services.set(block: .ledgerUnreadable)
        await rig.start()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "r-1")))
        #expect(await rig.services.cancelTargets == [nil])
    }

    /// Asks made during a pass run in order once it returns, each aimed at the request it names: one for a
    /// delivery still being started (its entry has no bolus ID) goes to that start only, one for a bolus going
    /// to its bolus by ID. Neither names no bolus.
    @Test func asksDuringAPassRunInOrder() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        var ledger = RemoteBolusLedger()
        let starting = DoseRequest(
            id: "s-1", origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: 1), carbsGrams: nil,
            bgMgdl: nil)
        _ = ledger.begin(starting, usedIncludedStaleBG: false, now: HostRig.now)
        await rig.services.set(entry: ledger.entry(starting.ledgerKey)!)
        await rig.services.set(entry: Self.goingEntry("e-1", bolusId: 12))
        let first = Gate()
        await rig.services.set(cancelGate: first)
        await rig.services.set(cancelNames: 10)
        await rig.start()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: nil)))
        await rig.receive(.cancel(CancelPayload(requestId: "c-2", bolusRequestId: "s-1")))
        await rig.receive(.cancel(CancelPayload(requestId: "c-3", bolusRequestId: "e-1")))
        #expect(await rig.services.cancelTargets == [nil], "the first is still with the session")
        #expect(await rig.services.keyedCancels.isEmpty)
        first.open()
        await rig.settle()
        #expect(await rig.services.keyedCancels == ["s-1", "e-1"])
        #expect(await rig.services.cancelTargets == [nil, 12])
    }

    /// With one bolus at a time (no extended bolus may be running, as on a t:slim) a cancel stops whatever runs,
    /// whatever request it names, as it always has.
    @Test func withOneBolusAtATimeACancelStopsWhateverRuns() async {
        let rig = HostRig()
        await rig.services.set(entry: Self.goingEntry("e-1", bolusId: 7))
        await rig.start()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "e-1")))
        #expect(await rig.services.cancelTargets == [nil])
    }

    /// An extended bolus whose outcome turned unknown (a link drop, a relaunch) may still be running: a cancel
    /// for a request still being composed then asks the pump nothing, as beside one in flight.
    @Test func anUnknownExtendedBolusStillCountsAsRunning() async {
        let rig = HostRig()
        await rig.services.set(mayRun: true)
        await rig.services.set(decision: .refused(.blocked(.unknownOutcome(since: HostRig.now))))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(.cancel(CancelPayload(requestId: "c-1", bolusRequestId: "b1")))
        compose.open()
        await rig.settle()
        #expect(rig.transport.outcomes.last?.outcome == .failed)
        #expect(await rig.services.cancels == 0)
    }

    /// A press made while the session is answering the status refresh after a pass starts a pass of its own; it
    /// isn't lost to the one that just ended.
    @Test func aPressDuringTheRefreshAfterAPassIsntLost() async {
        let rig = HostRig()
        await rig.start()
        let refresh = Gate()
        await rig.services.set(pumpScript: [(gate: refresh, state: PumpState())])
        await rig.receive(fixture: "cancel")
        #expect(await rig.services.cancels == 1)
        #expect(await rig.services.pumpScript.isEmpty, "the refresh is with the session")
        await rig.receive(.cancel(CancelPayload(requestId: "c-2", bolusRequestId: nil)))
        #expect(await rig.services.cancels == 2, "while the refresh is still out")
        refresh.open()
        await rig.settle()
        #expect(await rig.services.cancels == 2)
    }

    /// A cancel's ID is saved only once it has acted: one lost to a relaunch while it was with the session is
    /// taken again from a redelivered copy.
    @Test func aCancelsIDIsSavedOnceItHasActed() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cancels-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileHandledCancelStore(url: url)
        let rig = HostRig(handledCancels: store)
        let cancel = Gate()
        await rig.services.set(cancelGate: cancel)
        await rig.start()
        await rig.receive(fixture: "cancel")
        #expect(await rig.services.cancels == 1)
        #expect(store.load().isEmpty, "still with the session")
        cancel.open()
        await rig.settle()
        #expect(store.load().count == 1)
    }

    static let later: RemoteBolusLedger.Entry = goingEntry("ext-1", bolusId: 9, extended: true)

    static func goingEntry(_ id: String, bolusId: Int, extended: Bool = false) -> RemoteBolusLedger.Entry {
        var ledger = RemoteBolusLedger()
        let request = DoseRequest(
            id: id, origin: .remote(peerId: "garmin", sentAt: HostRig.now),
            shape: extended ? .extended(nowUnits: 1, laterUnits: 1, duration: 7200) : .now(units: 1), carbsGrams: nil,
            bgMgdl: nil)
        _ = ledger.begin(request, usedIncludedStaleBG: false, now: HostRig.now)
        _ = ledger.markAccepted(request.ledgerKey, bolusId: bolusId, pumpKey: "p", pumpClock: nil, now: HostRig.now)
        _ = ledger.markDelivering(request.ledgerKey, now: HostRig.now)
        return ledger.entry(request.ledgerKey)!
    }

    /// A request cancelled while it was composed that turns out to be one the pump already has (here an ID the
    /// ledger holds for a bolus being delivered, as a resend after a relaunch can be) still gets its cancel, sent
    /// to that bolus by its ID: the cancel is never lost for a bolus going in.
    @Test func aCancelDuringComposeOfABolusAlreadyGoingStopsIt() async {
        let rig = HostRig()
        await rig.services.set(extended: Self.later)
        var ledger = RemoteBolusLedger()
        let going = DoseRequest(
            id: "b1", origin: .remote(peerId: "garmin", sentAt: HostRig.now), shape: .now(units: 3), carbsGrams: nil,
            bgMgdl: nil)
        _ = ledger.begin(going, usedIncludedStaleBG: false, now: HostRig.now)
        _ = ledger.markAccepted(going.ledgerKey, bolusId: 7, pumpKey: "p", pumpClock: nil, now: HostRig.now)
        _ = ledger.markDelivering(going.ledgerKey, now: HostRig.now)
        await rig.services.set(entry: ledger.entry(going.ledgerKey)!)
        await rig.services.set(decision: .alreadyRecorded(.delivering))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(fixture: "cancel")
        #expect(await rig.services.cancelTargets.isEmpty, "the compose hasn't said yet")
        compose.open()
        await rig.settle()
        #expect(await rig.services.cancelTargets == [7])
    }

    /// A request cancelled while it was composed and then refused by the composer for its own reason is
    /// answered as cancelled, as a copy after a relaunch would be, and isn't announced as refused.
    @Test func aCancelledRequestTheComposerRefusesIsAnsweredAsCancelled() async {
        let rig = HostRig()
        await rig.services.set(decision: .refused(.unavailable(.pumpNotLinked)))
        let compose = Gate()
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.settle()
        await rig.receive(.cancel(CancelPayload(requestId: "c1", bolusRequestId: "b1")))
        compose.open()
        await rig.settle()
        #expect(rig.transport.outcomes.last { $0.requestId == "b1" }?.outcome == .failed)
        #expect(rig.transport.outcomes.last { $0.requestId == "b1" }?.message == RemoteHost.cancelledMessage)
        #expect(await rig.services.refusals.isEmpty)
        #expect(
            await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1"))?.reason
                == RemoteHost.cancelledMessage)
    }

    /// A damaged copy of a request being worked on doesn't call it failed. The compose is held until the
    /// damaged copy has been taken, which a readable copy after it shows: requests are taken in order.
    @Test func anUnreadableDuplicateOfALiveRequestIsIgnored() async {
        let rig = HostRig()
        let compose = Gate()
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.wait { await rig.services.composed.count == 1 }
        rig.transport.handler?(.received(damagedBolus("b1")))
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.wait { rig.transport.outcomes.filter { $0.outcome == .received }.count == 2 }
        compose.open()
        await rig.wait { rig.transport.outcomes.last?.outcome == .delivering }
        await rig.settle()
        #expect(!rig.transport.outcomes.contains { $0.outcome == .failed })
        #expect(rig.transport.outcomes.last?.outcome == .delivering)
        #expect(await rig.services.composed.count == 1)
        #expect(await rig.services.delivered.count == 1)
    }

    /// A damaged copy that arrives first, then a readable copy while the damaged one is still being looked
    /// up: the readable copy takes the request over and is delivered once, and the damaged copy says
    /// nothing, so the watch is never told "not delivered" for a dose that goes in. Whether the damaged
    /// copy's lookup ends while the readable one is composed or after it was delivered.
    @Test(arguments: [false, true])
    func aReadableCopyTakesOverFromAnUnreadableOneStillLookingUp(lookupEndsAfterDelivery: Bool) async {
        let rig = HostRig()
        let lookup = Gate()
        let compose = Gate()
        await rig.services.set(
            decision: .deliver(composed("b1")),
            delivery: .started(.init(peerId: "garmin", requestId: "b1"), .delivering))
        await rig.services.set(refusalLookupGate: lookup)
        await rig.services.set(composeGate: compose)
        await rig.start()
        rig.transport.handler?(.received(damagedBolus("b1")))
        await rig.wait { await rig.services.refusalLookups == 1 }
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.wait { await rig.services.composed.count == 1 }
        // A third copy, readable, while the second is worked on: a duplicate.
        rig.transport.handler?(.received(bolus("b1").wire))
        await rig.wait { rig.transport.outcomes.filter { $0.outcome == .received }.count == 2 }
        if lookupEndsAfterDelivery {
            compose.open()
            await rig.wait { rig.transport.outcomes.last?.outcome == .delivering }
            lookup.open()
        } else {
            lookup.open()
            await rig.wait { await rig.services.refusalLookupsAnswered == 2 }
            compose.open()
        }
        await rig.wait {
            await rig.services.refusalLookupsAnswered == 2 && rig.transport.outcomes.last?.outcome == .delivering
        }
        await rig.settle()
        #expect(await rig.services.composed.count == 1)
        #expect(await rig.services.delivered.count == 1)
        #expect(!rig.transport.outcomes.contains { $0.outcome == .failed })
        #expect(rig.transport.outcomes.last?.outcome == .delivering)
        #expect(await rig.services.refusals.isEmpty)
        #expect(await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1")) == nil)
    }

    /// Two damaged copies: answered once, as not delivered, and recorded, so a readable copy after that
    /// answer gets the same refusal and nothing is composed.
    @Test func twoUnreadableCopiesAreAnsweredOnce() async {
        let rig = HostRig()
        let lookup = Gate()
        await rig.services.set(refusalLookupGate: lookup)
        await rig.start()
        rig.transport.handler?(.received(damagedBolus("b1")))
        rig.transport.handler?(.received(damagedBolus("b1")))
        await rig.settle()
        lookup.open()
        await rig.settle()
        #expect(rig.transport.outcomes.map(\.outcome) == [.failed])
        #expect(await rig.services.refusals == ["b1"])
        await rig.receive(bolus("b1"))
        #expect(await rig.services.composed.isEmpty)
        #expect(rig.transport.outcomes.last?.outcome == .failed)
    }

    /// A different request under an ID the ledger holds for another dose goes to the composer, which judges
    /// it reused. The answer is "Outcome unknown", with what to check: never "not delivered" (the other dose
    /// may have gone in), never that dose's own outcome (this one wasn't sent), and no refusal is recorded or
    /// announced over it. Also when the entry is only found once the composer or the session runs.
    @Test(arguments: [false, true], [0, 1])
    func aReusedRequestIdIsUnknown(atDelivery: Bool, hiddenLookups: Int) async {
        let rig = HostRig()
        await rig.services.set(entry: entry("b1", delivered: 2))
        await rig.services.set(entryHiddenLookups: hiddenLookups)
        if atDelivery {
            await rig.services.set(decision: .deliver(composed("b1")), delivery: .notStarted(.requestIdReused))
        } else {
            await rig.services.set(decision: .refused(.requestIdReused))
        }
        await rig.start()
        await rig.receive(bolus("b1", units: 3000))
        #expect(await rig.services.composed.count == 1)
        #expect(!rig.transport.outcomes.contains { $0.outcome == .failed })
        #expect(rig.transport.outcomes.last?.outcome == .unknown)
        #expect(rig.transport.outcomes.last?.message == RemoteHost.reusedIdMessage)
        #expect(await rig.services.refusals.isEmpty)
        #expect(await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1")) == nil)
    }

    /// A reused ID whose entry can't be read: the watch stops waiting on an unknown outcome that says what
    /// to check, never "not delivered", and nothing is recorded or announced.
    @Test func aReusedRequestIdWithNoReadableEntryIsUnknown() async {
        let rig = HostRig()
        await rig.services.set(decision: .refused(.requestIdReused))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(rig.transport.outcomes.map(\.outcome) == [.received, .unknown])
        #expect(rig.transport.outcomes.last?.message == RemoteHost.reusedIdMessage)
        #expect(await rig.services.refusals.isEmpty)
        #expect(await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1")) == nil)
    }

    /// While the bolus record can't be read (a launch before the first unlock), a request's ID may be one
    /// whose dose went in: it's answered "Outcome unknown", with what to check, never "Not delivered", and
    /// nothing is recorded or announced.
    @Test func aRequestWhileTheRecordIsUnreadableIsUnknown() async {
        let rig = HostRig()
        await rig.services.set(block: .ledgerUnreadable)
        await rig.services.set(decision: .refused(.blocked(.ledgerUnreadable)))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(rig.transport.outcomes.map(\.outcome) == [.unknown])
        #expect(rig.transport.outcomes.last?.message == RemoteHost.ledgerUnreadableMessage)
        #expect(await rig.services.composed.isEmpty)
        #expect(await rig.services.refusals.isEmpty)
        #expect(await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1")) == nil)
    }

    /// The record turned unreadable between the look and the compose (or the delivery): the same answer.
    @Test(arguments: [true, false])
    func aBlockForAnUnreadableRecordIsUnknown(atDelivery: Bool) async {
        let rig = HostRig()
        if atDelivery {
            await rig.services.set(
                decision: .deliver(composed("b1")), delivery: .notStarted(.blocked(.ledgerUnreadable)))
        } else {
            await rig.services.set(decision: .refused(.blocked(.ledgerUnreadable)))
        }
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(rig.transport.outcomes.map(\.outcome) == [.received, .unknown])
        #expect(await rig.services.refusals.isEmpty)
        #expect(await rig.services.ledgerRefusal(.init(peerId: "garmin", requestId: "b1")) == nil)
    }

    /// A resend of a request the ledger has, as after a relaunch: its outcome goes at once, with no
    /// "received" first and no pump reads, so a delivered or unknown dose never shows as pending meanwhile.
    @Test(arguments: [true, false])
    func aRecordedRequestIsAnsweredBeforeAnyPumpRead(delivered: Bool) async {
        let rig = HostRig()
        await rig.services.set(entry: entry("b1", delivered: delivered ? 2 : nil))
        await rig.services.set(decision: .alreadyRecorded(.delivered(units: 2)))
        await rig.start()
        await rig.receive(bolus("b1"))
        #expect(await rig.services.composed.isEmpty)
        #expect(rig.transport.outcomes.map(\.outcome) == [delivered ? .delivered : .failed])
        #expect(rig.transport.outcomes.first?.requestedMilliunits == 2000)
        #expect(await rig.services.refusals.isEmpty)
    }

    /// Two refreshes overlap and the older finishes last: the newer snapshot stays.
    @Test func anOlderStatusRefreshFinishingLastIsDropped() async {
        let rig = HostRig()
        await rig.start()
        var old = PumpState()
        old.link = .connecting
        var new = PumpState()
        new.link = .connected
        let older = Gate()
        await rig.services.set(pumpScript: [(older, old), (nil, new)])
        async let a: Void = rig.host.pumpEvent(.linkChanged(.connecting))
        await rig.settle()
        #expect(await rig.services.pumpScript.count == 1, "the older one is with the session")
        async let b: Void = rig.host.pumpEvent(.linkChanged(.connected))
        await b
        #expect(rig.transport.statuses.last?.pumpLink == .connected)
        older.open()
        await a
        await rig.settle()
        #expect(rig.transport.statuses.last?.pumpLink == .connected)
    }

    /// A status with nothing new isn't sent again; events that can't change it don't build one.
    @Test func anUnchangedStatusIsNotResent() async {
        let rig = HostRig()
        await rig.start()
        let before = rig.transport.statuses.count
        await rig.host.pumpEvent(.connectionRestored)
        await rig.host.pumpEvent(.historySync(.idle(lastSynced: nil)))
        await rig.settle()
        #expect(rig.transport.statuses.count == before)
    }

    /// A new reading at the same mg/dL is news: it carries its own time, so the status goes again. A backup
    /// CGM's reading reaches the watch through `glucoseChanged()`; with nothing new, nothing is sent.
    @Test func aNewReadingAtTheSameValueSendsAStatus() async {
        let rig = HostRig()
        var state = PumpState()
        state.link = .connected
        state.model = .tslimX2
        state.glucose = Observed(
            PumpGlucose(mgdl: 120, trend: .flat), measuredAt: HostRig.now.addingTimeInterval(-300),
            receivedAt: HostRig.now)
        await rig.services.set(state: state)
        await rig.start()
        let before = rig.transport.statuses.count
        state.glucose = Observed(PumpGlucose(mgdl: 120, trend: .flat), measuredAt: HostRig.now, receivedAt: HostRig.now)
        await rig.services.set(state: state)
        await rig.host.glucoseChanged()
        await rig.settle()
        #expect(rig.transport.statuses.count == before + 1)
        #expect(rig.transport.statuses.last?.glucose?.at == GoldenFixtures.now)
        #expect(rig.transport.statuses.last?.glucose?.value.mgdl == 120)
        await rig.host.glucoseChanged()
        await rig.settle()
        #expect(rig.transport.statuses.count == before + 1)
    }

    /// A finished history sync that found an auto-correction sends it with the next status. A host with
    /// none known, as after a relaunch before history shows one again, sends none: never a zero or an old
    /// time.
    @Test func aFinishedSyncSendsTheLastAutoCorrection() async {
        let rig = HostRig()
        await rig.start()
        #expect(rig.transport.statuses.last.map { $0.lastAutoCorrectionAt == nil } == true)
        let at = HostRig.now.addingTimeInterval(-1800)
        await rig.services.set(autoCorrection: at)
        await rig.host.pumpEvent(.historySync(.syncing))
        await rig.settle()
        #expect(rig.transport.statuses.last?.lastAutoCorrectionAt == nil)
        await rig.host.pumpEvent(.historySync(.idle(lastSynced: HostRig.now)))
        await rig.settle()
        #expect(rig.transport.statuses.last?.lastAutoCorrectionAt == Int(at.timeIntervalSince1970))
    }

    /// A long alert identifier gets a distinct wire ID that a dismiss still finds.
    @Test func longAlertIdentifiersStayDistinctAndDismissable() async {
        let prefix = String(repeating: "x", count: 70)
        let a = RemoteHostDismissTests.active(prefix + "a", pump: RemoteHostDismissTests.pumpAlert)
        let b = RemoteHostDismissTests.active(prefix + "b", pump: nil)
        let items = StatusComposer.alertItems([a, b])
        #expect(Set(items.map(\.id)).count == 2)
        #expect(items.allSatisfy { $0.id.count <= WireLimits.maxIdLength })
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([a, b])
        await rig.receive(.dismiss(.init(requestId: "d1", alertId: StatusComposer.wireId(prefix + "a"))))
        #expect(rig.transport.dismissResults.map(\.result) == [.cleared])
    }

    @Test func aClockOutOfRangeStillMakesReadableMessages() {
        #expect(wireEpoch(Date(timeIntervalSince1970: 0)) == WireLimits.epochs.lowerBound)
        #expect(wireEpoch(.distantFuture) == WireLimits.epochs.upperBound)
    }
}

/// Dismiss results in memory, as a file would hold them across a relaunch.
final class MemoryDismissStore: DismissResultPersisting, @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var saved: [DismissResultPayload]
    private var failing = false
    let log: OrderLog?
    init(_ saved: [DismissResultPayload], log: OrderLog? = nil) {
        self.saved = saved
        self.log = log
    }
    var results: [DismissResultPayload] { lock.withLock { saved } }
    var failSaves: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
    func load() -> [DismissResultPayload] { results }
    func save(_ results: [DismissResultPayload]) throws {
        try lock.withLock {
            if failing { throw CocoaError(.fileWriteUnknown) }
            saved = results
        }
        if let newest = results.last { log?.append("saved \(newest.requestId)") }
    }
}

/// What happened, in order, across actors.
final class OrderLog: @unchecked Sendable {
    // @unchecked Sendable: guarded by `lock`.
    private let lock = NSLock()
    private var all: [String] = []
    var entries: [String] { lock.withLock { all } }
    func append(_ entry: String) { lock.withLock { all.append(entry) } }
}

/// A pump alert that leaves the phone's list leaves the watch's at once: the host sends a status without it,
/// whether it cleared on the pump or from the phone or a remote.
@MainActor
@Suite struct RemoteHostAlertClearTests {
    @Test func aClearedAlertIsSentToTheWatchAtOnce() async {
        let rig = HostRig()
        await rig.start()
        await rig.host.alertsChanged([
            RemoteHostDismissTests.active("pump.alert.2", pump: RemoteHostDismissTests.pumpAlert)
        ])
        await rig.settle()
        #expect(rig.transport.statuses.last?.alerts.map(\.id) == ["pump.alert.2"])
        let sent = rig.transport.statuses.count
        await rig.host.alertsChanged([])
        await rig.settle()
        #expect(rig.transport.statuses.count == sent + 1)
        #expect(rig.transport.statuses.last?.alerts.isEmpty == true)
    }
}
