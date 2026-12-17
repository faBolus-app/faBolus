import Foundation
import Testing

@testable import faBolusCore

/// The extended bolus rows a remote's own copy of `ExtendedBolus` is tested against, so the split and the
/// durations it shows are the ones the phone's composer accepts. Written from `ExtendedBolus` itself; run
/// with `UPDATE_CONTRACT=1` to rewrite them here and in RemoteProtocol's contract after a deliberate change.
@Suite struct ExtendedBolusOracleTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/extended_oracle_fixtures.jsonl")
    static let contract = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("RemoteProtocol/contract/extended_oracle_fixtures.jsonl")

    /// Every input is whole milliunits on the wire: the dose in the pump's 0.05 U steps, the food's share in
    /// hundredths (the calculator's own rounding).
    static var rows: [String] {
        let totals = [50, 100, 400, 450, 1000, 2000, 3750, 6000, 10_050, 25_000]
        var out: [String] = []
        for total in totals {
            let foods = Set([total, total / 20 * 10, max(0, total - 940), 90]).sorted()
            for food in foods {
                for ciq in [false, nil] as [Bool?] {
                    for percent in stride(from: 0, to: 100, by: ExtendedBolus.nowPercentStep) {
                        out.append(row(total: total, food: food, controlIQ: ciq, percent: percent))
                    }
                }
            }
        }
        return out
    }

    static func row(total: Int, food: Int, controlIQ: Bool?, percent: Int) -> String {
        let t = Double(total) / 1000
        let f = Double(food) / 1000
        var fields = [
            "\"totalMU\":\(total)", "\"foodMU\":\(food)", "\"ciq\":\(controlIQ.map { "\($0)" } ?? "null")",
            "\"nowPercent\":\(percent)", "\"offered\":\(ExtendedBolus.isOffered(foodUnits: min(f, t)))"
        ]
        let split = ExtendedBolus.split(
            totalUnits: t, foodUnits: f, choice: .init(nowPercent: percent, duration: ExtendedBolus.minimumDuration),
            step: 0.05)
        if let split {
            fields.append("\"nowMU\":\(Int((split.nowUnits * 1000).rounded()))")
            fields.append("\"laterMU\":\(Int((split.laterUnits * 1000).rounded()))")
            if let range = ExtendedBolus.durationRange(laterUnits: split.laterUnits, controlIQEnabled: controlIQ) {
                fields.append("\"minSec\":\(Int(range.lowerBound.rounded()))")
                fields.append("\"maxSec\":\(Int(range.upperBound.rounded()))")
            }
        }
        return "{" + fields.joined(separator: ",") + "}"
    }

    @Test func fixturesAreWhatExtendedBolusGives() throws {
        let text = Self.rows.joined(separator: "\n") + "\n"
        if ProcessInfo.processInfo.environment["UPDATE_CONTRACT"] == "1" {
            try text.write(to: Self.fixtures, atomically: true, encoding: .utf8)
            try text.write(to: Self.contract, atomically: true, encoding: .utf8)
        }
        #expect(try String(contentsOf: Self.fixtures, encoding: .utf8) == text, "run with UPDATE_CONTRACT=1")
    }

    /// The rows' durations are whole seconds, so a remote computing in integers gets them exactly.
    @Test func durationsAreWholeSecondsForEveryStepOfDose() {
        for later in stride(from: 50, through: 25_000, by: 50) {
            for ciq in [false, nil] as [Bool?] {
                guard let range = ExtendedBolus.durationRange(laterUnits: Double(later) / 1000, controlIQEnabled: ciq)
                else { continue }
                #expect(abs(range.lowerBound - range.lowerBound.rounded()) < 1e-6, "\(later)")
                #expect(abs(range.upperBound - range.upperBound.rounded()) < 1e-6, "\(later)")
            }
        }
    }
}
