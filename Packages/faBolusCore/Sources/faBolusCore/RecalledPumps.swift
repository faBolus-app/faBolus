// Adapted from jwoglom/TandemKit `Sources/TandemKit/PumpManager/RecalledPumpSerials.swift` (commit
// 6046258b), Copyright (c) 2024 James Woglom, MIT License. The list itself,
// `Resources/fda_recalled_devices.tsv`, is that repository's copy of the device list the FDA published with
// its Class 1 recall of Tandem Mobi pumps.

import Foundation

/// The serial numbers on the FDA's Class 1 recall of Tandem Mobi pumps. A Mobi is checked against it when it
/// is paired; one on the list is warned about clearly, and the user may still go on (owner decision).
public struct RecalledPumps: Sendable {
    /// The FDA's page for the recall, with what to do next.
    public static let recallURL = URL(
        string: "https://www.fda.gov/medical-devices/medical-device-recalls-and-early-alerts/"
            + "insulin-pump-recall-tandem-diabetes-removes-tandem-mobi-insulin-pumps")!

    let serials: Set<UInt32>

    /// The serial is the first column, under a header row. The FDA's file has CRLF line ends and
    /// non-breaking spaces in its other columns.
    public init(tsv: String) {
        serials = Set(
            tsv.split(whereSeparator: \.isNewline).dropFirst().compactMap { line in
                line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).first
                    .flatMap { UInt32($0.trimmingCharacters(in: .whitespaces)) }
            })
    }

    public func contains(_ serial: UInt32) -> Bool { serials.contains(serial) }

    public var count: Int { serials.count }

    /// The list bundled with the app. Empty if the file is missing, so a test loads it to keep that from
    /// shipping.
    public static let bundled: RecalledPumps = {
        guard let url = Bundle.module.url(forResource: "fda_recalled_devices", withExtension: "tsv"),
            let tsv = try? String(contentsOf: url, encoding: .utf8)
        else { return RecalledPumps(tsv: "") }
        return RecalledPumps(tsv: tsv)
    }()

    /// Whether a pump paired as `model` with serial `serial` is on the list for its model.
    public static func isRecalled(
        serial: UInt32?, capabilities: PumpCapabilities, list: RecalledPumps = .bundled
    ) -> Bool {
        guard capabilities.checksRecallList, let serial else { return false }
        return list.contains(serial)
    }
}
