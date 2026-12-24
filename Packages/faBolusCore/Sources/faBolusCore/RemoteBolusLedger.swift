import Foundation

/// Why a new bolus can't start. Ordered by precedence: the first one that applies is the one shown.
public enum BolusBlock: Sendable, Hashable {
    /// There is no durable place to record a bolus before sending it.
    case noDurableStore
    /// The ledger file exists but can't be read, so it may be hiding an unknown outcome.
    case ledgerUnreadable
    /// A bolus outcome couldn't be saved. Until it is, a restart would forget it.
    case outcomeNotSaved
    /// Another bolus is being worked on. This is what keeps a phone and a watch request from both
    /// delivering.
    case bolusInProgress
    /// An earlier bolus's outcome is unknown. Cleared by pump history or by the user confirming
    /// on the pump.
    case unknownOutcome(since: Date)
    /// The pump was another device's until now, which may have bolused: the pump's own records haven't been read
    /// since (`RemoteBolusLedger.tookPump`).
    case recordsNotRead

    /// The message, in the words for a pump with its own screen.
    public var userMessage: String { userMessage(.ownScreen) }

    /// The message, in `wording`'s words for the pump.
    public func userMessage(_ wording: PumpWording) -> String {
        switch self {
        case .noDurableStore:
            return "Delivery is locked: no durable safety store is available on this device. Delivery stays "
                + "disabled until a storage location can be created."
        case .ledgerUnreadable:
            return wording.ledgerUnreadable
        case .outcomeNotSaved:
            return wording.outcomeNotSaved
        case .bolusInProgress:
            return "A bolus is already being delivered — wait for it to finish before sending another."
        case .unknownOutcome:
            return wording.unknownOutcomeBlock
        case .recordsNotRead:
            return
                "The pump was with the watch until now. Bolusing resumes once faBolus has read the pump's last bolus."
        }
    }
}

/// A bolus that went in, or may have, as the pump numbers it. Two devices tell each other of their last one when the
/// pump moves between them.
public struct GivenBolus: Sendable, Hashable, Codable {
    /// The pump that numbered it (`RemoteBolusLedger.Entry.pumpKey`).
    public let pumpKey: String
    public let bolusId: Int
    /// The pump's clock when it gave its permission.
    public let pumpClock: UInt32
    public init(pumpKey: String, bolusId: Int, pumpClock: UInt32) {
        self.pumpKey = pumpKey
        self.bolusId = bolusId
        self.pumpClock = pumpClock
    }
}

/// The durable record of every bolus request and its `BolusOutcome`.
///
/// It does three jobs:
/// - **Each request delivers at most once.** Remotes resend a message after a reconnect or a
///   retry, so a request is keyed by who sent it and its request ID, above any transport. A repeat
///   gets the first request's outcome back, never a second dose. A remote request refused before it
///   became an entry is kept as a `RemoteRefusal`, so its repeat gets the same refusal.
/// - **One bolus at a time,** with one exception. While one request is in flight every other request is
///   refused, whichever surface it came from. The exception is a pump that runs an extended bolus: once its
///   now part has ended and only its later part runs (`markLaterPart`), a bolus all now may start alongside
///   it, and each keeps its own outcome. That a Mobi takes the second bolus is expected, not confirmed on
///   one. A second extended bolus is still refused.
/// - **An unknown outcome blocks new boluses** until pump history settles it or the user confirms
///   on the pump. The ledger is persisted after each transition (`DurableBolusLedger`), so the block
///   survives a restart, and a restart turns anything left in flight into `unknown`.
///
/// A value type with no I/O, so every rule here is tested without a file system.
public struct RemoteBolusLedger: Sendable, Codable {
    /// Who asked, and the request's ID.
    public struct Key: Sendable, Hashable, Codable {
        public let peerId: String
        public let requestId: String
        public init(peerId: String, requestId: String) {
            self.peerId = peerId
            self.requestId = requestId
        }
    }

