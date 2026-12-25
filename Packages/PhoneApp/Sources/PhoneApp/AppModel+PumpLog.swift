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

    public func pumpLogSummary() async -> PumpLogFile.Summary { await pumpLog?.summary() ?? .init() }

    /// The copy as a CSV file to share; `nil` when it couldn't be written.
    public func exportPumpLog() async -> URL? {
        guard let pumpLog else { return nil }
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("faBolus-pump-log-\(day).csv")
        do {
            try await pumpLog.export(to: url)
            return url
        } catch {
            appLog.error("pump log not exported: \(error)")
            return nil
        }
    }

    public enum SettingsExport: Equatable, Sendable {
        case file(URL)
        case failed(String)
    }

    /// The pump's settings and profiles as a text file to share. On a pump set from the phone they are read first, which
    /// only asks. Else, and what can't be read now, is as the pump last said.
    public func exportPumpSettings() async -> SettingsExport {
        if offersPumpAlerts, pump.link == .connected, await !bolusGoingOrUnsettled() {
            _ = await session.readAllSettings()
        }
        // The session's own: what it just read reaches `pump` a little later.
        let state = await session.state
        guard state.profile != nil || state.pumpSettings != nil else {
            return .failed("Nothing has been read from the pump yet. Try again once it’s connected.")
        }
        let day = now.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("faBolus-pump-settings-\(day).txt")
        do {
            try PumpSettingsText.text(state, now: now).write(to: url, atomically: true, encoding: .utf8)
            return .file(url)
        } catch {
            appLog.error("pump settings not exported: \(error)")
            return .failed("The file couldn’t be made.")
        }
    }

    /// Deletes the copy and turns the switch off: what was added after would look whole and not be.
    func deletePumpLog() async {
        settings.keepsPumpLog = false
        settings.pumpLogHasGap = false
        await session.stopReadingWholeLogAgain()
        do { try await pumpLog?.remove() } catch { appLog.error("pump log not deleted: \(error)") }
    }
}
