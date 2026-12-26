import Foundation

/// What a site has accepted. The records it should hold are compared with this, and what is new or changed is sent.
///
/// Not "everything after the last one sent": the pump's history arrives newest first, so older records often come
/// after newer ones, and a mark of the newest would skip them for good.
public struct SentLedger: Codable, Equatable, Sendable {
    struct Sent: Codable, Equatable, Sendable {
        var fingerprint: String
        /// The record's own time, for `prune`.
        var date: Date
        /// The arrow a reading was sent with.
        var direction: String?
        /// `UploadItem.isWhole` when it was sent; `nil` in a ledger from before this was noted.
        var whole: Bool?
    }

    /// The site it is about: what one site holds says nothing of another.
    public let site: String
    private(set) var sent: [String: Sent] = [:]
    /// The time of the last pump status sent.
    var statusAt: Date?
    /// The fingerprint of the last profile sent.
    var profile: String?
    /// The settings last sent with a profile, and the serial of the pump they are. They stay on this phone.
    var settings: NightscoutProfile.Settings?
    var settingsPump: UInt32?
    /// The other profiles last sent, of that pump.
    var others: [NightscoutProfile.Other]?
    /// When the sensor last sent as new started.
    var sensorStarted: Date?
    /// When the pump last said that one runs.
    var sensorSeenAt: Date?
    /// When the site last accepted anything.
    public internal(set) var acceptedAt: Date?

    public init(site: String) { self.site = site }

    public var count: Int { sent.count }
    var names: Set<String> { Set(sent.keys) }

    /// The time `name` was sent with, when the site has it.
    func date(of name: String) -> Date? { sent[name]?.date }

    /// Whether `name` was sent whole. It is never sent with less again: the site would lose the rest.
    func isWhole(_ name: String) -> Bool { sent[name]?.whole == true }

    /// Those of `items` the site doesn't hold as they are now, in their order. A reading it holds is sent again only
    /// to give it the arrow it had none of, and only at the very same time: the site then adds the arrow to it.
    public func pending(_ items: [UploadItem]) throws -> [UploadItem] {
        try items.filter { item in
            guard let held = sent[item.name] else { return true }
            guard item.replaceable else {
                return held.direction == nil && item.direction != nil
                    && NightscoutTime.milliseconds(held.date) == NightscoutTime.milliseconds(item.date)
            }
            return try item.fingerprint() != held.fingerprint
        }
    }

    /// The site accepted `batch`. Only then: one whose answer was lost is sent again, and replaces itself.
    public mutating func accepted(_ batch: UploadBatch) throws {
        for item in batch.items {
            sent[item.name] = Sent(
                fingerprint: try item.fingerprint(), date: item.date, direction: item.direction, whole: item.isWhole)
        }
    }

    /// Forgets records from before `date`, apart from `items`, those the phone still builds: a basal rate that has run
    /// for weeks is dated when it began.
    public mutating func prune(before date: Date, keeping items: [UploadItem] = []) {
        let names = Set(items.map(\.name))
        sent = sent.filter { $0.value.date >= date || names.contains($0.key) }
    }

    /// `profile` with the settings not read yet as they were last sent for `pump`. `nil` while the pump isn't known, as
    /// for a new one until its history was read once: they may be another pump's.
    func completed(_ profile: NightscoutProfile, pump: UInt32?) -> NightscoutProfile? {
        guard let now = profile.settings else { return profile }
        guard let pump else { return nil }
        var whole = profile
        let settings = now.filling(from: settingsPump == pump ? settings : nil)
        whole.settings = settings.isEmpty ? nil : settings
        // Those last sent may have the one that is active now.
        whole.others = profile.others ?? (settingsPump == pump ? others?.filter { $0.name != profile.name } : nil)
        return whole
    }

    /// Two starts closer than this are one sensor's: its time moves a little with each read.
    static let sameSensor: TimeInterval = 2 * 3600

    /// Whether a sensor that runs now, started at `date`, is another than the last one sent. Another starts after that one
    /// was last seen: a start further back is the same sensor's, moved with the pump's clock when that was set.
    func isNewSensor(startedAt date: Date) -> Bool {
        guard let sensorStarted else { return true }
        return abs(sensorStarted.timeIntervalSince(date)) > Self.sameSensor && date > sensorSeenAt ?? sensorStarted
    }

    /// How often the pump's status is sent at most. Nightscout keeps every one.
    static let statusInterval: TimeInterval = 5 * 60

    /// Whether a status from `date` is due. One dated after `now` was noted before the phone's clock was set back.
    func isDue(statusFrom date: Date, now: Date) -> Bool {
        guard let statusAt, statusAt <= now else { return true }
        return date >= statusAt.addingTimeInterval(Self.statusInterval)
    }
}

/// The ledger on disk. Losing it costs a second send of records the site then replaces, never a second copy.
public struct SentLedgerFile: Sendable {
    let url: URL

    public init(url: URL) { self.url = url }

    /// An empty ledger when there is none for `site`, or it can't be read.
    public func load(site: String) -> SentLedger {
        guard let data = try? Data(contentsOf: url),
            let ledger = try? JSONDecoder().decode(SentLedger.self, from: data),
            ledger.site == site
        else { return SentLedger(site: site) }
        return ledger
    }

    func save(_ ledger: SentLedger) throws { try JSONEncoder().encode(ledger).write(to: url, options: .atomic) }

    public func remove() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
