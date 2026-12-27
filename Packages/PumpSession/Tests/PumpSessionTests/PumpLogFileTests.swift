import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession

/// The copy of the pump's whole log.
@MainActor
@Suite struct PumpLogFileTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pump-log-\(UUID().uuidString)")

    private func raw(_ sequence: UInt32, type: Int = AlarmActivatedHistoryLog.typeId) -> [UInt8] {
        ScriptedPump.record(typeId: type, pumpTime: 86_400 + sequence, sequence: sequence, body: [2])
    }

    private func lines(_ file: PumpLogFile) async throws -> [[String]] {
        let url = folder.appendingPathExtension("csv")
        defer { try? FileManager.default.removeItem(at: url) }
        try await file.export(to: url)
        return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").dropFirst()
            .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    @Test func everyRecordComesBackOnceInThePumpsOrder() async throws {
        let file = PumpLogFile(folder: folder)
        #expect(await file.summary() == .init())
        // Newest first, as a sync reads them, and one page twice.
        try await file.add([raw(8), raw(9)], pump: 77)
        try await file.add([raw(1), raw(2)], pump: 77)
        try await file.add([raw(8), raw(9)], pump: 77)
        try await file.add([raw(5)], pump: 78)
        #expect(await file.summary() == .init(records: 5, oldest: 86_401, newest: 86_409))
        // Another launch goes on from there.
        let rows = try await lines(PumpLogFile(folder: folder))
        #expect(rows.map { $0[1] } == ["1", "2", "8", "9", "5"] && rows.map { $0[0] } == ["77", "77", "77", "77", "78"])
        let hex = raw(1).map { String(format: "%02x", $0) }.joined()
        #expect(rows[0] == ["77", "1", "5", "AlarmActivated", "2008-01-02T00:00:01", hex])
        try await file.remove()
        #expect(await file.summary().records == 0)
        try await file.remove()
    }

    /// The numbers start again with a new log, so the number alone doesn't tell two records apart.
    @Test func aRestartedLogKeepsBoth() async throws {
        let file = PumpLogFile(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let later = ScriptedPump.record(
            typeId: AlarmActivatedHistoryLog.typeId, pumpTime: 900_000, sequence: 1, body: [2])
        try await file.add([raw(1), later], pump: 77)
        #expect(await file.summary().records == 2)
    }

    @Test func aWriteCutShortLosesOnlyItself() async throws {
        let file = PumpLogFile(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await file.add([raw(1)], pump: 77)
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("77.log"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([1, 2, 3]))
        try handle.close()
        try await file.add([raw(2), [9, 9]], pump: 77)
        #expect(try await lines(file).map { $0[1] } == ["1", "2"])
    }

    @Test func aRecordOfNoKnownTypeIsKept() async throws {
        let file = PumpLogFile(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await file.add([raw(3, type: 4000)], pump: 77)
        let row = try #require(try await lines(file).first)
        #expect(row[2] == "4000" && row[3].isEmpty)
    }
}