    /// One request and where it stands.
    public struct Entry: Sendable, Hashable, Codable {
        public let request: DoseRequest
        public fileprivate(set) var outcome: BolusOutcome
        /// When `outcome` last changed.
        public fileprivate(set) var updatedAt: Date
        /// The pump's bolus ID, once the pump has assigned one. History is searched by it.
        public fileprivate(set) var bolusId: Int?
        /// The identity of the pump that assigned `bolusId`, so a later pump's history is never used to
        /// settle it. `nil` when unknown.
        public fileprivate(set) var pumpKey: String?
        /// The pump's own clock (its seconds since 2008, as its history is stamped) when it granted
        /// permission. A history search must reach back past it before it may conclude the bolus never
        /// happened. `nil` when it wasn't known.
        public fileprivate(set) var pumpClockAtAcceptance: UInt32?
        /// The dose's correction used a stale glucose reading the user chose to include. An audit
        /// record only; it plays no part in any decision.
        public fileprivate(set) var usedIncludedStaleBG: Bool
        /// When the user confirmed an unknown outcome on the pump. The outcome stays `unknown`, because
        /// the app still doesn't know how much went in, but it no longer blocks; history can still
        /// settle it later.
        public fileprivate(set) var confirmedOnPumpAt: Date?
        /// An extended bolus whose now part has ended, with only its later part left running: when the session
        /// saw that. A bolus all now may then start alongside it (`block(for:)`). `nil` for any other bolus, and
        /// for one whose now part hasn't ended or whose now amount wasn't read.
        public fileprivate(set) var laterPartSince: Date?
        /// What the now part of an extended bolus delivered, from the pump's last-bolus record when the now
        /// part ended. Kept because that record holds one bolus all now at a time: a bolus started during the
        /// later part takes its place, and then only this says what the now part delivered.
        public fileprivate(set) var nowPartDeliveredUnits: Double?
        /// A watch that holds the pump gives it (`follow`), and only its record says how that went.
        public fileprivate(set) var givenByWatch: Bool?
        /// Which of the watch's records was there when it was asked, by the watch's number for it. `nil` when it hadn't said.
        public fileprivate(set) var watchRecord: UInt32?
        /// Something that could deliver insulin may have been sent: the pump granted permission, which
        /// is the only way a bolus ID is recorded.
        public var reachedPump: Bool { bolusId != nil }

        public var key: Key { request.ledgerKey }

        /// This entry stops a new bolus from starting.
        public var blocksNewBolus: Bool {
            outcome.isInFlight || (outcome.isUnknown && confirmedOnPumpAt == nil)
        }

        /// An extended bolus still being delivered whose now part has ended: only its later part runs.
        public var isInLaterPart: Bool { laterPartSince != nil && outcome.isInFlight }

        /// The pump may still be delivering this bolus: in flight, or unknown, not confirmed or cleared, and
        /// recent enough to run by its own times (`unknownMayRunFor`, and an extended bolus's duration on top).
        public func mayStillRun(now: Date) -> Bool {
            if outcome.isInFlight { return true }
            guard case .unknown(let since) = outcome, confirmedOnPumpAt == nil else { return false }
            var runs = RemoteBolusLedger.unknownMayRunFor
            if case .extended(_, _, let duration) = request.shape { runs += duration }
            return now.timeIntervalSince(since) <= runs
        }

        /// This entry stops a new bolus of `shape` from starting. An extended bolus in its later part stops
        /// only another extended bolus.
        public func blocksNewBolus(_ shape: DoseRequest.Shape) -> Bool {
            guard blocksNewBolus else { return false }
            if isInLaterPart, case .now = shape { return false }
            return true
        }
    }

    /// What `begin` tells the caller to do.
    public enum Decision: Sendable, Hashable {
        /// A new request, now recorded as `requested`. The caller may go ahead.
        case proceed
        /// The same request is still being worked on, or its outcome is unknown. Don't deliver again.
        case duplicateInFlight
        /// The same request already has a final outcome. Report it; don't deliver again.
        case replay(BolusOutcome)
        /// The request ID was reused with different dose parameters. Refuse.
        case conflict
        /// A new bolus can't start now.
        case blocked(BolusBlock)
    }

    private var entries: [Key: Entry] = [:]
    /// Oldest first.
    private var order: [Key] = []
    private let cap: Int

    /// A remote request refused before it became an entry: too old, blocked, a bad amount, or cancelled
    /// before it arrived. Kept so its resend, after a restart too, gets the same refusal rather than a
    /// second attempt at a dose. Never blocks a new bolus.
    public struct RemoteRefusal: Sendable, Hashable, Codable {
        public let key: Key
        /// What the remote was told.
        public let reason: String
        /// What the remote may confirm to send the dose again; `nil` (as in a refusal saved before there
        /// were any) is none.
        public let confirmations: [DoseConfirmation.Kind]?
        public internal(set) var refusedAt: Date
    }

    /// The pump was another device's until now, and its own records haven't been read since: no bolus starts.
    public private(set) var awaitsPumpRecords = false
    /// The last bolus that the other device said it gave.
    public private(set) var otherGave: GivenBolus?

