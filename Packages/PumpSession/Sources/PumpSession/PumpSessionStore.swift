import Foundation
import TandemLink
import TandemMessages
import faBolusCore

/// The paired pump, as stored with the pairing. A restored or retrieved reconnect has no advertisement,
/// so the model read from the advertised name at pairing is kept here and passed to the link.
public struct StoredPairing: Sendable, Equatable, Codable {
    public enum Scheme: String, Sendable, Codable {
        /// The 16-character code; every connection runs the challenge again.
        case legacy
        /// The 6-digit code; later connections use the derived secret.
        case jpake
    }

    public var peripheralID: UUID
    public var model: faBolusCore.PumpModel
    public var scheme: Scheme
    public var advertisedName: String?
    /// The pump unit (serial and firmware) seen on the first authenticated connection. A later
    /// connection to a different serial is refused: its history doesn't speak for this pairing's
    /// boluses, and its settings aren't the ones the user paired with.
    public var trustedSerial: UInt32?
    public var pairedAt: Date

    public init(
        peripheralID: UUID, model: faBolusCore.PumpModel, scheme: Scheme, advertisedName: String?,
        trustedSerial: UInt32? = nil, pairedAt: Date
    ) {
        self.peripheralID = peripheralID
        self.model = model
        self.scheme = scheme
        self.advertisedName = advertisedName
        self.trustedSerial = trustedSerial
        self.pairedAt = pairedAt
    }

    /// The ledger's name for this pump: its serial, once known. Bolus IDs are per pump, so history is
    /// used to settle a bolus only when it comes from the pump that assigned the ID.
    public var pumpKey: String? { trustedSerial.map { "tandem|\($0)" } }
}

/// Whether a pump acts on a remote clear (DismissNotification, op-184). Answering the request isn't enough:
/// some firmware may answer "cleared" and leave the alert showing, so it takes the alert read that follows a
/// clear to say.
public enum RemoteClearEvidence: String, Sendable, Equatable, Codable {
    /// The pump confirmed the clear and the alert was gone on the next read of its kind.
    case clears
    /// The pump confirmed the clear, but the alert was still there on that read.
    case doesNotClear
}

/// Everything the session persists apart from the pairing secret and the bolus ledger.
public struct PumpSessionRecord: Sendable, Equatable, Codable {
    public var pairing: StoredPairing?
    /// What this pump answers, per unit and firmware (TandemKit's support matrix). Kept with the pairing
    /// so an unsupported read is never sent to the same pump twice.
    public var support: SupportMatrix
    /// The history sequence numbers already held for the paired pump.
    public var coverage: HistoryCoverage
    public var lastHistorySync: Date?
    /// The remote-clear trial: whether each unit acted on the phone's clear, the latest observation winning;
    /// a unit not here is unknown. Per unit and firmware, like the support matrix, so a firmware update starts
    /// over. Used only while `RemoteClearing.knownClasses` has no answer for the unit's class.
    public var remoteClearTrials: [PumpUnit: RemoteClearEvidence]
    /// The unknown boluses from before the pump's history log restarted. The new log can't show they never
    /// started, so history never settles them as absent: they stay unknown until the pump confirms them.
    public var beforeHistoryRestart: Set<RemoteBolusLedger.Key>
    /// How many times the pump's log has been searched for each unknown bolus, across launches. Past
    /// `PumpSession.Configuration.reconcileSearchesPerEntry` it isn't searched again: history the phone
    /// fetches anyway can still settle it, and otherwise it stays unknown for the user to confirm.
    public var historySearches: [RemoteBolusLedger.Key: Int] = [:]
    /// The active insulin delivery profile last read from each unit, so a reconnect reads ProfileStatus
    /// alone when the profile hasn't changed. Per unit and firmware, like the support matrix.
    public var profiles: [PumpUnit: CachedProfile] = [:]
    /// How many times faBolus has set this pairing's pump clock: each change's logbook entry takes the next
    /// number above `PumpSession.clockChangeEventBase`.
    public var clockChanges: UInt32 = 0
    /// How many logbook entries faBolus has made for Exercise or Sleep following a Focus: each takes the next
    /// number above `PumpSession.focusEntryEventBase`.
    public var focusEntries: UInt32 = 0
    /// How far the pump's whole log has been read for its copy (`PumpSession.readWholeLogAgain`); nil when it isn't, or
    /// once it was. Apart from `coverage`, which it never touches.
    public var wholeLog: WholeLogRead?
    /// The last such read ended without some records, which the pump didn't send however often it was asked.
    public var wholeLogLacksRecords = false
    /// How far a read of the log back to a date has come (`PumpSession.readBack`); nil when none was asked for.
    public var readBack: LogReadBack?

