import Foundation
import PumpSession
import faBolusCore

// MARK: - The pump's whole log, kept as the pump wrote it

extension AppModel {
    static let pumpLogFolder = "pump-log"

    /// Turned on, the pump's whole log is read again, so it begins with the oldest record the pump still has. Turned off,
    /// nothing more is added, and what is there stays. `nil` when it was done, else why not.
    public func setKeepsPumpLog(_ on: Bool) async -> String? {
        guard on != settings.keepsPumpLog else { return nil }
        guard on else {
            settings.keepsPumpLog = false
            await session.stopReadingWholeLogAgain()
            return nil
        }
        return await readPumpLogAgain()
    }

    /// Reads the pump's whole log again into the copy, as after a record couldn't be added.
    public func readPumpLogAgain() async -> String? {
        guard pumpLog != nil else { return "This iPhone has nowhere to keep it." }
        settings.keepsPumpLog = true
        settings.pumpLogHasGap = false
        await session.readWholeLogAgain()
        return nil
    }

    /// Adds records just read, when they are wanted. A failure is shown beside the switch and stops nothing.
    static func keepPumpLog(
        _ records: [[UInt8]], pump: UInt32, in file: PumpLogFile?, settings: AppSettings
    ) async {
        guard settings.keepsPumpLog, let file else { return }
        do { try await file.add(records, pump: pump) } catch {
            appLog.error("pump log not kept: \(error)")
            settings.pumpLogHasGap = true
        }
    }

    /// Older records are still being read into it.
    public func isReadingPumpLog() async -> Bool { await session.isReadingWholeLogAgain }

    /// They wait until the pump's battery is charged.
    public func pumpLogWaitsForBattery() async -> Bool { await session.wholeLogWaitsForBattery }

    /// The pump didn't send some of its records, however often it was asked.
    public func pumpLogLacksRecords() async -> Bool { await session.wholeLogLacksRecords }

    /// How many records the copy has, roughly: it costs nothing to ask while it is being read.
    public func pumpLogRoughCount() async -> Int { await pumpLog?.roughCount() ?? 0 }

    public func pumpLogSummary() async -> PumpLogFile.Summary { await pumpLog?.summary() ?? .init() }

    /// A file made to be shared, or why it couldn't be.
    public enum PumpExport: Equatable, Sendable {
        case file(URL)
        case failed(String)
    }

    /// The copy as a CSV file to share.
    public func exportPumpLog() async -> PumpExport {
        guard let pumpLog else { return .failed(Self.exportFailed) }
        return await export("pump-log", "csv") { try await pumpLog.export(to: $0) }
    }

    /// The pump's settings and profiles as a text file to share. On a pump set from the phone they are read first, which
    /// only asks. Else, and what can't be read now, is as the pump last said.
    public func exportPumpSettings() async -> PumpExport {
        if offersPumpAlerts, pump.link == .connected, await !bolusGoingOrUnsettled() {
            _ = await session.readAllSettings()
        }
        // The session's own: what it just read reaches `pump` a little later.
        let state = await session.state
        guard state.profile != nil || state.pumpSettings != nil else {
            return .failed("Nothing has been read from the pump yet. Try again once it’s connected.")
        }
        let text = PumpSettingsText.text(state, now: now)
        return await export("pump-settings", "txt") { try text.write(to: $0, atomically: true, encoding: .utf8) }
    }

    private static let exportFailed = "The file couldn’t be made. This iPhone may be short of space."

    private func export(_ name: String, _ kind: String, _ write: (URL) async throws -> Void) async -> PumpExport {
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        // A folder each, so one never deletes the other's.
        let folder = pumpExports.appendingPathComponent(name)
        let url = folder.appendingPathComponent("faBolus-\(name)-\(day).\(kind)")
        do {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await write(url)
            return .file(url)
        } catch {
            appLog.error("\(name) not exported: \(error)")
            try? FileManager.default.removeItem(at: folder)
            return .failed(Self.exportFailed)
        }
    }

    /// Deletes what was made to be shared: it is health data.
    func deletePumpExports() {
        guard FileManager.default.fileExists(atPath: pumpExports.path) else { return }
        do { try FileManager.default.removeItem(at: pumpExports) } catch {
            appLog.error("pump exports not deleted: \(error)")
        }
    }

    /// Deletes the copy and turns the switch off: what was added after would look whole and not be.
    func deletePumpLog() async {
        settings.keepsPumpLog = false
        settings.pumpLogHasGap = false
        await session.stopReadingWholeLogAgain()
        await deleteReadBack()
        deletePumpExports()
        do { try await pumpLog?.remove() } catch { appLog.error("pump log not deleted: \(error)") }
    }
}