    private var remoteRefusals: [Key: RemoteRefusal] = [:]
    /// Oldest first.
    private var refusalOrder: [Key] = []

    /// How many refusals are kept beyond those still young enough to be resent.
    public static let remoteRefusalCap = 64
    /// A refusal younger than this is never dropped: well past the longest a remote resends a request
    /// (its freshness limit), so a resend always finds it.
    public static let remoteRefusalKeepSec: TimeInterval = 10 * 60

    /// When each peer's dose content last went in or may have, so a remote that missed its outcome and
    /// recomposes the same dose under a new request ID can be stopped (`hasRecentlyDeliveredDuplicate`).
    /// It only needs to cover a seconds-scale window while the app runs, so it isn't persisted; the
    /// request ID is what protects across a restart.
    private var recentDeliveries: [String: Date] = [:]

    /// - Parameter cap: how many final entries are kept. Entries that block or may still change are
    ///   never evicted.
    public init(cap: Int = 256) { self.cap = max(1, cap) }

    // MARK: - Requests

    /// Record a new request, or recognize a repeat of one already recorded.
    ///
    /// A repeat is answered from its own entry first, so a remote that missed an outcome always gets
    /// it back, even while something else blocks new boluses.
    public mutating func begin(
        _ request: DoseRequest, usedIncludedStaleBG: Bool = false, byWatch: Bool = false, watchRecord: UInt32? = nil,
        now: Date = Date()
    ) -> Decision {
        let key = request.ledgerKey
        if let existing = entries[key] {
            if existing.request.doseKey != request.doseKey { return .conflict }
            return existing.outcome.isFinal ? .replay(existing.outcome) : .duplicateInFlight
        }
        if let block = block(for: request.shape) { return .blocked(block) }
        entries[key] = Entry(
            request: request, outcome: .requested, updatedAt: now, bolusId: nil, pumpKey: nil,
            pumpClockAtAcceptance: nil, usedIncludedStaleBG: usedIncludedStaleBG, confirmedOnPumpAt: nil,
            laterPartSince: nil, nowPartDeliveredUnits: nil, givenByWatch: byWatch ? true : nil,
            watchRecord: byWatch ? watchRecord : nil)
        order.append(key)
        evictIfNeeded()
        return .proceed
    }

    /// Why a new bolus all now can't start, from what the ledger itself holds: one in flight, or an unknown
    /// outcome nobody has confirmed. Storage problems are added by `DurableBolusLedger`. This is the block every
    /// surface shows, since a bolus all now is the one each can offer; an extended one asks `block(for:)`.
    public var block: BolusBlock? { block(for: .now(units: 0)) }

    /// Why a new bolus of `shape` can't start. An extended bolus in its later part blocks only another extended
    /// bolus (`Entry.blocksNewBolus(_:)`).
    public func block(for shape: DoseRequest.Shape) -> BolusBlock? {
        let blocking = order.compactMap { entries[$0] }.filter { $0.blocksNewBolus(shape) }
        if blocking.contains(where: { $0.outcome.isInFlight }) { return .bolusInProgress }
        let since = blocking.compactMap { entry -> Date? in
            if case .unknown(let since) = entry.outcome { return since }
            return nil
        }.min()
        return since.map { .unknownOutcome(since: $0) } ?? (awaitsPumpRecords ? .recordsNotRead : nil)
    }

    // MARK: - A pump that moves between devices

    /// The pump comes from another device. It may have bolused, so nothing starts before the pump's own records are
    /// read (`pumpRecordsRead`).
    public mutating func tookPump() { awaitsPumpRecords = true }

    /// The pump's records were read at least as far as `lastGiven`.
    public mutating func pumpRecordsRead() { awaitsPumpRecords = false }

    /// The other device's last bolus, as it says. Kept, since it may not be there to ask later.
    /// Returns whether it's news.
    public mutating func otherDeviceGave(_ bolus: GivenBolus) -> Bool {
        guard bolus != otherGave else { return false }
        otherGave = bolus
        return true
    }

    /// The last bolus this device gave with the pump `pumpKey`, or any pump: one that went in or may have.
    public func ownLastGiven(pumpKey: String? = nil) -> GivenBolus? {
        allEntries.compactMap { entry -> GivenBolus? in
            switch entry.outcome {
            case .delivering, .delivered, .stopped, .unknown: break
            case .requested, .accepted, .refused, .failed: return nil
            }
            guard let key = entry.pumpKey, let id = entry.bolusId, let clock = entry.pumpClockAtAcceptance,
                pumpKey == nil || pumpKey == key
            else { return nil }
            return GivenBolus(pumpKey: key, bolusId: id, pumpClock: clock)
        }.last
    }

