import Foundation
import TandemMessages
import faBolusCore

/// The pump's own log, record by record as the pump wrote it, for a user who wants nothing of it lost: the history store
/// keeps days, and only what faBolus understands. One file a pump, of 26-byte records and nothing else, only ever added
/// to. A record read twice is there twice, and told apart when it is read back. Only adding and removing take turns: a sync
/// waits for its records to be added, and mustn't for years of them to be read.
public actor PumpLogFile {
    public static let recordLength = 26

    public struct Summary: Sendable, Equatable {
        public var records = 0
        /// The pump's own clock, as it stood.
        public var oldest: UInt32?
        public var newest: UInt32?
        public init(records: Int = 0, oldest: UInt32? = nil, newest: UInt32? = nil) {
            self.records = records
            self.oldest = oldest
            self.newest = newest
        }
    }

    private struct Entry: Hashable {
        let bytes: Data
        /// The record's place in the log, which starts again when the log does.
        var sequence: UInt32 { word(at: 6) }
        var pumpTime: UInt32 { word(at: 2) }
        private func word(at offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[bytes.startIndex + offset + $1]) << (8 * $1) }
        }
    }

    private let folder: URL
    private static let hex = (0...255).map { String(format: "%02x", $0) }

    /// - Parameter folder: a folder for these files alone.
    public init(folder: URL) { self.folder = folder }

    /// Adds `records` of the pump with this serial. Those of another length aren't records.
    public func add(_ records: [[UInt8]], pump: UInt32) throws {
        let records = records.filter { $0.count == Self.recordLength }
        guard !records.isEmpty else { return }
        let url = file(pump)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Written while the phone is locked too, once it was unlocked after a restart.
            try Data().write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
        }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        // A write that was cut short leaves part of a record, which would put every later one out of place.
        let end = try handle.seekToEnd(), whole = end - end % UInt64(Self.recordLength)
        if whole != end { try handle.truncate(atOffset: whole) }
        try handle.seek(toOffset: whole)
        do { try handle.write(contentsOf: Data(records.joined())) } catch {
            try? handle.truncate(atOffset: whole)
            throw error
        }
        try handle.synchronize()
    }

    public nonisolated func summary() async -> Summary {
        pumps().reduce(into: Summary()) { sum, pump in
            let entries = entries(pump)
            sum.records += entries.count
            for time in entries.map(\.pumpTime) {
                sum.oldest = min(sum.oldest ?? time, time)
                sum.newest = max(sum.newest ?? time, time)
            }
        }
    }

    /// Writes every record once to a CSV file at `url`, each pump's in the pump's order: the pump's serial, the record's
    /// number, type and name, the pump's clock when it was written, and the 26 bytes as hexadecimal digits.
    public nonisolated func export(to url: URL) async throws {
        try Data("pump,sequence,type,name,pump_time,record\n".utf8).write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        for pump in pumps() {
            var lines = ""
            for (i, entry) in entries(pump).enumerated() {
                let event = HistoryLogParser.parse(record: Array(entry.bytes))
                let first = entry.bytes.startIndex
                let type = Int(entry.bytes[first]) | Int(entry.bytes[first + 1]) << 8
                let name = event is UnknownHistoryLog ? "" : String(describing: Swift.type(of: event))
                let hex = entry.bytes.map { Self.hex[Int($0)] }.joined()
                lines += "\(pump),\(entry.sequence),\(type & 0x0FFF),\(name.replacing("HistoryLog", with: "")),"
                lines += "\(Self.clock(entry.pumpTime)),\(hex)\n"
                // In pieces: years of records are too much to hold as text.
                if i % 5000 == 4999 {
                    try handle.write(contentsOf: Data(lines.utf8))
                    lines = ""
                }
            }
            try handle.write(contentsOf: Data(lines.utf8))
        }
    }

    public func remove() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// The pump's clock as text. It is the pump's local time, and the log doesn't say of which zone.
    static func clock(_ pumpTime: UInt32) -> String {
        InsulinDeliveryProfile.pumpEpoch.addingTimeInterval(TimeInterval(pumpTime))
            .formatted(
                Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
                    .time(includingFractionalSeconds: false))
    }

    private nonisolated func file(_ pump: UInt32) -> URL { folder.appendingPathComponent("\(pump).log") }

    private nonisolated func pumps() -> [UInt32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { $0.hasSuffix(".log") ? UInt32($0.dropLast(4)) : nil }.sorted()
    }

    private nonisolated func entries(_ pump: UInt32) -> [Entry] {
        guard let data = try? Data(contentsOf: file(pump)) else { return [] }
        var seen: Set<Entry> = []
        for start in stride(from: 0, through: data.count - Self.recordLength, by: Self.recordLength) {
            seen.insert(Entry(bytes: data.subdata(in: start..<start + Self.recordLength)))
        }
        return seen.sorted { ($0.pumpTime, $0.sequence) < ($1.pumpTime, $1.sequence) }
    }
}
