import Foundation
import PumpSession
import RemoteHost
import WatchLink
import faBolusCore

/// What the app did and why it stopped, a line each, in files that outlast a restart: the diagnostics export has them
/// all. iOS drops its own log when it likes, and nobody but Apple's tools can read an earlier run's.
///
/// A line is made of fixed words, counts, times and codes. It never has a glucose value, a dose, a token, a site's
/// address or any text a pump or a site sent.
@MainActor
final class EventLog {
    enum Area: String {
        case app, pump, history, nightscout
        case backup = "backup CGM"
        case garmin = "Garmin watch"
        case appleWatch = "Apple Watch"
        case mac = "Mac"
        /// What `AppErrors` was told.
        case error
    }

    nonisolated static let keptDays = 14
    /// Something that goes wrong over and over can fill a day, but not the phone, nor push the other days out.
    nonisolated static let maxDayBytes = 1_000_000
    nonisolated static let maxBytes = 4_000_000
    /// How long the repeats of a routine line are only counted.
    nonisolated static let repeatSpan: TimeInterval = 3600

    /// A routine line written once, and how often it came again since.
    private struct Repeated {
        var since: Date
        var latest: Date
        var again = 0
    }

    private let folder: URL?
    private let clock: () -> Date
    private let limits: (day: Int, all: Int)
    private var repeated: [String: Repeated] = [:]
    /// The day whose file was last written to.
    private var day: String?
    private var fullDay: String?

    /// - Parameter directory: `nil` keeps nothing.
    init(
        directory: URL?, maxDayBytes: Int = EventLog.maxDayBytes, maxBytes: Int = EventLog.maxBytes,
        clock: @escaping () -> Date
    ) {
        folder = directory?.appendingPathComponent("event-log")
        limits = (maxDayBytes, maxBytes)
        self.clock = clock
    }

    /// - Parameter routine: said every minute or so while all is well: written once an hour, with how often it came.
    func add(_ area: Area, _ text: String, routine: Bool = false) {
        let now = clock(), line = "\(area.rawValue): \(text)"
        guard routine else { return write(line, at: now) }
        if var held = repeated[line], abs(now.timeIntervalSince(held.since)) < Self.repeatSpan {
            held.again += 1
            held.latest = now
            repeated[line] = held
            return
        }
        writeRepeats(of: line)
        repeated[line] = Repeated(since: now, latest: now)
        write(line, at: now)
    }

    /// Writes what was only counted so far: the app may be about to end.
    func flush() { for line in repeated.keys.sorted() { writeRepeats(of: line) } }

    private func writeRepeats(of line: String) {
        guard var held = repeated[line], held.again > 0 else { return }
        write("\(line) (\(held.again) more times since \(Self.time(held.since)))", at: held.latest)
        held.since = held.latest
        held.again = 0
        repeated[line] = held
    }

    /// Every line kept, oldest first.
    var text: [String] {
        flush()
        let lines = files().flatMap { url in
            // Lossy: a line cut short by a crash doesn't hide the others.
            ((try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } ?? "").split(separator: "\n")
                .map(String.init)
        }
        return lines.isEmpty ? ["None kept"] : lines
    }

    func erase() {
        repeated = [:]
        day = nil
        fullDay = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: The files, one a day

    nonisolated static func time(_ date: Date) -> String { date.formatted(.iso8601) }

    private static func name(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day())
    }

