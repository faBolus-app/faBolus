import Foundation
import faBolusCore

@testable import NightscoutUpload

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let pumpA: UInt32 = 111_222
let pumpB: UInt32 = 333_444
let identity = RecordIdentity(key: Data(repeating: 7, count: RecordIdentity.keyLength))!

func minutes(_ value: Double) -> Date { t0.addingTimeInterval(value * 60) }

func record(_ sequence: UInt32, pump: UInt32 = pumpA) -> PumpRecordID {
    PumpRecordID(pump: pump, sequence: sequence, pumpTime: 500_000_000 + sequence)
}

func everything(from date: Date = t0.addingTimeInterval(-86_400)) -> UploadChoices {
    var choices = UploadChoices()
    for choice in UploadChoices.Choice.allCases { choices.turnOn(choice, from: date) }
    return choices
}

func builder(_ choices: UploadChoices = everything()) -> UploadBuilder {
    UploadBuilder(identity: identity, choices: choices)
}

func rate(_ units: Double, at minute: Double, _ sequence: UInt32) -> DeliveryChange {
    DeliveryChange(date: minutes(minute), kind: .basalRate, unitsPerHour: units, record: record(sequence))
}

func held(_ ranges: ClosedRange<UInt32>..., syncedAt minute: Double) -> UploadBuilder.Coverage {
    .init(pump: pumpA, ranges: ranges, syncedAt: minutes(minute))
}

extension UploadItem {
    var treatment: NightscoutTreatment? {
        if case .treatment(let treatment) = body { return treatment }
        return nil
    }
    var entry: NightscoutEntry? {
        if case .entry(let entry) = body { return entry }
        return nil
    }
}

func object(_ value: some Encodable) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: UploadItem.encoder.encode(value)) as? [String: Any] ?? [:]
}

/// What a Nightscout from 15.0.7 on holds after the requests it is given: a treatment replaces the one with its
/// identifier, and a reading the one at its time.
struct FakeSite {
    private(set) var treatments: [String: [String: Any]] = [:]
    private(set) var entries: [Int: Int] = [:]
    /// By the reading's time. One sent again without an arrow keeps the one it has.
    private(set) var arrows: [Int: String] = [:]

    mutating func take(_ batch: UploadBatch) throws { try take(batch.json(), to: batch.collection) }

    mutating func take(_ body: Data, to collection: UploadBatch.Collection) throws {
        let list = try JSONSerialization.jsonObject(with: body) as? [[String: Any]] ?? []
        for item in list {
            switch collection {
            case .treatments: treatments[item["identifier"] as? String ?? "none"] = item
            case .entries:
                let date = item["date"] as? Int ?? 0
                entries[date] = item["sgv"] as? Int
                if let arrow = item["direction"] as? String { arrows[date] = arrow }
            }
        }
    }

    var insulin: Double { treatments.values.reduce(0) { $0 + ($1["insulin"] as? Double ?? 0) } }
    var carbs: Double { treatments.values.reduce(0) { $0 + ($1["carbs"] as? Double ?? 0) } }
}

/// Sends what is pending, as the app will.
func sync(_ items: [UploadItem], _ ledger: inout SentLedger, _ site: inout FakeSite) throws {
    for batch in UploadBatch.batches(try ledger.pending(items)) {
        try site.take(batch)
        try ledger.accepted(batch)
    }
}
