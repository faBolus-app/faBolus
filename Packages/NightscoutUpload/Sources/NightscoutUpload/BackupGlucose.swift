import Foundation
import faBolusCore

/// The backup CGM's readings, to fill in where the pump has none.
///
/// Nightscout tells readings apart by their time alone, and the pump and the backup time the same one a little apart.
/// So each time gets a reading from one of them only: the pump's when it has one, and once the backup's is on the
/// site, that one for good (`SentLedger.oneReadingEach`).
public struct BackupGlucose: Sendable, Equatable {
    /// How long the pump's own reading is waited for: its history is read about once a minute.
    public static let wait: TimeInterval = 3 * 60

    let readings: [GlucoseReading]
    let arrows: ReadingArrows
    /// The time of the pump's current reading, which its history may not hold yet.
    let pumpReadingAt: Date?

    public init(readings: [GlucoseReading], arrows: ReadingArrows = ReadingArrows(), pumpReadingAt: Date? = nil) {
        self.readings = readings
        self.arrows = arrows
        self.pumpReadingAt = pumpReadingAt
    }
}

extension SentLedger {
    /// Within this of a pump reading, the pump isn't missing one: a sensor reads every 5 minutes.
    static let pumpCovers: TimeInterval = 4 * 60
    /// Two readings closer than this are one, or as good as one. No two of the pump's are both this close to a third.
    static let sameReading: TimeInterval = 2.5 * 60

    /// `items` without a backup reading where the pump has one, and without any reading where the site already holds
    /// one from the other, or from the backup under another time.
    func oneReadingEach(_ items: [UploadItem], pumpReadingAt: Date?) -> [UploadItem] {
        guard items.contains(where: { $0.kind == .backupGlucose }) || sent.keys.contains(where: Self.isBackup) else {
            return items
        }
        let pump = Times(items.filter { $0.kind == .glucose }.map(\.date) + [pumpReadingAt].compactMap { $0 })
        var backup = Times(sent.filter { Self.isBackup($0.key) }.map(\.value.date))
        return items.filter { item in
            guard sent[item.name] == nil else { return true }
            switch item.kind {
            case .glucose: return !backup.contain(item.date, within: Self.sameReading)
            case .backupGlucose:
                guard !pump.contain(item.date, within: Self.pumpCovers),
                    !backup.contain(item.date, within: Self.sameReading)
                else { return false }
                backup.add(item.date)
                return true
            case .bolus, .carbs, .basal, .equipment, .check, .mode, .notice, .clock, .control, .autoBolus,
                .charging, .target, .sensorChange:
                return true
            }
        }
    }

    private static func isBackup(_ name: String) -> Bool { name.hasPrefix(UploadBuilder.backupPrefix) }
}

/// Times to look among for one near another, without going through them all.
private struct Times {
    private static let slot: TimeInterval = 5 * 60
    private var slots: [Int: [Date]] = [:]

    init(_ dates: [Date]) { dates.forEach { add($0) } }

    mutating func add(_ date: Date) { slots[Self.slot(date), default: []].append(date) }

    /// `distance` is at most a slot.
    func contain(_ date: Date, within distance: TimeInterval) -> Bool {
        let slot = Self.slot(date)
        return (slot - 1...slot + 1).contains { index in
            slots[index]?.contains { abs($0.timeIntervalSince(date)) < distance } ?? false
        }
    }

    private static func slot(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / slot).rounded(.down)) }
}
