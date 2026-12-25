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
            return nil
        }
        return await readPumpLogAgain()
    }

    /// Reads the pump's whole log again into the copy, as after a record couldn't be added.
    public func readPumpLogAgain() async -> String? {
        guard pumpLog != nil else { return "This iPhone has nowhere to keep it." }
        // The log's own bounds help tell whether a bolus of unknown outcome was given.
        guard await !bolusGoingOrUnsettled() else {
            return "Not while a bolus is going, or while its outcome is unknown. Try again after."
        }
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

    public func pumpLogSummary() async -> PumpLogFile.Summary { await pumpLog?.summary() ?? .init() }

    /// The copy as a CSV file to share; `nil` when it couldn't be written.
    public func exportPumpLog() async -> URL? {
        guard let pumpLog else { return nil }
        let day = now.formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("faBolus-pump-log-\(day).csv")
        do {
            try await pumpLog.export(to: url)
            return url
        } catch {
            appLog.error("pump log not exported: \(error)")
            return nil
        }
    }

    public func deletePumpLog() async {
        do { try await pumpLog?.remove() } catch { appLog.error("pump log not deleted: \(error)") }
    }
}
