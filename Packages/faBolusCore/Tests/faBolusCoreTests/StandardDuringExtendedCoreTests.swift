import Foundation
import Testing

@testable import faBolusCore

/// A bolus all now during an extended bolus's later part, as Tandem's Mobi app allows: the ledger tracks both,
/// each with its own outcome; a second extended bolus is never started or offered; and a ledger that only
/// ever holds boluses all now (every t:slim's) keeps one bolus at a time.
@Suite struct StandardDuringExtendedCoreTests {
    typealias F = DoseFixtures
    private static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private static let extendedShape = DoseRequest.Shape.extended(nowUnits: 1, laterUnits: 2, duration: 7200)

    private static func request(_ id: String, _ shape: DoseRequest.Shape) -> DoseRequest {
        DoseRequest(id: id, origin: .phone, shape: shape)
    }

    private static func key(_ id: String) -> RemoteBolusLedger.Key {
        .init(peerId: DoseRequest.Origin.phonePeerId, requestId: id)
    }

    /// A ledger holding an extended bolus the pump is delivering, with bolus ID 7.
    private static func extendedDelivering() -> RemoteBolusLedger {
        var ledger = RemoteBolusLedger()
        do {
            let r = ledger.begin(request("ext", extendedShape), now: t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(key("ext"), bolusId: 7, pumpKey: "pump", pumpClock: 1000, now: t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivering(key("ext"), now: t0)
            #expect(r)
        }
        return ledger
    }

    // MARK: - The ledger

    @Test func aBolusAllNowWaitsForTheLaterPartAndThenGoesAlongside() {
        var ledger = Self.extendedDelivering()
        // The now part still runs: nothing new starts.
        #expect(ledger.block == .bolusInProgress)
        do {
            let r = ledger.begin(Self.request("now", .now(units: 1)), now: Self.t0)
            #expect(r == .blocked(.bolusInProgress))
        }

        do {
            let r = ledger.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0.addingTimeInterval(60))
            #expect(r)
        }
        #expect(ledger.block == nil)
        #expect(ledger.laterParts.map(\.key) == [Self.key("ext")])
        #expect(ledger.entry(Self.key("ext"))?.nowPartDeliveredUnits == 1)
        // A second extended bolus is refused, as Tandem's Mobi app refuses it.
        #expect(ledger.block(for: Self.extendedShape) == .bolusInProgress)
        #expect(ledger.extendedInFlight)
        do {
            let r = ledger.begin(Self.request("ext2", Self.extendedShape), now: Self.t0)
            #expect(r == .blocked(.bolusInProgress))
        }

        do {
            let r = ledger.begin(Self.request("now", .now(units: 1)), now: Self.t0)
            #expect(r == .proceed)
        }
        // With the bolus all now in flight, nothing else starts.
        #expect(ledger.block == .bolusInProgress)
        do {
            let r = ledger.begin(Self.request("now2", .now(units: 1)), now: Self.t0)
            #expect(r == .blocked(.bolusInProgress))
        }
    }

    @Test func eachBolusKeepsItsOwnOutcome() {
        var ledger = Self.extendedDelivering()
        do {
            let r = ledger.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.begin(Self.request("now", .now(units: 1.5)), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(Self.key("now"), bolusId: 8, pumpKey: "pump", now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivering(Self.key("now"), now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivered(Self.key("now"), units: 1.5, now: Self.t0)
            #expect(r)
        }

        #expect(ledger.outcome(Self.key("now")) == .delivered(units: 1.5))
        #expect(ledger.outcome(Self.key("ext")) == .delivering)
        // The later part still runs, and allows the next bolus all now.
        #expect(ledger.block == nil)

        do {
            let r = ledger.markDelivered(Self.key("ext"), units: 3, now: Self.t0)
            #expect(r)
        }
        #expect(ledger.outcome(Self.key("ext")) == .delivered(units: 3))
        #expect(ledger.laterParts.isEmpty && !ledger.extendedInFlight)
        #expect(ledger.block(for: Self.extendedShape) == nil)
    }

    @Test func anUnknownOutcomeStillBlocksEitherWay() {
        // A bolus all now whose outcome is unknown blocks the next, whatever runs alongside it.
        var ledger = Self.extendedDelivering()
        do {
            let r = ledger.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.begin(Self.request("now", .now(units: 1)), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(Self.key("now"), bolusId: 8, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markUnknown(Self.key("now"), now: Self.t0)
            #expect(r)
        }
        #expect(ledger.block == .unknownOutcome(since: Self.t0))
        #expect(ledger.block(for: Self.extendedShape) == .bolusInProgress)

        // An extended bolus whose outcome is unknown blocks a bolus all now, later part or not.
        var other = Self.extendedDelivering()
        do {
            let r = other.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
            #expect(r)
        }
        do {
            let r = other.markUnknown(Self.key("ext"), now: Self.t0)
            #expect(r)
        }
        #expect(other.block == .unknownOutcome(since: Self.t0))
        #expect(!(other.entry(Self.key("ext"))?.isInLaterPart ?? true))
    }

    @Test func theLaterPartIsMarkedOnlyForAnExtendedBolusThePumpIsDelivering() {
        var ledger = RemoteBolusLedger()
        do {
            let r = ledger.begin(Self.request("now", .now(units: 1)), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(Self.key("now"), bolusId: 3, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivering(Self.key("now"), now: Self.t0)
            #expect(r)
        }
        // A bolus all now has no later part.
        do {
            let r = ledger.markLaterPart(Self.key("now"), nowDelivered: 1, now: Self.t0)
            #expect(!r)
        }
        #expect(ledger.block == .bolusInProgress)

        var extended = RemoteBolusLedger()
        do {
            let r = extended.begin(Self.request("ext", Self.extendedShape), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = extended.markAccepted(Self.key("ext"), bolusId: 7, now: Self.t0)
            #expect(r)
        }
        // Not before the pump took InitiateBolus.
        do {
            let r = extended.markLaterPart(Self.key("ext"), nowDelivered: 0, now: Self.t0)
            #expect(!r)
        }
        do {
            let r = extended.markDelivering(Self.key("ext"), now: Self.t0)
            #expect(r)
        }
        // An amount that isn't a reading.
        do {
            let r = extended.markLaterPart(Self.key("ext"), nowDelivered: .nan, now: Self.t0)
            #expect(!r)
        }
        do {
            let r = extended.markLaterPart(Self.key("ext"), nowDelivered: -1, now: Self.t0)
            #expect(!r)
        }
        do {
            let r = extended.markLaterPart(Self.key("ext"), nowDelivered: 0.95, now: Self.t0)
            #expect(r)
        }
        // Once: the first reading stays.
        do {
            let r = extended.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
            #expect(!r)
        }
        #expect(extended.entry(Self.key("ext"))?.nowPartDeliveredUnits == 0.95)
    }

    @Test func aRestartTurnsBothUnknownAndKeepsTheNowPartsAmount() throws {
        var ledger = Self.extendedDelivering()
        do {
            let r = ledger.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.begin(Self.request("now", .now(units: 1)), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(Self.key("now"), bolusId: 8, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivering(Self.key("now"), now: Self.t0)
            #expect(r)
        }

        var restarted = try JSONDecoder().decode(RemoteBolusLedger.self, from: JSONEncoder().encode(ledger))
        #expect(restarted.entry(Self.key("ext"))?.nowPartDeliveredUnits == 1)
        do {
            let r = restarted.recoverAfterRestart(now: Self.t0.addingTimeInterval(600))
            #expect(r)
        }
        #expect(restarted.outcome(Self.key("ext"))?.isUnknown == true)
        #expect(restarted.outcome(Self.key("now"))?.isUnknown == true)
        // Nothing starts until the pump's records settle them or the user clears them.
        #expect(restarted.block != nil)
        #expect(restarted.laterParts.isEmpty)
        // The now part's amount stays for the records to settle the extended bolus with.
        #expect(restarted.entry(Self.key("ext"))?.nowPartDeliveredUnits == 1)
    }

    @Test func aSavedLedgerFromBeforeTheLaterPartReadsAsOneBolusAtATime() throws {
        // An entry saved without the later-part fields: in flight, it blocks every bolus.
        let ledger = Self.extendedDelivering()
        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as? [String: Any])
        var entries = try #require(json["entries"] as? [[String: Any]])
        entries[0].removeValue(forKey: "laterPartSince")
        entries[0].removeValue(forKey: "nowPartDeliveredUnits")
        json["entries"] = entries
        let old = try JSONDecoder().decode(
            RemoteBolusLedger.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.entry(Self.key("ext"))?.laterPartSince == nil)
        #expect(old.block == .bolusInProgress)
    }

    @Test func aLedgerOfBolusesAllNowKeepsOneAtATime() {
        // Every t:slim bolus is all now: the per-shape block is the old block.
        var ledger = RemoteBolusLedger()
        do {
            let r = ledger.begin(Self.request("a", .now(units: 1)), now: Self.t0)
            #expect(r == .proceed)
        }
        do {
            let r = ledger.markAccepted(Self.key("a"), bolusId: 1, now: Self.t0)
            #expect(r)
        }
        do {
            let r = ledger.markDelivering(Self.key("a"), now: Self.t0)
            #expect(r)
        }
        #expect(ledger.block == .bolusInProgress)
        #expect(ledger.block(for: .now(units: 2)) == .bolusInProgress)
        do {
            let r = ledger.begin(Self.request("b", .now(units: 1)), now: Self.t0)
            #expect(r == .blocked(.bolusInProgress))
        }
        #expect(ledger.laterParts.isEmpty && !ledger.extendedInFlight)
    }

    // MARK: - The durable ledger

    @Test func theLaterPartAllowsABolusOnlyOnceItIsSaved() async throws {
        final class FailingAfter: RemoteBolusLedgerPersisting, @unchecked Sendable {
            struct Injected: Error {}
            var failing = false
            var saved: RemoteBolusLedger?
            func loadOutcome() -> RemoteBolusLedgerStore.LoadOutcome {
                .init(ledger: RemoteBolusLedger(), failedClosed: false)
            }
            func save(_ ledger: RemoteBolusLedger) throws {
                if failing { throw Injected() }
                saved = ledger
            }
        }
        let store = FailingAfter()
        let durable = DurableBolusLedger(store: store, now: Self.t0)
        #expect(try await durable.begin(Self.request("ext", Self.extendedShape), now: Self.t0) == .proceed)
        #expect(try await durable.markAccepted(Self.key("ext"), bolusId: 7, now: Self.t0))
        #expect(try await durable.markDelivering(Self.key("ext"), now: Self.t0))

        store.failing = true
        await #expect(throws: LedgerNotSaved.self) {
            try await durable.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0)
        }
        // Not saved, so not applied: the extended bolus still blocks, and a restart can't forget the mark.
        #expect(await durable.block == .bolusInProgress)
        #expect(await durable.ledger.laterParts.isEmpty)

        store.failing = false
        #expect(try await durable.markLaterPart(Self.key("ext"), nowDelivered: 1, now: Self.t0))
        #expect(await durable.block == nil)
        #expect(await durable.block(for: Self.extendedShape) == .bolusInProgress)
        #expect(store.saved?.laterParts.map(\.key) == [Self.key("ext")])
        #expect(try await durable.begin(Self.request("now", .now(units: 1)), now: Self.t0) == .proceed)
        #expect(
            try await durable.begin(Self.request("ext2", Self.extendedShape), now: Self.t0)
                == .blocked(.bolusInProgress))
    }

    // MARK: - The composer

    private func mobi<T>(_ body: () throws -> T) rethrows -> T { try F.$under.withValue(.mobi, operation: body) }

    @Test func noSecondExtendedBolusIsOfferedOrComposed() throws {
        try mobi {
            var context = F.context()
            context.extendedBolusRunning = true
            let extended = PhoneDoseEntry(id: "phone-1", amount: .units(6), extended: .initial)
            #expect(
                DoseComposer.composePhone(extended, context: context).refusal
                    == .extendedBolus(.extendedBolusRunning))
            let allNow = try #require(
                DoseComposer.composePhone(PhoneDoseEntry(id: "phone-1", amount: .units(6)), context: context).dose)
            #expect(allNow.request.shape == .now(units: 6))
            #expect(DoseComposer.extendedOffer(for: allNow, context: context) == nil)
            // With none running the offer is back.
            #expect(DoseComposer.extendedOffer(for: allNow, context: F.context()) != nil)
        }
    }

    @Test func theDoseCarriesWhenItsIOBWasRead() throws {
        let dose = try #require(
            DoseComposer.composePhoneCorrecting(F.phone(F.cgmDose()), context: F.context()).dose)
        let reading = try #require(F.context().pump.insulinOnBoard)
        #expect(dose.calculatorIOBUnits != nil)
        #expect(dose.calculatorIOBReadAt == reading.receivedAt)
    }

    @Test func theIOBTimeIsTheReadingThatGaveIt() {
        // The two readings disagree: the time is the larger one's, which the dose's IOB is.
        var pump = F.pump()
        pump.insulinOnBoard = F.observed(0.5, age: 30)
        pump.bolusCalculator = F.observed(F.settings(reportedIOB: 1.0), age: 2)
        let calculatorLarger = CalculatorInputs(context: F.context(pump: pump))
        #expect(calculatorLarger.insulinOnBoardReadingsDisagree)
        #expect(calculatorLarger.calculatorInsulinOnBoardUnits == 1.0)
        #expect(calculatorLarger.calculatorInsulinOnBoardReadAt == F.now.addingTimeInterval(-2))

        pump.insulinOnBoard = F.observed(1.0, age: 2)
        pump.bolusCalculator = F.observed(F.settings(reportedIOB: 0.5), age: 30)
        let readingLarger = CalculatorInputs(context: F.context(pump: pump))
        #expect(readingLarger.calculatorInsulinOnBoardUnits == 1.0)
        #expect(readingLarger.calculatorInsulinOnBoardReadAt == F.now.addingTimeInterval(-2))
    }
}