    /// The last bolus known of the pump `pumpKey`, this device's or the other's.
    public func lastGiven(pumpKey: String) -> GivenBolus? {
        [ownLastGiven(pumpKey: pumpKey), otherGave.flatMap { $0.pumpKey == pumpKey ? $0 : nil }].compactMap { $0 }
            .max { $0.pumpClock < $1.pumpClock }
    }

    /// Takes over what `other` knows of the pump's coming and going: a ledger read again from its file keeps it.
    public mutating func keepPumpMoves(from other: RemoteBolusLedger) {
        if other.awaitsPumpRecords { awaitsPumpRecords = true }
        if let gave = other.otherGave { otherGave = gave }
    }

    // MARK: - Remote refusals

    /// Record that the remote request `key` was refused, before any entry, with what the remote was told.
    /// Returns whether it was recorded: a request with an entry is answered from it, and a second refusal
    /// keeps the first.
    @discardableResult
    public mutating func recordRemoteRefusal(
        _ key: Key, reason: String, confirmations: [DoseConfirmation.Kind] = [], now: Date = Date()
    ) -> Bool {
        guard entries[key] == nil, remoteRefusals[key] == nil else { return false }
        remoteRefusals[key] = RemoteRefusal(
            key: key, reason: reason, confirmations: confirmations.isEmpty ? nil : confirmations, refusedAt: now)
        refusalOrder.append(key)
        // Over the cap the oldest go, but never one a remote may still resend.
        while refusalOrder.count > Self.remoteRefusalCap, let oldest = refusalOrder.first,
            let refusal = remoteRefusals[oldest], now.timeIntervalSince(refusal.refusedAt) > Self.remoteRefusalKeepSec
        {
            refusalOrder.removeFirst()
            remoteRefusals[oldest] = nil
        }
        return true
    }

    /// The refusal recorded for `key`, if it was refused before any entry.
    public func remoteRefusal(_ key: Key) -> RemoteRefusal? { remoteRefusals[key] }

    /// Adds `other`'s refusals that this ledger doesn't hold, at their own times: a ledger read again from
    /// its file keeps the refusals made meanwhile in memory, so a late copy of a refused request is still
    /// refused rather than tried.
    public mutating func keepRemoteRefusals(from other: RemoteBolusLedger) {
        for key in other.refusalOrder {
            guard let refusal = other.remoteRefusals[key] else { continue }
            recordRemoteRefusal(
                key, reason: refusal.reason, confirmations: refusal.confirmations ?? [], now: refusal.refusedAt)
        }
    }

    // MARK: - Transitions
    //
    // Each returns whether it applied. A move `BolusOutcome.canMove(to:)` doesn't allow is ignored, so a
    // late, duplicated or out-of-order pump event can't rewrite an outcome.

    /// The pump granted permission and assigned `bolusId`. This is the durable point before
    /// InitiateBolus: the caller saves the ledger and sends InitiateBolus only if the save succeeds.
    ///
    /// - Parameter pumpKey: the connected pump's identity. The unpaired sentinel isn't recorded,
    ///   because two different unpaired pumps would compare equal.
    /// - Parameter pumpClock: the pump's clock when it granted permission (`Entry.pumpClockAtAcceptance`).
    @discardableResult
    public mutating func markAccepted(
        _ key: Key, bolusId: Int, pumpKey: String? = nil, pumpClock: UInt32? = nil, now: Date = Date()
    ) -> Bool {
        move(key, to: .accepted, now: now) { entry in
            entry.bolusId = bolusId
            entry.pumpClockAtAcceptance = pumpClock
            if let pumpKey, pumpKey != Self.unpairedPumpKeySentinel { entry.pumpKey = pumpKey }
        }
    }

    /// The pump accepted InitiateBolus.
    @discardableResult
    public mutating func markDelivering(_ key: Key, now: Date = Date()) -> Bool {
        move(key, to: .delivering, now: now)
    }

    /// An extended bolus being delivered has ended its now part, which delivered `nowDelivered` units, and only
    /// its later part runs. From here a bolus all now may start alongside it. Only for an extended bolus the
    /// pump is delivering, once; a non-finite or negative amount isn't a reading and is refused.
    @discardableResult
    public mutating func markLaterPart(_ key: Key, nowDelivered: Double, now: Date = Date()) -> Bool {
        guard nowDelivered.isFinite, nowDelivered >= 0, var entry = entries[key], entry.outcome == .delivering,
            entry.laterPartSince == nil, case .extended = entry.request.shape
        else { return false }
        entry.laterPartSince = now
        entry.nowPartDeliveredUnits = nowDelivered
        entries[key] = entry
        return true
    }

