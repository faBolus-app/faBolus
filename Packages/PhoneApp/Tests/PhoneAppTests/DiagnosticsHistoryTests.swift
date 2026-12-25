import Foundation
import Testing

@testable import PhoneApp

/// The diagnostics kept from one run of the app to the next.
@MainActor
@Suite struct DiagnosticsHistoryTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("runs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func eachRunIsKeptAndOnlyTheNewestKeepTheirDetails() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for i in 0..<(DiagnosticsHistory.maxRuns + 5) {
            let now = start.addingTimeInterval(Double(i) * 3600)
            let run = DiagnosticsHistory(directory: folder, build: "build \(i)", now: now)
            run.save(details: ["details \(i)"], now: now)
            // Written again, it's still one run, and keeps the details it had.
            run.save(now: now.addingTimeInterval(60))
        }
        let runs = DiagnosticsHistory(directory: folder, build: "next", now: start).earlierRuns
        #expect(runs.count == DiagnosticsHistory.maxRuns)
        #expect(runs.last?.build == "build \(DiagnosticsHistory.maxRuns + 4)")
        #expect(runs.filter { $0.details != nil }.count == DiagnosticsHistory.maxDetailed + 1)
        #expect(runs.last?.details == ["details \(DiagnosticsHistory.maxRuns + 4)"])
    }

    /// A file that can't be opened may be whole: a save leaves it alone.
    @Test func aFileThatCantBeReadIsNotReplaced() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("diagnostics-runs.json")
        DiagnosticsHistory(directory: folder, build: "first", now: start).save(now: start)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        DiagnosticsHistory(directory: folder, build: "second", now: start).save(now: start)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let runs = DiagnosticsHistory(directory: folder, build: "third", now: start).earlierRuns
        #expect(runs.map(\.build) == ["first"])
    }

    @Test func aDamagedFileStartsAgain() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not a run".utf8).write(to: folder.appendingPathComponent("diagnostics-runs.json"))
        DiagnosticsHistory(directory: folder, build: "first", now: start).save(now: start)
        #expect(DiagnosticsHistory(directory: folder, build: "second", now: start).earlierRuns.count == 1)
    }

    @Test func erasingForgetsTheEarlierRuns() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        DiagnosticsHistory(directory: folder, build: "first", now: start).save(now: start)
        let second = DiagnosticsHistory(directory: folder, build: "second", now: start)
        #expect(second.earlierRuns.count == 1)
        second.erase()
        second.save(now: start)
        #expect(
            DiagnosticsHistory(directory: folder, build: "third", now: start).earlierRuns.map(\.build) == ["second"])
    }

    /// Without a folder nothing is kept, and nothing fails.
    @Test func withNoFolderNothingIsKept() {
        let run = DiagnosticsHistory(directory: nil, build: "only", now: start)
        run.save(now: start)
        #expect(run.earlierRuns.isEmpty)
        #expect(run.text == ["None kept"])
    }
}