    private func write(_ line: String, at date: Date) {
        // Its words say nothing private, so a log Apple's tools take off the phone may show them too. An error is there
        // already.
        if !line.hasPrefix(Area.error.rawValue) { appLog.notice("\(line, privacy: .public)") }
        guard let folder else { return }
        let today = Self.name(date), url = folder.appendingPathComponent("\(today).log")
        do {
            if today != day {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                prune(now: date)
                day = today
            }
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
            }
            guard fullDay != today else { return }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            var data = Data("\(Self.time(date)) \(line)\n".utf8)
            if try handle.seekToEnd() + UInt64(data.count) > UInt64(limits.day) {
                fullDay = today
                data = Data("\(Self.time(date)) app: no more is kept of this day: its log is full\n".utf8)
            }
            try handle.write(contentsOf: data)
        } catch {
            appLog.error("event not kept: \((error as NSError).code, privacy: .public)")
        }
    }

    private func files() -> [URL] {
        guard let folder else { return [] }
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "log" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Deletes the days past `keptDays`, and the oldest of the rest while there is more than fits.
    private func prune(now: Date) {
        let oldest = Self.name(now.addingTimeInterval(-Double(Self.keptDays) * 86_400)) + ".log"
        var kept = files().map { url in
            (url: url, size: (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        }
        while let first = kept.first,
            first.url.lastPathComponent < oldest || kept.reduce(limits.day, { $0 + $1.size }) > limits.all
        {
            try? FileManager.default.removeItem(at: first.url)
            kept.removeFirst()
        }
    }
}

/// What a history sync saved, page by page, until it ends.
@MainActor
final class HistoryTally {
    private(set) var records = 0
    private var readings = 0
    private var newestReading: Date?

    func add(_ batch: PumpHistoryBatch) {
        records += batch.sequences.count
        readings += batch.glucose.count
        newestReading = [newestReading, batch.glucose.map(\.date).max()].compactMap { $0 }.max()
    }

    func startOver() {
        records = 0
        readings = 0
        newestReading = nil
    }

    /// In words for the event log.
    var text: String {
        guard records > 0 else { return "nothing new" }
        return "\(records) records, \(readings) of them CGM readings"
            + (newestReading.map { ", the newest from \(EventLog.time($0))" } ?? "")
    }
}

extension AppModel {
    /// Notes a change of the pump's link. Its reasons are the link's own words and numbers.
    func noteLink(_ event: PumpEvent) {
        switch event {
        case .linkChanged(.connected): events.add(.pump, "connected")
        case .disconnected(let reason): events.add(.pump, "disconnected: \(reason)")
        case .connectionUnstable: events.add(.pump, "connection keeps dropping")
        case .connectionRestored: events.add(.pump, "connection holds again")
        case .linkFailed(let failure): events.add(.pump, "gave up connecting: \(failure)")
        default: break
        }
    }

    /// Notes a remote coming or going, its app being missing, and its sends getting stuck.
    func noteRemote(_ peer: RemotePeer, _ state: WatchLinkState, after before: WatchLinkState?) {
        let area: EventLog.Area = peer == .watch ? .garmin : peer == .appleWatch ? .appleWatch : .mac
        let place = peer.macSlot.map { " in place \($0 + 1)" } ?? ""
        if state.device != before?.device ?? .unknown { events.add(area, "\(state.device.rawValue)\(place)") }
        if state.appInstalled == false, before?.appInstalled != false { events.add(area, "app not installed\(place)") }
        let wasStuck = before?.sendsStuck ?? false
        if state.sendsStuck != wasStuck {
            events.add(area, (state.sendsStuck ? "sends STUCK" : "sends go again") + place)
        }
    }

    /// Notes how the backup CGM does when that changes. It comes and goes with each reading, so it is counted.
    func noteBackup(_ state: GlucoseSourceState, after before: GlucoseSourceState?) {
        guard state.status != before?.status else { return }
        let text =
            switch state.status {
            case .idle: "not started"
            case .needsSetup: "needs setting up"
            case .searching: "searching"
            case .connected: "connected"
            case .stale: "no new reading"
            // What a problem says of itself may name an account.
            case .unavailable(let problem):
                "unavailable: " + String(String(describing: problem).prefix { $0 != "(" })
            }
        events.add(.backup, text, routine: true)
    }

    /// A sync runs every minute while the pump is connected. One that never starts, or never ends, says nothing by itself.
    static let historyStall: TimeInterval = 10 * 60

    /// Notes that none has finished for a while, though the pump has been connected all that time.
    func noteStalledHistory() {
        guard pump.link.isConnected, let connected = pumpConnectedAt,
            now.timeIntervalSince(max(connected, lastHistorySyncedAt ?? .distantPast)) >= Self.historyStall
        else { return }
        let state =
            switch historySync {
            case .idle: "waiting"
            case .syncing: "syncing"
            case .paused: "paused"
            case .error: "failing"
            }
        events.add(
            .history,
            "STALLED (\(state)): none finished since " + (lastHistorySyncedAt.map(EventLog.time) ?? "pairing"),
            routine: true)
    }

    /// Notes how a sync ended, before `lastHistorySyncedAt` takes the new time.
    func noteHistorySync(_ state: HistorySyncState, after before: HistorySyncState) {
        guard before == .syncing, state != .syncing else { return }
        let tally = historyTally
        defer { tally.startOver() }
        switch state {
        case .idle(let synced):
            // One the pump left records out of doesn't count as done, and leaves the time as it was.
            let isDone = synced != nil && synced != lastHistorySyncedAt
            events.add(
                .history, (isDone ? "synced, " : "ended early: the pump left some records out, ") + tally.text,
                routine: tally.records == 0)
        case .paused: events.add(.history, "paused, \(tally.text)", routine: tally.records == 0)
        // Fixed words of the session's own. It tries again every minute.
        case .error(let why): events.add(.history, "FAILED: \(why) \(tally.text)", routine: true)
        case .syncing: break
        }
    }
}