    /// How a bolus that the watch gives goes, by the watch's own record, which counts whatever this phone had made of
    /// it. An outcome that's final stays, and so does an unknown one until the watch knows.
    /// - Parameter bolus: the pump's number for it and the pump's clock then, once there is one.
    @discardableResult
    public mutating func follow(
        _ key: Key, _ outcome: BolusOutcome, bolus: GivenBolus?, nowPartDelivered: Double? = nil, now: Date = Date()
    ) -> Bool {
        guard var entry = entries[key], entry.givenByWatch == true, !entry.outcome.isFinal else { return false }
        let before = entry
        if let bolus, entry.bolusId == nil {
            entry.bolusId = bolus.bolusId
            entry.pumpKey = bolus.pumpKey
            entry.pumpClockAtAcceptance = bolus.pumpClock
        }
        if let nowPartDelivered, entry.laterPartSince == nil, case .extended = entry.request.shape {
            entry.laterPartSince = now
            entry.nowPartDeliveredUnits = nowPartDelivered
        }
        let steps: [BolusOutcome] = [.requested, .accepted, .delivering]
        let goesOn = steps.firstIndex(of: outcome).map { $0 > steps.firstIndex(of: entry.outcome) ?? steps.count }
        if goesOn ?? !(outcome.isUnknown && entry.outcome.isUnknown) {
            if Self.initiateWent(from: entry.outcome, to: outcome) {
                recentDeliveries[recencyKey(key.peerId, entry.request.doseKey)] = now
            }
            entry.outcome = outcome
            entry.updatedAt = now
        }
        entries[key] = entry
        return entry != before
    }

