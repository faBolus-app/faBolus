import Foundation
import Testing
@testable import faBolusCore

/// The durable owner of the ledger: restarts, concurrent requests, corrupt storage and failed saves.
/// Each test persists to a real file in its own temporary directory, so a "restart" is a new
/// `DurableBolusLedger` reading the same file.
final class DurableBolusLedgerTests {
    /// Every file a test writes lives here, and goes when the test does.
    private let directory: URL

    init() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("durable-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// A file store whose numbered saves (1-based) throw, to fail a chosen transition.
    private final class FaultyStore: RemoteBolusLedgerPersisting {
        struct Injected: Error {}
        private let file: RemoteBolusLedgerStore
        private let failingSaves: Set<Int>
        private var saves = 0
        init(url: URL, failingSaves: Set<Int>) {
            file = RemoteBolusLedgerStore(url: url)
            self.failingSaves = failingSaves
        }
        func loadOutcome() -> RemoteBolusLedgerStore.LoadOutcome { file.loadOutcome() }
        func save(_ ledger: RemoteBolusLedger) throws {
            saves += 1
            if failingSaves.contains(saves) { throw Injected() }
            try file.save(ledger)
        }
    }

    private func temporaryURL() -> URL { directory.appendingPathComponent("\(UUID().uuidString).json") }

    private static func request(_ peer: String, _ id: String, _ units: Double = 2) -> DoseRequest {
        let origin: DoseRequest.Origin =
            peer == DoseRequest.Origin.phonePeerId ? .phone : .remote(peerId: peer, sentAt: t0)
        return DoseRequest(id: id, origin: origin, shape: .now(units: units))
    }

    private static func key(_ peer: String, _ id: String) -> RemoteBolusLedger.Key {
        .init(peerId: peer, requestId: id)
    }

    private static func saved(at url: URL) -> RemoteBolusLedger {
        RemoteBolusLedgerStore(url: url).loadOutcome().ledger
    }

    // MARK: - Remote refusals

    /// A remote request refused before it became an entry is kept across a restart, so its resend gets the
    /// same refusal, and it never blocks a new bolus.
    @Test func aRemoteRefusalSurvivesARestartAndNeverBlocks() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0)
        #expect(
            try await first.recordRemoteRefusal(Self.key("garmin", "r1"), reason: "Pump not connected.", now: Self.t0))
        #expect(await first.block == nil)
        let restarted = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0.addingTimeInterval(30))
        let refusal = try #require(await restarted.ledger.remoteRefusal(Self.key("garmin", "r1")))
        #expect(refusal.reason == "Pump not connected.")
        #expect(await restarted.block == nil)
        // The next request starts as usual.
        #expect(
            try await restarted.begin(Self.request("garmin", "r2"), now: Self.t0.addingTimeInterval(31)) == .proceed)
    }

    /// What the remote may confirm is kept with the refusal, so its resend after a restart is told it again.
    /// A refusal saved without any reads as none.
    @Test func aRefusalKeepsWhatToConfirmAcrossARestart() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0)
        try await first.recordRemoteRefusal(
            Self.key("garmin", "r1"), reason: "Confirm.", confirmations: [.lowInsulin, .tooManyBoluses], now: Self.t0)
        try await first.recordRemoteRefusal(Self.key("garmin", "r2"), reason: "No.", now: Self.t0)
        let restarted = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0.addingTimeInterval(30))
        let toConfirm = try #require(await restarted.ledger.remoteRefusal(Self.key("garmin", "r1")))
        #expect(toConfirm.confirmations == [.lowInsulin, .tooManyBoluses])
        #expect(try #require(await restarted.ledger.remoteRefusal(Self.key("garmin", "r2"))).confirmations == nil)
    }

    /// A refusal that couldn't be saved doesn't block either: it's kept, and goes with the next save.
    @Test func aRefusalThatCouldntBeSavedDoesntBlock() async throws {
        let url = temporaryURL()
        let ledger = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [1]), now: Self.t0)
        await #expect(throws: LedgerNotSaved.self) {
            try await ledger.recordRemoteRefusal(Self.key("garmin", "r1"), reason: "x", now: Self.t0)
        }
        #expect(await ledger.block == nil)
        #expect(await ledger.ledger.remoteRefusal(Self.key("garmin", "r1")) != nil)
        #expect(try await ledger.begin(Self.request("garmin", "r2"), now: Self.t0) == .proceed)
        #expect(Self.saved(at: url).remoteRefusal(Self.key("garmin", "r1")) != nil)
    }

    /// The first refusal stands, and a request with an entry is answered from it, not a refusal.
    @Test func aRefusalDoesntReplaceAnAnswer() {
        var ledger = RemoteBolusLedger()
        let first = ledger.recordRemoteRefusal(Self.key("garmin", "r1"), reason: "first", now: Self.t0)
        let second = ledger.recordRemoteRefusal(Self.key("garmin", "r1"), reason: "second", now: Self.t0)
        #expect(first && !second)
        #expect(ledger.remoteRefusal(Self.key("garmin", "r1"))?.reason == "first")
        _ = ledger.begin(Self.request("garmin", "r2"), now: Self.t0)
        let late = ledger.recordRemoteRefusal(Self.key("garmin", "r2"), reason: "late", now: Self.t0)
        #expect(!late)
        #expect(ledger.remoteRefusal(Self.key("garmin", "r2")) == nil)
    }

    /// Past the cap only refusals older than the keep window go: one a remote may still resend never does.
    @Test func theRefusalCapNeverDropsOneThatMayBeResent() {
        var ledger = RemoteBolusLedger()
        let cap = RemoteBolusLedger.remoteRefusalCap
        for i in 0..<(cap + 20) {
            ledger.recordRemoteRefusal(
                Self.key("garmin", "r\(i)"), reason: "x", now: Self.t0.addingTimeInterval(Double(i)))
        }
        #expect(ledger.remoteRefusal(Self.key("garmin", "r0")) != nil)
        let later = Self.t0.addingTimeInterval(RemoteBolusLedger.remoteRefusalKeepSec + 100)
        ledger.recordRemoteRefusal(Self.key("garmin", "new"), reason: "x", now: later)
        #expect(ledger.remoteRefusal(Self.key("garmin", "r0")) == nil)
        #expect(ledger.remoteRefusal(Self.key("garmin", "new")) != nil)
    }

    /// A ledger saved before refusals were kept reads with none.
    @Test func anOlderLedgerFileReadsWithNoRefusals() throws {
        var ledger = RemoteBolusLedger()
        _ = ledger.begin(Self.request("garmin", "r1"), now: Self.t0)
        ledger.recordRemoteRefusal(Self.key("garmin", "r2"), reason: "x", now: Self.t0)
        var object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as? [String: Any])
        #expect(object["remoteRefusals"] != nil)
        object["remoteRefusals"] = nil
        let old = try JSONDecoder().decode(
            RemoteBolusLedger.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(old.remoteRefusal(Self.key("garmin", "r2")) == nil)
        #expect(old.entry(Self.key("garmin", "r1")) != nil)
    }

    // MARK: - Restart

    @Test func anInFlightBolusIsUnknownAndBlocksAfterARestart() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0)
        #expect(try await first.begin(Self.request("garmin", "r1"), now: Self.t0) == .proceed)
        try await first.markAccepted(Self.key("garmin", "r1"), bolusId: 42, now: Self.t0 + 1)

        // The app is killed between InitiateBolus and its reply.
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0 + 600)
        #expect(await second.block == .unknownOutcome(since: Self.t0 + 1))
        #expect(try await second.begin(Self.request("phone", "p1")) == .blocked(.unknownOutcome(since: Self.t0 + 1)))
        // The retry of the same request is still recognized, not redelivered.
        #expect(try await second.begin(Self.request("garmin", "r1")) == .duplicateInFlight)
        // The recovered outcome was saved before anything else, so a second restart agrees.
        #expect(Self.saved(at: url).outcome(Self.key("garmin", "r1")) == .unknown(since: Self.t0 + 1))
        let third = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0 + 1200)
        #expect(await third.block == .unknownOutcome(since: Self.t0 + 1))
    }

    @Test func historySettlingTheUnknownLiftsTheBlockForGood() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("phone", "p1"))
        try await first.markAccepted(Self.key("phone", "p1"), bolusId: 7)
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await second.block != nil)
        #expect(try await second.markDelivered(Self.key("phone", "p1"), units: 1.2) == false, "only history settles it")
        #expect(
            try await second.markDeliveredFromHistory(Self.key("phone", "p1"), units: 1.2, historyPumpKey: "real|P"))
        #expect(await second.block == nil)
        let third = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await third.block == nil)
        #expect(await third.ledger.outcome(Self.key("phone", "p1")) == .stopped(delivered: 1.2, requested: 2))
    }

    @Test func historyShowingNoSuchBolusFailsItAndLiftsTheBlock() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "r1"))
        try await first.markAccepted(Self.key("garmin", "r1"), bolusId: 8, pumpKey: "real|P")
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await second.block != nil)
        #expect(try await second.markFailed(Self.key("garmin", "r1"), reason: "timed out") == false)
        #expect(try await second.markAbsentFromHistory(Self.key("garmin", "r1"), historyPumpKey: "real|P"))
        #expect(await second.block == nil)
        let third = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(
            await third.ledger.outcome(Self.key("garmin", "r1"))
                == .failed(reason: RemoteBolusLedger.absentFromHistoryReason))
    }

    @Test func aConfirmationOnThePumpSurvivesARestart() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "r1"))
        try await first.markAccepted(Self.key("garmin", "r1"), bolusId: 3)
        try await first.markUnknown(Self.key("garmin", "r1"))
        #expect(try await first.confirmOnPump(Self.key("garmin", "r1")))
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await second.block == nil)
        #expect(await second.ledger.outcome(Self.key("garmin", "r1"))?.isUnknown == true)
    }

    // MARK: - A pump that moves between devices

    @Test func aPumpFromAnotherDeviceBlocksUntilItsRecordsAreRead() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        let given = GivenBolus(pumpKey: "tandem|7", bolusId: 90, pumpClock: 5000)
        try await first.otherDeviceGave(given)
        #expect(await first.block == nil)
        try await first.tookPump()
        #expect(await first.block == .recordsNotRead)
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(try await second.begin(Self.request("phone", "p1")) == .blocked(.recordsNotRead))
        #expect(await second.ledger.lastGiven(pumpKey: "tandem|7") == given)
        #expect(await second.ledger.lastGiven(pumpKey: "tandem|8") == nil)
        try await second.pumpRecordsRead()
        #expect(await second.block == nil)
        #expect(await DurableBolusLedger(store: RemoteBolusLedgerStore(url: url)).block == nil)
    }

    /// The later of the two devices' last boluses with this pump, by the pump's clock. One that never went in isn't one.
    @Test func theLastBolusGivenIsTheLaterOfTheTwo() {
        var ledger = RemoteBolusLedger()
        func give(_ id: String, bolusId: Int, clock: UInt32, _ end: (inout RemoteBolusLedger) -> Bool) {
            _ = ledger.begin(Self.request("phone", id))
            ledger.markAccepted(Self.key("phone", id), bolusId: bolusId, pumpKey: "tandem|7", pumpClock: clock)
            let ended = end(&ledger)
            #expect(ended)
        }
        give("a", bolusId: 90, clock: 5000) { $0.markDelivered(Self.key("phone", "a"), units: 2) }
        give("b", bolusId: 91, clock: 6000) { $0.markFailed(Self.key("phone", "b"), reason: "") }
        #expect(ledger.ownLastGiven()?.bolusId == 90)
        for (id, clock, last) in [(80, 4000, 90), (95, 5500, 95)] {
            let isNews = ledger.otherDeviceGave(GivenBolus(pumpKey: "tandem|7", bolusId: id, pumpClock: UInt32(clock)))
            #expect(isNews)
            #expect(ledger.lastGiven(pumpKey: "tandem|7")?.bolusId == last)
        }
        #expect(ledger.ownLastGiven()?.bolusId == 90)
    }

    @Test func aRequestThatNeverReachedThePumpFailsOnRestartWithoutBlocking() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("phone", "p1"))
        let second = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await second.block == nil)
        guard case .failed = await second.ledger.outcome(Self.key("phone", "p1")) else {
            Issue.record("expected failed")
            return
        }
    }

    // MARK: - Concurrent requests

    /// "Never had it" means that nothing went in only from the record that was asked, for its newest bolus, and when nothing
    /// was ever heard of it.
    @Test func onlyTheSameRecordCanSayThatItNeverHadABolus() {
        func ledger(record: UInt32? = 5) -> RemoteBolusLedger {
            var ledger = RemoteBolusLedger()
            _ = ledger.begin(Self.request("phone", "a", 1), byWatch: true, watchRecord: record)
            return ledger
        }
        let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "a"),
            given = GivenBolus(pumpKey: "p", bolusId: 7, pumpClock: 9)
        var same = ledger()
        same.follow(key, .unknown(since: Date()), bolus: nil)
        #expect(
            same.markNotInWatch(key, watchRecord: 5, reason: "never") && same.outcome(key) == .failed(reason: "never"))
        for (record, asked) in [(5, 6), (5, nil), (nil, nil), (0, 0)] as [(UInt32?, UInt32?)] {
            var other = ledger(record: record)
            other.markNotInWatch(key, watchRecord: asked, reason: "never")
            #expect(other.outcome(key)?.isUnknown == true && other.block != nil, "\(String(describing: asked))")
        }
        for heard in [BolusOutcome.accepted, .delivering, .unknown(since: Date())] {
            var known = ledger()
            known.follow(key, heard, bolus: given)
            known.markNotInWatch(key, watchRecord: 5, reason: "never")
            #expect(known.outcome(key)?.isUnknown == true && known.block != nil, "\(heard)")
        }
    }

    /// A phone request and a watch request arriving together: exactly one proceeds, every time.
    @Test func concurrentPhoneAndWatchRequestsLetExactlyOneThrough() async throws {
        for round in 0..<25 {
            let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()))
            async let phone = ledger.begin(Self.request("phone", "p\(round)", 1))
            async let watch = ledger.begin(Self.request("garmin", "g\(round)", 2))
            let decisions = try await [phone, watch]
            #expect(decisions.filter { $0 == .proceed }.count == 1, "round \(round): \(decisions)")
            #expect(decisions.filter { $0 == .blocked(.bolusInProgress) }.count == 1, "round \(round): \(decisions)")
        }
    }

    @Test func manyConcurrentRequestsLetExactlyOneThrough() async throws {
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()))
        let decisions = try await withThrowingTaskGroup(of: RemoteBolusLedger.Decision.self) { group in
            for i in 0..<20 {
                let peer = i.isMultiple(of: 2) ? "phone" : "garmin"
                group.addTask { try await ledger.begin(Self.request(peer, "r\(i)", Double(i % 5 + 1))) }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        #expect(decisions.filter { $0 == .proceed }.count == 1)
        #expect(decisions.filter { $0 == .blocked(.bolusInProgress) }.count == 19)
    }

    /// The same remote message delivered twice at once (a transport retry racing the original) is one
    /// request: one proceeds and the other is recognized as a duplicate.
    @Test func aDuplicatedRemoteMessageRacingItselfDeliversOnce() async throws {
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()))
        async let first = ledger.begin(Self.request("garmin", "same"))
        async let second = ledger.begin(Self.request("garmin", "same"))
        let decisions = try await [first, second]
        #expect(decisions.filter { $0 == .proceed }.count == 1)
        #expect(decisions.filter { $0 == .duplicateInFlight }.count == 1)
    }

    // MARK: - Corrupt and missing storage

    @Test func aCorruptLedgerFileBlocksUntilTheUserConfirmsOnThePump() async throws {
        let url = temporaryURL()
        try Data("{ not a ledger".utf8).write(to: url)
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await ledger.block == .ledgerUnreadable)
        #expect(try await ledger.begin(Self.request("phone", "p1")) == .blocked(.ledgerUnreadable))
        // The corrupt file is left alone until the user acts.
        #expect(try Data(contentsOf: url) == Data("{ not a ledger".utf8))

        #expect(try await ledger.confirmUnreadableOnPump())
        #expect(await ledger.block == nil)
        #expect(!RemoteBolusLedgerStore(url: url).loadOutcome().failedClosed, "the file was rewritten")
        #expect(try await ledger.begin(Self.request("phone", "p1")) == .proceed)
    }

    /// A file that couldn't be read at launch (a launch before the first unlock) is adopted as soon as the
    /// block is read again once it can be, as a launch would adopt it: its unknown outcome blocks, its
    /// finished request replays, and nothing written meanwhile replaced it.
    @Test func aFileThatBecomesReadableIsAdoptedWhenTheBlockIsRead() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "done"))
        try await first.markAccepted(Self.key("garmin", "done"), bolusId: 1)
        try await first.markDelivered(Self.key("garmin", "done"), units: 2)
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)
        let time = SettableClock()
        let relaunched = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), clock: time.clock)
        #expect(await relaunched.block == .ledgerUnreadable)
        // Nothing this process does while it can't be read writes over it; the refusal is kept in memory.
        await #expect(throws: LedgerNotSaved.self) {
            try await relaunched.recordRemoteRefusal(Self.key("garmin", "late"), reason: "too old")
        }
        #expect(try Data(contentsOf: url) == Data("unreadable for now".utf8))
        try saved.write(to: url)  // readable again
        // Tried again at most every few seconds, not on every read.
        #expect(await relaunched.block == .ledgerUnreadable)
        time.pass(DurableBolusLedger.unreadableRetryInterval)

        #expect(await relaunched.block == .unknownOutcome(since: Self.t0))
        #expect(try await relaunched.begin(Self.request("garmin", "done")) == .replay(.delivered(units: 2)))
        #expect(await relaunched.ledger.remoteRefusal(Self.key("garmin", "late")) != nil)
        #expect(await relaunched.ledger.entry(Self.key("garmin", "lost"))?.confirmedOnPumpAt == nil)
    }

    /// The unreadable record's "I checked the pump", pressed once the file can be read, adopts it and confirms
    /// nothing in it: the user hadn't seen those outcomes. They block, to be seen and confirmed in turn.
    @Test func confirmingAnUnreadableFileThatHasBecomeReadableAdoptsItWithoutConfirmingIt() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "done"))
        try await first.markAccepted(Self.key("garmin", "done"), bolusId: 1)
        try await first.markDelivered(Self.key("garmin", "done"), units: 2)
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)
        let relaunched = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        try saved.write(to: url)

        #expect(try await relaunched.confirmUnreadableOnPump() == false)
        let lost = await relaunched.ledger.entry(Self.key("garmin", "lost"))
        #expect(lost?.outcome == .unknown(since: Self.t0))
        #expect(lost?.confirmedOnPumpAt == nil)
        #expect(await relaunched.block == .unknownOutcome(since: Self.t0))
        #expect(try await relaunched.begin(Self.request("garmin", "done")) == .replay(.delivered(units: 2)))
        // Confirming it with the outcome on screen lifts the block.
        try await relaunched.confirmOnPump([Self.key("garmin", "lost")])
        #expect(await relaunched.block == nil)
    }

    /// "I checked the pump" confirms the unknown outcomes the user was shown, and only those: a file adopted
    /// after they looked (they were shown nothing from it) still blocks.
    @Test func confirmingTheShownOutcomesConfirmsNothingElse() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)
        let time = SettableClock()
        let relaunched = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), clock: time.clock)
        let shown = await relaunched.ledger.unresolved.map(\.key)
        #expect(shown.isEmpty)
        try saved.write(to: url)

        try await relaunched.confirmOnPump(shown)
        time.pass(DurableBolusLedger.unreadableRetryInterval)
        #expect(await relaunched.block == .unknownOutcome(since: Self.t0))
        try await relaunched.confirmOnPump(await relaunched.ledger.unresolved.map(\.key))
        #expect(await relaunched.block == nil)
        let reread = RemoteBolusLedgerStore(url: url).loadOutcome().ledger
        #expect(reread.entry(Self.key("garmin", "lost"))?.confirmedOnPumpAt != nil, "and the confirmation was saved")
    }

    /// The unreadable record's own "I checked the pump": a file that still can't be read is replaced, keeping
    /// the refusals made meanwhile; one that reads by then is adopted instead, nothing replaced or confirmed.
    @Test func confirmingAnUnreadableRecordReplacesItOnlyWhileItStaysUnreadable() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)

        try Data("unreadable for now".utf8).write(to: url)
        let readable = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await readable.block == .ledgerUnreadable)
        try saved.write(to: url)
        #expect(try await readable.confirmUnreadableOnPump() == false)
        #expect(await readable.block == .unknownOutcome(since: Self.t0))
        #expect(await readable.ledger.entry(Self.key("garmin", "lost"))?.confirmedOnPumpAt == nil)

        try Data("unreadable for good".utf8).write(to: url)
        let unreadable = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try? await unreadable.recordRemoteRefusal(Self.key("garmin", "next"), reason: "Delivery is locked.")
        #expect(try await unreadable.confirmUnreadableOnPump())
        #expect(await unreadable.block == nil)
        let reread = RemoteBolusLedgerStore(url: url).loadOutcome()
        #expect(!reread.failedClosed)
        #expect(reread.ledger.remoteRefusal(Self.key("garmin", "next")) != nil)
        // With nothing unreadable it does nothing.
        #expect(try await unreadable.confirmUnreadableOnPump() == false)
    }

    /// A watch request refused, or a watch cancel, while the file can't be read records a refusal. Saving it
    /// would write the empty ledger held in the file's place, and the next launch would read that cleanly:
    /// the unknown outcome the file held would no longer block.
    @Test func aRefusalWhileTheFileIsUnreadableLeavesTheFileAlone() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)

        let relaunched = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await relaunched.block == .ledgerUnreadable)
        await #expect(throws: LedgerNotSaved.self) {
            try await relaunched.recordRemoteRefusal(Self.key("garmin", "next"), reason: "Delivery is locked.")
        }
        await #expect(throws: LedgerNotSaved.self) { try await relaunched.retrySave() }
        #expect(try Data(contentsOf: url) == Data("unreadable for now".utf8))
        // Still refused in this process, though it wasn't saved.
        #expect(await relaunched.ledger.remoteRefusal(Self.key("garmin", "next")) != nil)

        try saved.write(to: url)  // readable again, at the next launch
        let next = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await next.block == .unknownOutcome(since: Self.t0))
        #expect(await next.ledger.entry(Self.key("garmin", "lost"))?.outcome == .unknown(since: Self.t0))
    }

    /// Confirming reads the file again; a refusal made meanwhile, held only in memory, is kept, so a late
    /// copy of that request is refused rather than tried.
    @Test func confirmingKeepsARefusalMadeWhileTheFileWasUnreadable() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("garmin", "lost"))
        try await first.markAccepted(Self.key("garmin", "lost"), bolusId: 2, now: Self.t0)
        let saved = try Data(contentsOf: url)
        try Data("unreadable for now".utf8).write(to: url)
        let relaunched = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try? await relaunched.recordRemoteRefusal(Self.key("garmin", "next"), reason: "Delivery is locked.")
        try saved.write(to: url)

        try await relaunched.confirmUnreadableOnPump()
        #expect(await relaunched.ledger.remoteRefusal(Self.key("garmin", "next"))?.reason == "Delivery is locked.")
        let reread = RemoteBolusLedgerStore(url: url).loadOutcome().ledger
        #expect(reread.remoteRefusal(Self.key("garmin", "next")) != nil, "and it was saved with the adopted file")
    }

    @Test func anEmptyLedgerFileIsUnreadableNotEmpty() async throws {
        let url = temporaryURL()
        try Data().write(to: url)
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        #expect(await ledger.block == .ledgerUnreadable)
    }

    @Test func confirmingAnUnreadableFileWhenTheRewriteFailsKeepsTheBlock() async throws {
        let url = temporaryURL()
        try Data("garbage".utf8).write(to: url)
        let ledger = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [1]))
        await #expect(throws: LedgerNotSaved.self) { try await ledger.confirmUnreadableOnPump() }
        #expect(await ledger.block == .ledgerUnreadable)
    }

    @Test func noDurableStoreBlocksEveryBolus() async throws {
        let ledger = DurableBolusLedger(store: nil)
        #expect(await ledger.block == .noDurableStore)
        #expect(try await ledger.begin(Self.request("phone", "p1")) == .blocked(.noDurableStore))
    }

    // MARK: - Save failures

    @Test func aRequestThatCantBeSavedIsNotRecorded() async throws {
        let url = temporaryURL()
        let ledger = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [1]))
        await #expect(throws: LedgerNotSaved.self) { try await ledger.begin(Self.request("phone", "p1")) }
        #expect(await !ledger.ledger.hasExistingEntry(Self.key("phone", "p1")))
        #expect(await ledger.block == nil, "nothing unsaved remains, so nothing blocks")
        // The next attempt saves and proceeds.
        #expect(try await ledger.begin(Self.request("phone", "p1")) == .proceed)
    }

    /// The durable point before InitiateBolus: if the acceptance can't be saved, it is undone, so the
    /// caller doesn't send and a restart can't mistake the request for one that never reached the pump.
    @Test func anAcceptanceThatCantBeSavedIsUndone() async throws {
        let url = temporaryURL()
        let ledger = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [2]))
        _ = try await ledger.begin(Self.request("phone", "p1"))
        await #expect(throws: LedgerNotSaved.self) {
            try await ledger.markAccepted(Self.key("phone", "p1"), bolusId: 9)
        }
        #expect(await ledger.ledger.outcome(Self.key("phone", "p1")) == .requested)
        #expect(await ledger.ledger.entry(Self.key("phone", "p1"))?.bolusId == nil)
        #expect(try await ledger.markFailed(Self.key("phone", "p1"), reason: "Couldn't record the bolus"))
        #expect(await ledger.block == nil)
    }

    /// An outcome that happened at the pump is kept even if it can't be saved, and new boluses wait
    /// until it is, because a restart would otherwise forget it.
    @Test func anOutcomeThatCantBeSavedBlocksUntilASaveSucceeds() async throws {
        let url = temporaryURL()
        let ledger = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [4]))
        _ = try await ledger.begin(Self.request("garmin", "r1"), now: Self.t0)  // save 1
        try await ledger.markAccepted(Self.key("garmin", "r1"), bolusId: 5, now: Self.t0 + 1)  // save 2
        try await ledger.markDelivering(Self.key("garmin", "r1"), now: Self.t0 + 2)  // save 3
        await #expect(throws: LedgerNotSaved.self) {
            try await ledger.markDelivered(Self.key("garmin", "r1"), units: 2, now: Self.t0 + 30)  // save 4 fails
        }
        #expect(await ledger.ledger.outcome(Self.key("garmin", "r1")) == .delivered(units: 2))
        #expect(await ledger.block == .outcomeNotSaved)
        #expect(try await ledger.begin(Self.request("phone", "p1")) == .blocked(.outcomeNotSaved))
        // A remote asking again still gets its outcome.
        #expect(try await ledger.begin(Self.request("garmin", "r1")) == .replay(.delivered(units: 2)))

        // A restart now would find the last saved state, delivering, and fail closed to unknown.
        let restarted = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url), now: Self.t0 + 60)
        #expect(await restarted.block == .unknownOutcome(since: Self.t0 + 2))

        try await ledger.retrySave()  // save 5
        #expect(await ledger.block == nil)
        #expect(Self.saved(at: url).outcome(Self.key("garmin", "r1")) == .delivered(units: 2))
    }

    @Test func aRecoveryThatCantBeSavedBlocks() async throws {
        let url = temporaryURL()
        let first = DurableBolusLedger(store: RemoteBolusLedgerStore(url: url))
        _ = try await first.begin(Self.request("phone", "p1"))
        let second = DurableBolusLedger(store: FaultyStore(url: url, failingSaves: [1]))
        #expect(await second.block == .outcomeNotSaved)
    }

    @Test func anIllegalTransitionIsNotSavedAndDoesNotThrow() async throws {
        let ledger = DurableBolusLedger(store: FaultyStore(url: temporaryURL(), failingSaves: [2]))
        _ = try await ledger.begin(Self.request("phone", "p1"))
        // Delivering before acceptance isn't a legal move, so nothing is saved and save 2 isn't used.
        #expect(try await ledger.markDelivering(Self.key("phone", "p1")) == false)
        #expect(await ledger.block == .bolusInProgress)
    }

    // MARK: - The phone's clock set

    /// A wall clock that can be set apart from the monotonic one, as a user setting the phone's time does.
    private final class SettableClock: @unchecked Sendable {
        // @unchecked Sendable: guarded by `lock`.
        private let lock = NSLock()
        private var wall = DurableBolusLedgerTests.t0
        private var up = 0.0
        var now: Date { lock.withLock { wall } }
        var clock: SessionClock { SessionClock(now: { self.now }, uptime: { self.lock.withLock { self.up } }) }
        func pass(_ seconds: TimeInterval) {
            lock.withLock {
                wall.addTimeInterval(seconds)
                up += seconds
            }
        }
        func set(by seconds: TimeInterval) { lock.withLock { wall.addTimeInterval(seconds) } }
    }

    private static func deliver(_ id: String, on ledger: DurableBolusLedger, at now: Date) async throws {
        let k = key("garmin", id)
        _ = try await ledger.begin(request("garmin", id), now: now)
        try await ledger.markAccepted(k, bolusId: 7, now: now)
        try await ledger.markDelivering(k, now: now)
        try await ledger.markDelivered(k, units: 2, now: now)
    }

    /// The phone's clock set forward 100 s between a delivery and a resend of the same dose under a new ID 30 s
    /// later: the delivery is 30 s old, inside the duplicate window, not 130 s.
    @Test func aClockSetForwardDoesntAgeADeliveryOutOfTheDuplicateWindow() async throws {
        let time = SettableClock()
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()), clock: time.clock)
        try await Self.deliver("watch-1", on: ledger, at: time.now)
        time.set(by: 100)
        time.pass(30)
        let doseKey = Self.request("garmin", "watch-2").doseKey
        #expect(await ledger.ledger.hasRecentlyDeliveredDuplicate(peerId: "garmin", doseKey: doseKey, now: time.now))
        // Set back instead, the window still ends when it should: 121 s after the delivery.
        let back = SettableClock()
        let other = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()), clock: back.clock)
        try await Self.deliver("watch-1", on: other, at: back.now)
        back.set(by: -100)
        back.pass(RemoteBolusLedger.recentDuplicateWindowSec + 1)
        #expect(
            !(await other.ledger.hasRecentlyDeliveredDuplicate(peerId: "garmin", doseKey: doseKey, now: back.now)))
    }

    /// A few seconds' drift between the clocks moves nothing: the window is the wall clock's.
    @Test func driftUnderTheToleranceMovesNoStamp() async throws {
        let time = SettableClock()
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()), clock: time.clock)
        try await Self.deliver("watch-1", on: ledger, at: time.now)
        time.set(by: 4)
        time.pass(RemoteBolusLedger.recentDuplicateWindowSec - 3)
        let doseKey = Self.request("garmin", "watch-2").doseKey
        #expect(
            !(await ledger.ledger.hasRecentlyDeliveredDuplicate(peerId: "garmin", doseKey: doseKey, now: time.now)))
    }

    /// A time the caller read just before the phone's clock was set doesn't land unmoved: the ledger stamps
    /// with its own clock.
    @Test func aStampTakenJustBeforeTheClockIsSetLandsInTheNewClock() async throws {
        let time = SettableClock()
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()), clock: time.clock)
        let k = Self.key("garmin", "watch-1")
        _ = try await ledger.begin(Self.request("garmin", "watch-1"), now: time.now)
        try await ledger.markAccepted(k, bolusId: 7, now: time.now)
        try await ledger.markDelivering(k, now: time.now)
        let before = time.now
        time.set(by: 100)
        try await ledger.markDelivered(k, units: 2, now: before)
        time.pass(30)
        let doseKey = Self.request("garmin", "watch-2").doseKey
        #expect(await ledger.ledger.hasRecentlyDeliveredDuplicate(peerId: "garmin", doseKey: doseKey, now: time.now))
    }

    /// A refusal is kept for its 10 minutes of real time: a clock set forward past them doesn't let it go.
    @Test func aClockSetForwardKeepsARecentRefusal() async throws {
        let time = SettableClock()
        let ledger = DurableBolusLedger(store: RemoteBolusLedgerStore(url: temporaryURL()), clock: time.clock)
        let first = Self.key("garmin", "watch-0")
        try await ledger.recordRemoteRefusal(first, reason: "No.", now: time.now)
        time.set(by: RemoteBolusLedger.remoteRefusalKeepSec + 60)
        time.pass(30)
        // Past the cap, the oldest goes only once it is older than the keep window.
        for i in 1...RemoteBolusLedger.remoteRefusalCap {
            try await ledger.recordRemoteRefusal(Self.key("garmin", "watch-\(i)"), reason: "No.", now: time.now)
        }
        #expect(await ledger.ledger.remoteRefusal(first) != nil)
    }
}
