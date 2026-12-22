import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The time zone the session reads, changeable while it runs.
final class Zone: @unchecked Sendable {
    private let lock = NSLock()
    private var zone: TimeZone
    init(_ secondsFromGMT: Int) { zone = TimeZone(secondsFromGMT: secondsFromGMT)! }
    var current: TimeZone { lock.withLock { zone } }
    func set(_ secondsFromGMT: Int) { lock.withLock { zone = TimeZone(secondsFromGMT: secondsFromGMT)! } }
}

/// A Mobi's clock follows the phone's local time, time zone changes included: never while a bolus goes or an
/// outcome is unsettled, the pump's log synced first, the change announced and logged. A t:slim's clock is
/// never written.
@MainActor
@Suite struct MobiClockTests {
    /// Los Angeles in winter.
    static let offset = -8 * 3600

    /// The phone's local time now on the pump's scale.
    static func phoneLocal(_ rig: Rig, zone: Int = offset) -> UInt32 {
        UInt32(rig.clock.date.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch)) &+ UInt32(bitPattern: Int32(zone))
    }

    static let allowed = AccessPolicy.AccessContext(
        phoneReadOnly: false, remotesReadOnly: false, capabilities: .unknown)

    /// A rig whose pump's clock is `behind` seconds behind the phone's local time, its access told unless `access`
    /// is nil.
    func rig(
        _ model: TestPump = .mobi, behind: Int64, zone: Zone = Zone(offset),
        access: AccessPolicy.AccessContext? = allowed, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }
    ) async -> Rig {
        var configuration = PumpSession.Configuration()
        configuration.timeZone = { zone.current }
        let rig = Rig(
            model: model,
            configure: {
                $0.unsupportedReads = []
                configure($0)
            }, configuration: configuration)
        let local = Int64(Self.phoneLocal(rig))
        rig.pump.wallClockAtStart = UInt32(truncatingIfNeeded: local - behind)
        if let access { await rig.session.updateAccess(access) }
        await rig.startHeld()
        return rig
    }

    func changes(_ rig: Rig) async -> [PumpClockChange] {
        await rig.log.events.compactMap {
            if case .pumpClockSet(let change) = $0 { return change }
            return nil
        }
    }

    /// An hour behind: set to the phone's local time, with the change announced and in the logbook.
    @Test func aMobisClockFollowsThePhone() async throws {
        let rig = await rig(behind: 3600)
        await rig.run(for: 30, step: 1)
        let set = try #require(rig.pump.clockSetTo.first)
        #expect(abs(Int64(set) - Int64(Self.phoneLocal(rig))) < 40)
        #expect(rig.pump.clockSetTo.count == 1)
        let change = try #require(await changes(rig).first)
        #expect(abs(change.movedBySeconds - 3600) < 10)
        #expect(change.notice == "faBolus set the pump's clock to this phone's time. Moved forward 1 h.")
        let entry = try #require(await rig.session.historyEvents.first { $0.category == .clock })
        #expect(entry.title == "Pump clock set" && entry.detail == "Moved forward 1 h")
        #expect(entry.id > PumpSession.clockChangeEventBase)
        // In step now: nothing more is written.
        await rig.run(for: 120, step: 5)
        #expect(rig.pump.clockSetTo.count == 1)
    }

    /// Ahead: set back.
    @Test func aClockAheadIsSetBack() async throws {
        let rig = await rig(behind: -2 * 3600 - 5 * 60)
        await rig.run(for: 30, step: 1)
        let change = try #require(await changes(rig).first)
        #expect(change.movement == "Moved back 2 h 5 min")
    }

    /// Within the tolerance, nothing is written.
    @Test func aClockWithinAMinuteIsLeft() async {
        let rig = await rig(behind: 30)
        await rig.run(for: 60, step: 2)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
    }

    /// The phone moves to another time zone: the pump follows.
    @Test func aTimeZoneChangeMovesThePumpsClock() async throws {
        let zone = Zone(Self.offset)
        let rig = await rig(behind: 0, zone: zone)
        await rig.run(for: 30, step: 1)
        #expect(rig.pump.clockSetTo.isEmpty)
        zone.set(-5 * 3600)
        await rig.run(for: 30, step: 1)
        let change = try #require(await changes(rig).first)
        #expect(abs(change.movedBySeconds - 3 * 3600) < 10)
    }

    /// Until the app says its settings allow it, or with the phone read-only, nothing is written.
    @Test func noWriteWithoutTheAppsLeaveOrWhenReadOnly() async {
        let untold = await rig(behind: 3600, access: nil)
        await untold.run(for: 30, step: 1)
        #expect(untold.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)

        var readOnly = Self.allowed
        readOnly.phoneReadOnly = true
        let locked = await rig(behind: 3600, access: readOnly)
        await locked.run(for: 30, step: 1)
        #expect(locked.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
    }

    /// A bolus going holds the change back until it has ended.
    @Test func aBolusGoingHoldsTheChangeBack() async {
        let rig = await rig(behind: 0) { $0.deliveryMilliunitsPerSecond = 5 }
        _ = await rig.session.deliver(composed(1.0))
        rig.pump.wallClockAtStart &-= 3600
        await rig.run(for: 60, step: 1)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty, "not while the bolus goes")
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 20 * 60, step: 5)
        #expect(rig.pump.clockSetTo.count == 1, "once it has ended")
    }

    /// An extended bolus's later part, which blocks no bolus all now, holds the change back too, until it ends.
    @Test func anExtendedBolussLaterPartHoldsTheChangeBack() async {
        let rig = await rig(behind: 0)
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 1, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        _ = await rig.session.deliver(dose)
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await rig.session.ledger.ledger.laterParts.count == 1)
        #expect(await rig.session.ledger.block == nil, "a later part blocks no bolus all now")
        rig.pump.wallClockAtStart &-= 3600
        await rig.run(for: 20 * 60, step: 5)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty, "not while the later part runs")
        await rig.run(for: 20 * 60, step: 5)
        #expect(await rig.session.ledger.ledger.laterParts.isEmpty)
        #expect(rig.pump.clockSetTo.count == 1, "once it has ended")
    }

    /// A pump back from shelf mode, its clock at 2008: every record it holds is synced and dated by the clock
    /// before the change, so none is placed in the present by the new one.
    @Test func recordsFromBeforeTheChangeKeepTheirTimes() async throws {
        // The phone's local time at the rig's start, less the 600 000 000 s the pump is behind, and 10 s.
        let at: UInt32 = 1_800_000_000 - 1_199_145_600 - 8 * 3600 - 600_000_000 + 10
        let rig = await rig(behind: 600_000_000) { pump in
            pump.appendHistory(
                typeId: 20, at: at,
                body: ScriptedPump.bolusCompletedBody(
                    bolusId: 7, completionStatus: 3, iob: 1, delivered: 1, requested: 1))
        }
        await rig.run(for: 60, step: 1)
        #expect(rig.pump.clockSetTo.count == 1)
        let boluses = await rig.sink.batches.flatMap(\.boluses)
        let bolus = try #require(boluses.first { $0.bolusId == 7 })
        // Recorded 10 s after the rig's start, by the pump's clock then: not near the present.
        #expect(abs(bolus.date.timeIntervalSince(rig.clock.date)) > 30)
        #expect(bolus.date < rig.clock.date)
    }

    /// The pump took the write and its reply was lost: the clock is read at once, and what moved is announced.
    @Test func anUnansweredWriteIsSettledByReadingTheClock() async throws {
        let rig = await rig(behind: 3600) { pump in
            pump.nextAnswers[MessageKey(ChangeTimeDateRequest.self)] = [.actedWithoutReply]
        }
        await rig.run(for: 120, step: 2)
        #expect(rig.pump.clockSetTo.count == 1)
        let arrivals = rig.pump.arrivals
        let write = try #require(arrivals.firstIndex { $0.opCode == ChangeTimeDateRequest.props.opCode })
        #expect(arrivals.dropFirst(write + 1).first?.opCode == TimeSinceResetRequest.props.opCode)
        let change = try #require(await changes(rig).first)
        #expect(abs(change.movedBySeconds - 3600) < 90)
    }

    /// A signed request queued while the write waits for its answer goes only after a read of the clock: the
    /// clock is unsure from the moment the write's outcome is handled, before the next job is sent.
    @Test func aSignedRequestQueuedBehindTheWriteWaitsForTheClockRead() async throws {
        let rig = await rig(behind: 3600) { pump in
            pump.nextAnswers[MessageKey(ChangeTimeDateRequest.self)] = [.actedWithoutReply]
        }
        let session = rig.session
        await rig.run(for: 1)
        for _ in 0..<30 where rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty { await rig.run(for: 1) }
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).count == 1)
        let request = try #require(DismissNotificationRequest(kind: .alert, notificationId: 7))
        let dismiss = Task {
            await session.exchange(request, allowing: .benign, priority: .user)
        }
        await rig.run(for: 90, step: 2)
        _ = await rig.value(of: dismiss)
        let arrivals = rig.pump.arrivals
        let write = try #require(arrivals.firstIndex { $0.opCode == ChangeTimeDateRequest.props.opCode })
        let after = Array(arrivals.dropFirst(write + 1))
        let clockRead = after.firstIndex { $0.opCode == TimeSinceResetRequest.props.opCode }
        let signed = after.firstIndex { $0.opCode == DismissNotificationRequest.props.opCode }
        #expect(clockRead != nil && signed != nil)
        if let clockRead, let signed { #expect(clockRead < signed) }
    }

    /// The pump takes the write but the clock read after it is lost: the clock stays unsure, and no history is
    /// placed until a read of it comes back, so no record is dated by the clock as it was before the change.
    @Test func historyWaitsForTheClockReadAfterAWrite() async throws {
        let rig = await rig(behind: 3600) { pump in
            pump.nextAnswers[MessageKey(ChangeTimeDateRequest.self)] = [.late(seconds: 5)]
        }
        await rig.run(for: 1)
        for _ in 0..<30 where rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty { await rig.run(for: 1) }
        rig.pump.answers[MessageKey(TimeSinceResetRequest.self)] = .silent
        await rig.run(for: 90, step: 2)
        #expect(rig.pump.clockSetTo.count == 1)
        #expect(await rig.session.pumpClockUnsure)
        let session = rig.session
        let pagesBefore = rig.pump.arrivals(of: HistoryLogRequest.self).count
        // Each sync waits out the silent clock read, the ones the session queued itself before this one.
        _ = await rig.run(upTo: 600, step: 5) { await session.syncHistory() }
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).count == pagesBefore)

        rig.pump.answers[MessageKey(TimeSinceResetRequest.self)] = nil
        _ = await rig.run(upTo: 300, step: 2) { await session.syncHistory() }
        #expect(!(await rig.session.pumpClockUnsure))
        #expect(rig.pump.arrivals(of: HistoryLogRequest.self).count > pagesBefore)
    }

    /// No bolus starts while the clock is being set: one asked for while the write waits for its answer is
    /// refused with nothing recorded or sent.
    @Test func noBolusStartsWhileTheClockIsBeingSet() async {
        let rig = await rig(behind: 3600) { pump in
            pump.answers[MessageKey(ChangeTimeDateRequest.self)] = .silent
        }
        await rig.run(for: 1)
        for _ in 0..<30 where rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty { await rig.run(for: 1) }
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).count == 1)
        #expect(await rig.session.deliver(composed(1.0)) == .notStarted(.pumpBusy))
        #expect(rig.pump.arrivals(of: InitiateBolusRequest.self).isEmpty)
    }

    /// An extended bolus's later part the pump runs, started where the phone didn't see it and with its notice
    /// lost, holds the clock: the pump is asked whether it runs a bolus right before the write.
    @Test func theClockWaitsForALaterPartThePhoneHasNotSeen() async {
        let rig = await rig(behind: 0)
        rig.pump.raisesNotices = false
        rig.pump.startExtended(id: 50, milliunits: 2000, seconds: 3600)
        rig.pump.wallClockAtStart &-= 3600
        await rig.run(for: 120, step: 2)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
        #expect(!rig.pump.arrivals(of: ExtendedBolusStatusRequest.self).isEmpty)
    }

    /// While the clock is unsure, the next signed request is preceded by a read of the clock: without it, its
    /// signed reply could read as stale against the clock the link expects.
    @Test func anUnsureClockIsReadBeforeAnythingSigned() async throws {
        let request = try #require(DismissNotificationRequest(kind: .alert, notificationId: 7))
        let rig = await rig(behind: 0)
        await rig.session.markClockUnsure()
        let before = rig.pump.arrivals.count
        let session = rig.session
        _ = await rig.run(upTo: 60) {
            await session.exchange(request, allowing: .benign, priority: .user)
        }
        let after = Array(rig.pump.arrivals.dropFirst(before))
        let clockRead = after.firstIndex { $0.opCode == TimeSinceResetRequest.props.opCode }
        let dismiss = after.firstIndex { $0.opCode == DismissNotificationRequest.props.opCode }
        #expect(clockRead != nil && dismiss != nil)
        if let clockRead, let dismiss { #expect(clockRead < dismiss) }
        #expect(!(await rig.session.pumpClockUnsure))
    }

    /// A clock read that doesn't come back lets the next signed request go: a cancel mustn't wait behind read
    /// after read.
    @Test func aMissedClockReadLetsTheSignedRequestGo() async throws {
        let request = try #require(DismissNotificationRequest(kind: .alert, notificationId: 7))
        let rig = await rig(behind: 0)
        await rig.session.markClockUnsure()
        rig.pump.nextAnswers[MessageKey(TimeSinceResetRequest.self)] = [.silent]
        let session = rig.session
        let result = await rig.run(upTo: 150, step: 2) {
            await session.exchange(request, allowing: .benign, priority: .user)
        }
        if case .reply = result {
        } else {
            Issue.record("expected the dismiss answered, got \(String(describing: result))")
        }
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count >= 1)
    }

    /// An unknown outcome the user cleared in the app doesn't stop the clock following the phone.
    @Test func aClearedUnknownOutcomeDoesNotHoldTheClock() async throws {
        let rig = await rig(behind: 0)
        let request = composed(1.0).request
        _ = try await rig.ledger.begin(request, now: rig.clock.date)
        _ = try await rig.ledger.markAccepted(request.ledgerKey, bolusId: 9, pumpKey: "mobi", now: rig.clock.date)
        _ = try await rig.ledger.markUnknown(request.ledgerKey, now: rig.clock.date)
        rig.pump.wallClockAtStart &-= 3600
        await rig.run(for: 30, step: 1)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty, "not while it is unknown and uncleared")
        _ = try await rig.ledger.confirmOnPump(request.ledgerKey, now: rig.clock.date)
        await rig.run(for: 6 * 60, step: 5)
        #expect(rig.pump.clockSetTo.count == 1)
    }

    /// A t:slim's clock is never written, however far off.
    @Test func aTslimsClockIsNeverWritten() async {
        let rig = await rig(.tslim, behind: 3600)
        await rig.run(for: 60, step: 2)
        #expect(rig.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
    }
}