    /// The watch says that its record `watchRecord` never had this bolus. That means it was never given only when it is the
    /// record that was asked, nothing was ever heard of the bolus, and no newer one was asked for since (an old one makes
    /// room for new ones). Another watch, or one that lost its record, can't tell: then it's unknown.
    @discardableResult
    public mutating func markNotInWatch(_ key: Key, watchRecord: UInt32?, reason: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key], entry.givenByWatch == true, !entry.outcome.isFinal else { return false }
        let newest = order.last { entries[$0]?.givenByWatch == true }
        let isSure =
            watchRecord != nil && watchRecord != 0 && watchRecord == entry.watchRecord && !entry.reachedPump
            && entry.outcome != .accepted && entry.outcome != .delivering && newest == key
        return follow(key, isSure ? .failed(reason: reason) : .unknown(since: now), bolus: nil, now: now)
    }

    /// The app lost track after something that could deliver was sent.
    @discardableResult
    public mutating func markUnknown(_ key: Key, now: Date = Date()) -> Bool {
        move(key, to: .unknown(since: now), now: now)
    }

    /// The pump reported how much went in, in its completion reply. Below the requested amount this is
    /// `stopped`, otherwise `delivered`, including `stopped(delivered: 0, …)` for a bolus stopped before
    /// anything went in. A non-finite or negative amount isn't a reading, so it's ignored and the outcome
    /// stays where it was. An unknown outcome is settled only from history
    /// (`markDeliveredFromHistory`, `markAbsentFromHistory`).
    @discardableResult
    public mutating func markDelivered(_ key: Key, units: Double, now: Date = Date()) -> Bool {
        guard units.isFinite, units >= 0, let entry = entries[key], !entry.outcome.isUnknown else { return false }
        let outcome = BolusOutcome.settled(deliveredUnits: units, requestedUnits: entry.request.totalUnits)
        return move(key, to: outcome, now: now)
    }

    /// The history of the pump identified by `historyPumpKey` records this unknown bolus with the
    /// amount delivered. Refused when the entry was assigned by a different pump, whose bolus IDs this
    /// history doesn't speak for.
    @discardableResult
    public mutating func markDeliveredFromHistory(
        _ key: Key, units: Double, historyPumpKey: String, now: Date = Date()
    ) -> Bool {
        guard units.isFinite, units >= 0, let entry = entries[key], entry.outcome.isUnknown,
            Self.comparePumpKey(entry.pumpKey, to: historyPumpKey) != .mismatch
        else { return false }
        let outcome = BolusOutcome.settled(deliveredUnits: units, requestedUnits: entry.request.totalUnits)
        return move(key, to: outcome, now: now)
    }

    /// The pump refused, in an authenticated reply.
    @discardableResult
    public mutating func markRefused(_ key: Key, reason: String, now: Date = Date()) -> Bool {
        move(key, to: .refused(reason: reason), now: now)
    }

    /// Nothing was delivered, for a reason the caller knows for certain. From `accepted` this is only
    /// right when InitiateBolus was never sent. It never applies to an unknown outcome: only pump
    /// history can settle that (`markAbsentFromHistory`).
    @discardableResult
    public mutating func markFailed(_ key: Key, reason: String, now: Date = Date()) -> Bool {
        guard entries[key]?.outcome.isUnknown == false else { return false }
        return move(key, to: .failed(reason: reason), now: now)
    }

    /// The history of the pump identified by `historyPumpKey` shows there was no such bolus, so an
    /// unknown outcome delivered nothing. Only the pump that assigned the bolus ID can show that: a
    /// different pump's history never contains it, and an entry with no recorded identity can't be
    /// matched, so both are refused and only history with the amount or the user confirming on the
    /// pump can release them.
    @discardableResult
    public mutating func markAbsentFromHistory(_ key: Key, historyPumpKey: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key], entry.outcome.isUnknown,
            Self.comparePumpKey(entry.pumpKey, to: historyPumpKey) == .matches
        else { return false }
        return move(key, to: .failed(reason: Self.absentFromHistoryReason), now: now)
    }

    public static let absentFromHistoryReason = "Pump history shows this bolus was never delivered."

    /// The pump identified by `pumpKey` shows in its own status records that this unknown bolus never
    /// started: none is running, and its last bolus comes before this one on its bolus-id counter. The same
    /// guards as `markAbsentFromHistory`: only the pump that assigned the ID can say so.
    @discardableResult
    public mutating func markNeverStarted(_ key: Key, pumpKey: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key], entry.outcome.isUnknown,
            Self.comparePumpKey(entry.pumpKey, to: pumpKey) == .matches
        else { return false }
        return move(key, to: .failed(reason: Self.neverStartedReason), now: now)
    }

    public static let neverStartedReason = "The pump shows this bolus never started, so nothing was delivered."

    /// The user checked the pump and confirms an unknown outcome there. New boluses are no longer
    /// blocked by it. It stays `unknown`, and history can still settle it.
    @discardableResult
    public mutating func confirmOnPump(_ key: Key, now: Date = Date()) -> Bool {
        guard var entry = entries[key], entry.outcome.isUnknown, entry.confirmedOnPumpAt == nil else {
            return false
        }
        entry.confirmedOnPumpAt = now
        entries[key] = entry
        return true
    }

    /// Run once when a saved ledger is loaded. Nothing can be in flight in a new process:
    /// - a request that never reached the pump failed, because nothing that delivers was sent;
    /// - one that did is now `unknown`, dated from its last transition, and blocks new boluses.
    ///
    /// Returns whether anything changed, so the caller knows to save.
    @discardableResult
    public mutating func recoverAfterRestart(now: Date = Date()) -> Bool {
        var changed = false
        for key in order {
            guard let entry = entries[key], entry.outcome.isInFlight else { continue }
            // One that a watch was asked for may have reached it.
            if entry.outcome == .requested, entry.givenByWatch != true {
                move(key, to: .failed(reason: "The app stopped before sending the bolus to the pump."), now: now)
            } else {
                move(key, to: .unknown(since: entry.updatedAt), now: now)
            }
            changed = true
        }
        return changed
    }

    @discardableResult
    private mutating func move(
        _ key: Key, to next: BolusOutcome, now: Date, _ update: (inout Entry) -> Void = { _ in }
    ) -> Bool {
        guard var entry = entries[key], entry.outcome.canMove(to: next) else { return false }
        let initiateWent = Self.initiateWent(from: entry.outcome, to: next)
        entry.outcome = next
        entry.updatedAt = now
        update(&entry)
        entries[key] = entry
        if initiateWent { recentDeliveries[recencyKey(key.peerId, entry.request.doseKey)] = now }
        // No eviction here: only `begin` grows the ledger, and evicting on a move could drop the entry
        // that just became final while a remote may still resend it.
        return true
    }

    /// Whether a move from `previous` to `next` means InitiateBolus was handed to the pump, for the
    /// duplicate index: only then can the dose have gone in. A request given up after permission and before
    /// InitiateBolus (stopped by bit 31, cancelled before start, a clock read that failed, too long since
    /// confirming, not sent) fails from `accepted`, which `markFailed` allows only when InitiateBolus never
    /// went; one refused at permission is refused from `requested`. A refusal from `accepted` is the pump's
    /// answer to InitiateBolus, and "failed" from `unknown` settles on the absence of a record, which isn't
    /// knowing, so both still count.
    static func initiateWent(from previous: BolusOutcome, to next: BolusOutcome) -> Bool {
        switch next {
        case .unknown, .delivered, .stopped: return true
        case .refused: return previous == .accepted
        case .failed: return previous.isUnknown
        case .requested, .accepted, .delivering: return false
        }
    }

    // MARK: - Queries

    public func entry(_ key: Key) -> Entry? { entries[key] }

    public func outcome(_ key: Key) -> BolusOutcome? { entries[key]?.outcome }

    public func hasExistingEntry(_ key: Key) -> Bool { entries[key] != nil }

    /// Every entry, oldest first.
    public var allEntries: [Entry] { order.compactMap { entries[$0] } }

    /// Extended boluses still being delivered whose now part has ended, oldest first.
    public var laterParts: [Entry] { allEntries.filter(\.isInLaterPart) }

    /// How long after its outcome turned unknown a bolus all now may still be running, as long as the session
    /// follows one (`PumpSession.Config.deliveryTrackingLimit`); an extended bolus adds its duration.
    public static let unknownMayRunFor: TimeInterval = 30 * 60

    /// An extended bolus may still be running on the pump: in flight, or unknown but still within its own times
    /// (a link drop or a relaunch makes it unknown while its later part runs on). Two boluses may then be going.
    public func extendedMayBeRunning(now: Date) -> Bool {
        allEntries.contains {
            guard case .extended = $0.request.shape else { return false }
            return $0.mayStillRun(now: now)
        }
    }

    /// An extended bolus is being delivered (any part of it): a second one can't start.
    public var extendedInFlight: Bool {
        allEntries.contains {
            guard $0.outcome.isInFlight, case .extended = $0.request.shape else { return false }
            return true
        }
    }

    /// Unknown outcomes that still block, oldest first. These are what the user is asked to check.
    public var unresolved: [Entry] { allEntries.filter { $0.outcome.isUnknown && $0.confirmedOnPumpAt == nil } }

    /// Every unknown outcome, confirmed on the pump or not, oldest first. These are what pump history
    /// is searched for.
    public var unknownOutcomes: [Entry] { allEntries.filter { $0.outcome.isUnknown } }

    /// The final outcomes recorded for `peerId`, oldest first, for re-sending to a remote that may
    /// have missed them across a restart.
    public func finalOutcomes(peerId: String) -> [(requestId: String, outcome: BolusOutcome)] {
        allEntries.filter { $0.key.peerId == peerId && $0.outcome.isFinal }.map { ($0.key.requestId, $0.outcome) }
    }

    // MARK: - Dose-content duplicates

    /// How long `hasRecentlyDeliveredDuplicate` remembers a dose: the same window as a remote request's
    /// freshness limit, since both bound how long a remote's stale view of the phone is a double-dose
    /// risk.
    public static let recentDuplicateWindowSec: TimeInterval = RemoteRequestFreshness.maxAgeSec

    /// True when `peerId`'s dose `doseKey` went in, or may have, within `window` of `now`, whatever
    /// request ID it had. Scoped to one peer: the risk is a remote recomposing its own request after
    /// missing the outcome, not a coincidental match from another surface. `begin` doesn't consult it;
    /// the dose checks do, before `begin`, for a request with a new ID.
    public func hasRecentlyDeliveredDuplicate(
        peerId: String, doseKey: String, within window: TimeInterval = recentDuplicateWindowSec, now: Date = Date()
    ) -> Bool {
        guard let at = recentDeliveries[recencyKey(peerId, doseKey)] else { return false }
        return now.timeIntervalSince(at) <= window
    }

    private func recencyKey(_ peerId: String, _ doseKey: String) -> String { peerId + "\u{1F}" + doseKey }

    /// The phone's clock was set by `seconds` (back when negative): the recent-delivery and refusal stamps
    /// move with it, so the duplicate window and how long a refusal is kept stay the time that really passed
    /// (`DurableBolusLedger`).
    mutating func phoneClockSet(by seconds: TimeInterval) {
        for key in recentDeliveries.keys { recentDeliveries[key]?.addTimeInterval(seconds) }
        for key in remoteRefusals.keys { remoteRefusals[key]?.refusedAt.addTimeInterval(seconds) }
    }

    /// A stable fingerprint of the dose parameters. Rounded so float formatting can't make two equal
    /// doses differ.
    public static func doseKey(units: Double?, carbsGrams: Double?, bgMgdl: Int?) -> String {
        func f(_ d: Double?) -> String { d.map { String(format: "%.4f", $0) } ?? "-" }
        return "u:\(f(units))|c:\(f(carbsGrams))|bg:\(bgMgdl.map(String.init) ?? "-")"
    }

    // MARK: - Pump identity

    /// The identity a caller must not record: the "no peripheral yet" identity. Two different unpaired
    /// pumps would both produce it and compare equal.
    public static let unpairedPumpKeySentinel = "real|unpaired"

    /// How an entry's recorded pump compares with the pump connected now.
    public enum PumpKeyComparison: Sendable, Equatable {
        /// No identity was recorded.
        case grandfathered
        /// Same pump: its history may settle the entry.
        case matches
        /// A different pump: its history must never settle the entry, so only the user confirming on the
        /// pump that assigned it can release the block.
        case mismatch
    }

    public static func comparePumpKey(_ pumpKey: String?, to currentPumpIdentity: String) -> PumpKeyComparison {
        guard let pumpKey else { return .grandfathered }
        return pumpKey == currentPumpIdentity ? .matches : .mismatch
    }

    // MARK: - Reconciliation notification keys

    /// Prefix of the per-request reconciliation notification's dedupe key.
    public static let reconciliationDedupeKeyPrefix = "reconcile-"

    /// The dedupe key of the notification that announces this request's settled outcome. One per
    /// request, so a later notice about the same request replaces it.
    public static func reconciliationDedupeKey(peerId: String, requestId: String) -> String {
        "\(reconciliationDedupeKeyPrefix)\(peerId)-\(requestId)"
    }

    /// The fixed key for the notice shown when the ledger can't be read, which has no request to name.
    /// Fixed, so repeated launches with an unreadable ledger replace one notice instead of stacking.
    public static let unreadableLedgerReconciliationDedupeKey = "\(reconciliationDedupeKeyPrefix)ledger-unreadable"

    // MARK: - Eviction

    private mutating func evictIfNeeded() {
        while order.count > cap {
            guard let index = order.firstIndex(where: { entries[$0].map(Self.isEvictable) ?? true }) else { break }
            entries.removeValue(forKey: order.remove(at: index))
        }
    }

    /// Only a final outcome may be dropped. Anything in flight or unknown still matters to a restart or
    /// to a history search.
    private static func isEvictable(_ entry: Entry) -> Bool { entry.outcome.isFinal }

    // MARK: - Codable

    /// The saved format. A file with any other version is treated as unreadable, so a format this build
    /// doesn't know can't be misread as an empty ledger.
    public static let formatVersion = 1

    private enum CodingKeys: String, CodingKey {
        case version, cap, entries, remoteRefusals, awaitsPumpRecords, otherGave
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version == Self.formatVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: c, debugDescription: "Unsupported ledger format \(version)")
        }
        cap = max(1, try c.decode(Int.self, forKey: .cap))
        for entry in try c.decode([Entry].self, forKey: .entries) {
            let key = entry.key
            guard entries[key] == nil else {
                throw DecodingError.dataCorruptedError(
                    forKey: .entries, in: c, debugDescription: "Duplicate ledger entry")
            }
            entries[key] = entry
            order.append(key)
        }
        // A file from before refusals were kept has none.
        for refusal in try c.decodeIfPresent([RemoteRefusal].self, forKey: .remoteRefusals) ?? [] {
            guard remoteRefusals[refusal.key] == nil else { continue }
            remoteRefusals[refusal.key] = refusal
            refusalOrder.append(refusal.key)
        }
        // A file from before the pump could move between devices never saw it move.
        awaitsPumpRecords = try c.decodeIfPresent(Bool.self, forKey: .awaitsPumpRecords) ?? false
        otherGave = try c.decodeIfPresent(GivenBolus.self, forKey: .otherGave)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.formatVersion, forKey: .version)
        try c.encode(cap, forKey: .cap)
        try c.encode(allEntries, forKey: .entries)
        try c.encode(refusalOrder.compactMap { remoteRefusals[$0] }, forKey: .remoteRefusals)
        if awaitsPumpRecords { try c.encode(true, forKey: .awaitsPumpRecords) }
        try c.encodeIfPresent(otherGave, forKey: .otherGave)
    }
}