    public init(
        pairing: StoredPairing? = nil, support: SupportMatrix = SupportMatrix(),
        coverage: HistoryCoverage = HistoryCoverage(), lastHistorySync: Date? = nil,
        remoteClearTrials: [PumpUnit: RemoteClearEvidence] = [:], beforeHistoryRestart: Set<RemoteBolusLedger.Key> = []
    ) {
        self.pairing = pairing
        self.support = support
        self.coverage = coverage
        self.lastHistorySync = lastHistorySync
        self.remoteClearTrials = remoteClearTrials
        self.beforeHistoryRestart = beforeHistoryRestart
    }

    private enum CodingKeys: String, CodingKey {
        case pairing, support, coverage, lastHistorySync, remoteClearTrials, beforeHistoryRestart, historySearches
        case profiles, clockChanges, focusEntries, wholeLog, wholeLogLacksRecords, readBack
    }

    /// A record saved before `remoteClearTrials` existed reads as unknown for every unit, one saved before
    /// `beforeHistoryRestart` as no restart seen, one saved before `historySearches` as no search yet, and
    /// one saved before `profiles` as no profile read, one saved before `clockChanges` or `focusEntries` as none.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pairing = try c.decodeIfPresent(StoredPairing.self, forKey: .pairing)
        support = try c.decode(SupportMatrix.self, forKey: .support)
        coverage = try c.decode(HistoryCoverage.self, forKey: .coverage)
        lastHistorySync = try c.decodeIfPresent(Date.self, forKey: .lastHistorySync)
        remoteClearTrials =
            try c.decodeIfPresent([PumpUnit: RemoteClearEvidence].self, forKey: .remoteClearTrials) ?? [:]
        beforeHistoryRestart =
            try c.decodeIfPresent(Set<RemoteBolusLedger.Key>.self, forKey: .beforeHistoryRestart) ?? []
        historySearches =
            try c.decodeIfPresent([RemoteBolusLedger.Key: Int].self, forKey: .historySearches) ?? [:]
        // A kept profile that no longer decodes is read again, never a reason to lose the pairing.
        profiles = (try? c.decodeIfPresent([PumpUnit: CachedProfile].self, forKey: .profiles)) ?? [:]
        clockChanges = try c.decodeIfPresent(UInt32.self, forKey: .clockChanges) ?? 0
        focusEntries = try c.decodeIfPresent(UInt32.self, forKey: .focusEntries) ?? 0
        // Never a reason to lose the pairing.
        wholeLog = (try? c.decodeIfPresent(WholeLogRead.self, forKey: .wholeLog)) ?? nil
        wholeLogLacksRecords = try c.decodeIfPresent(Bool.self, forKey: .wholeLogLacksRecords) ?? false
        readBack = (try? c.decodeIfPresent(LogReadBack.self, forKey: .readBack)) ?? nil
    }
}

/// A read of the pump's older records, for the copy of its log or back to a date, which goes on across connections and launches.
public struct WholeLogRead: Codable, Equatable, Sendable {
    /// The records that came.
    public var received = HistoryCoverage()
    /// Those asked for twice on this pass and not sent.
    public var skipped = HistoryCoverage()
    /// The passes over what is missing that have ended.
    public var passes = 0
    /// The pump's battery fell to the pause level and hasn't yet climbed past the resume level.
    public var waitsForBattery = false

    public init() {}

    /// The newest records of the pump's log neither received nor given up on in this pass.
    func next(first: UInt32, last: UInt32) -> ClosedRange<UInt32>? {
        HistoryCoverage(ranges: received.ranges + skipped.ranges).missing(first: first, last: last).last
    }
}

