import CryptoKit
import Foundation

/// One record the site should hold.
public struct UploadItem: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case bolus, carbs, basal, glucose, backupGlucose, equipment, check, mode, notice, clock, control
        case autoBolus, charging, target, sensorChange

        var isReading: Bool { self == .glucose || self == .backupGlucose }
    }

    public enum Body: Hashable, Sendable {
        case treatment(NightscoutTreatment)
        case entry(NightscoutEntry)
    }

    /// Stays the same however often the record is built (`RecordIdentity`).
    public let name: String
    public let kind: Kind
    public let date: Date
    public let body: Body

    public init(name: String, kind: Kind, date: Date, body: Body) {
        self.name = name
        self.kind = kind
        self.date = date
        self.body = body
    }

    /// Nightscout tells readings apart by their time alone, so one sent again at another time is a second reading.
    /// A treatment is matched by its name, and replaced.
    var replaceable: Bool { !kind.isReading }

    /// A reading's arrow, in Nightscout's words.
    var direction: String? {
        if case .entry(let entry) = body { return entry.direction }
        return nil
    }

    /// It says something that a later build of it could lack: what a bolus was worked out from, or when an alarm was
    /// answered or cleared.
    var isWhole: Bool {
        guard case .treatment(let treatment) = body else { return false }
        return treatment.calculator != nil || treatment.pumpNotice?.clearedAt != nil
            || treatment.pumpNotice?.acknowledgedAt != nil || treatment.pumpNotice?.snoozedAt != nil
    }

    /// Changes when anything the site would show of the record does.
    func fingerprint() throws -> String {
        SHA256.hash(data: try Self.encoder.encode(body)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

extension UploadItem.Body: Encodable {
    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .treatment(let treatment): try treatment.encode(to: encoder)
        case .entry(let entry): try entry.encode(to: encoder)
        }
    }
}

/// Items that go in one request, all of them to one collection.
public struct UploadBatch: Hashable, Sendable {
    public enum Collection: String, Sendable { case treatments, entries }

    public let collection: Collection
    public let items: [UploadItem]

    /// Few enough that a request finishes in the short time iOS gives an app in the background.
    public static let limit = 100

    /// The request's body.
    public func json() throws -> Data { try UploadItem.encoder.encode(items.map(\.body)) }

    /// `items` in requests of at most `limit`, in their order, treatments first.
    public static func batches(_ items: [UploadItem], limit: Int = limit) -> [UploadBatch] {
        let entries = items.filter(\.kind.isReading), treatments = items.filter { !$0.kind.isReading }
        return [(Collection.treatments, treatments), (.entries, entries)].flatMap { collection, items in
            stride(from: 0, to: items.count, by: max(1, limit)).map {
                UploadBatch(collection: collection, items: Array(items[$0..<min($0 + max(1, limit), items.count)]))
            }
        }
    }
}