/// Where the session keeps its record. A protocol so tests can make a save fail.
public protocol PumpSessionPersisting: Sendable {
    func load() -> PumpSessionRecord?
    func save(_ record: PumpSessionRecord) throws
}

/// The record as a JSON file, written atomically and readable after the first unlock, because a
/// relaunch in the background while the phone is locked must still reconnect.
public struct FilePumpSessionStore: PumpSessionPersisting {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// `pump-session.json` in the App Group container when there is one, else Application Support.
    public static func defaultURL(appGroupID: String?) -> URL? {
        RemoteBolusLedgerStore.defaultURL(appGroupID: appGroupID)?
            .deletingLastPathComponent().appendingPathComponent("pump-session.json")
    }

    public func load() -> PumpSessionRecord? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PumpSessionRecord.self, from: data)
    }

    public func save(_ record: PumpSessionRecord) throws {
        try JSONEncoder().encode(record).write(
            to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// The record in memory, for tests and the debug mock.
public final class MemoryPumpSessionStore: PumpSessionPersisting, @unchecked Sendable {
    // @unchecked Sendable: every access goes through `lock`.
    private let lock = NSLock()
    private var record: PumpSessionRecord?
    /// Make the next saves throw, to test a failed save.
    public var failSaves = false

    public init(_ record: PumpSessionRecord? = nil) { self.record = record }

    public func load() -> PumpSessionRecord? { lock.withLock { record } }

    public func save(_ record: PumpSessionRecord) throws {
        try lock.withLock {
            if failSaves { throw CocoaError(.fileWriteUnknown) }
            self.record = record
        }
    }
}

/// The pairing secret in a `SecretStore`: the legacy code, or JPAKE's derived secret. One account, so a
/// new pairing of either kind replaces the old one and the two can never both be present.
public struct PairingSecrets: Sendable {
    public static let account = "pumpPairing"
    public static let keychainService = "com.fabolus.app.pairing"
    private let store: any SecretStore

    public init(store: any SecretStore = KeychainSecretStore(service: Self.keychainService)) { self.store = store }

    /// The stored credentials for a pairing of `scheme`. A stored secret of the other scheme is ignored:
    /// it belongs to an earlier pairing, and guessing would authenticate with the wrong one.
    public func credentials(for scheme: StoredPairing.Scheme) -> PairingCredentials? {
        guard let value = store.secret(for: Self.account) else { return nil }
        switch scheme {
        case .legacy:
            guard value.hasPrefix("legacy:") else { return nil }
            return .legacy(code: String(value.dropFirst("legacy:".count)))
        case .jpake:
            guard value.hasPrefix("jpake:"), let data = Data(base64Encoded: String(value.dropFirst("jpake:".count))),
                !data.isEmpty
            else { return nil }
            return .jpakeResume(derivedSecret: [UInt8](data))
        }
    }

    /// Stores what a later connection authenticates with. A first JPAKE code isn't stored: it works once,
    /// and the derived secret the pairing reports replaces it.
    public func store(_ credentials: PairingCredentials) throws {
        switch credentials {
        case .legacy(let code): try store.setSecret("legacy:" + code, for: Self.account)
        case .jpakeResume(let secret):
            try store.setSecret("jpake:" + Data(secret).base64EncodedString(), for: Self.account)
        case .jpake: break
        }
    }

    public func clear() throws { try store.setSecret(nil, for: Self.account) }

    /// The account of a pump's fixed pairing code, kept only when the user asks, for a pump whose code doesn't
    /// change (a Mobi's is printed inside its cartridge area). Apart from the pairing's own secret: forgetting
    /// the pump leaves it, so pairing that pump again needs no hunt for the code.
    public static let savedCodeAccount = "pumpPairingCode"

    /// The pairing code the user saved, if any.
    public var savedCode: String? { store.secret(for: Self.savedCodeAccount) }

    /// Saves the pairing code, or removes it with `nil`.
    public func saveCode(_ code: String?) throws { try store.setSecret(code, for: Self.savedCodeAccount) }
}
