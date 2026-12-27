import Foundation
import NightscoutUpload
import Testing
import faBolusCore

@testable import PhoneApp

/// The event log kept across restarts for the diagnostics export.
@MainActor
@Suite final class EventLogTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("events-\(UUID().uuidString)")
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func log(maxDayBytes: Int = EventLog.maxDayBytes, maxBytes: Int = EventLog.maxBytes) -> EventLog {
        EventLog(directory: folder, maxDayBytes: maxDayBytes, maxBytes: maxBytes) { [weak self] in
            self?.now ?? .distantPast
        }
    }

    private var files: [String] {
        let kept = folder.appendingPathComponent("event-log").path
        return ((try? FileManager.default.contentsOfDirectory(atPath: kept)) ?? []).sorted()
    }

    @Test func linesOutlastARestartOldestFirst() {
        log().add(.app, "started")
        now += 60
        let second = log()
        second.add(.nightscout, "glucose turned on")
        #expect(
            second.text == [
                "2027-01-15T08:00:00Z app: started", "2027-01-15T08:01:00Z nightscout: glucose turned on"
            ])
    }

    @Test func aRoutineLineIsCountedForAnHour() {
        let log = log()
        for _ in 0...60 {
            log.add(.history, "synced, nothing new", routine: true)
            now += 60
        }
        #expect(
            log.text == [
                "2027-01-15T08:00:00Z history: synced, nothing new",
                "2027-01-15T08:59:00Z history: synced, nothing new (59 more times since 2027-01-15T08:00:00Z)",
                "2027-01-15T09:00:00Z history: synced, nothing new"
            ])
        // One that isn't routine is written each time.
        log.add(.nightscout, "glucose turned on")
        log.add(.nightscout, "glucose turned on")
        #expect(log.text.count == 5)
    }

    @Test func oldDaysGoAndTheOldestFirstWhenThereIsTooMuch() {
        let log = log()
        for _ in 0..<20 {
            log.add(.app, "started")
            now += 86_400
        }
        #expect(files.count == EventLog.keptDays + 1 && files.last == "2027-02-03.log")

        let line = "2027-02-04T08:00:00Z app: started\n".utf8.count
        let small = self.log(maxDayBytes: line, maxBytes: line * 4)
        small.add(.app, "started")
        #expect(files == ["2027-02-01.log", "2027-02-02.log", "2027-02-03.log", "2027-02-04.log"])
    }

    @Test func aDayThatIsFullSaysSoOnceAndTheNextGoesOn() {
        let log = log(maxDayBytes: 200)
        for i in 0..<50 { log.add(.nightscout, "line \(i)") }
        #expect(log.text.last?.hasSuffix("its log is full") == true)
        #expect(log.text.count { $0.contains("full") } == 1 && log.text.count < 8)
        now += 86_400
        log.add(.app, "started")
        #expect(log.text.last?.hasSuffix("app: started") == true)
    }

    @Test func erasingLeavesNothingAndLoggingGoesOn() {
        let log = log()
        log.add(.history, "synced, nothing new", routine: true)
        log.erase()
        #expect(files.isEmpty && log.text == ["None kept"])
        log.add(.history, "synced, nothing new", routine: true)
        #expect(log.text.count == 1)
    }

    @Test func withNoFolderNothingIsKept() {
        let log = EventLog(directory: nil) { Date(timeIntervalSince1970: 0) }
        log.add(.app, "started")
        #expect(log.text == ["None kept"])
    }

    // MARK: Connections and errors

    @Test func theLogTellsHowThePumpsLinkWent() async {
        let phone = Phone()
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.link.isConnected })
        phone.mock.transport.pumpWalksAway()
        await phone.settle(model, rounds: 50)
        model.noteLink(.linkFailed(.pairingRejected))
        let lines = model.events.text
        let connected = lines.firstIndex { $0.hasSuffix("pump: connected") }
        let dropped = lines.firstIndex { $0.contains("pump: disconnected: linkLost") }
        #expect(connected != nil && dropped != nil && connected ?? 0 < dropped ?? 0)
        #expect(lines.last?.hasSuffix("pump: gave up connecting: pairingRejected") == true)
        await model.shutdown()
    }

    @Test func theLogTellsWhenAWatchComesAndGoes() async {
        let phone = Phone()
        let model = await phone.launch()
        phone.watch.connect()
        await phone.settle(model)
        #expect(model.events.text.contains { $0.hasSuffix("Garmin watch: connected") })
        await model.shutdown()
    }

    /// A problem's own words may name an account.
    @Test func aBackupCGMsProblemIsNamedWithoutItsWords() async {
        let phone = Phone()
        let model = await phone.launch()
        let trouble = GlucoseSourceState(
            latest: nil, status: .unavailable(.signInFailed("someone@example.com is locked")))
        model.noteBackup(trouble, after: nil)
        // Nothing changed.
        model.noteBackup(trouble, after: trouble)
        #expect(model.events.text.last?.hasSuffix("backup CGM: unavailable: signInFailed") == true)
        #expect(!model.events.text.contains { $0.contains("example.com") })
        await model.shutdown()
    }

    // MARK: An upload's line

    /// Treatments go first, so one that fails keeps readings waiting: the line says so.
    @Test func aFailedUploadSaysWhatItHeldBack() {
        var report = UploadReport(waiting: 15, failure: .server(500))
        report.lacked = .init(treatments: 3, readings: 12, newestReading: now)
        report.requests = [
            .init(collection: .treatments, records: 3, newest: now, seconds: 2.34, failure: .server(500))
        ]
        #expect(
            report.logLine(retryIn: 60)
                == "FAILED 3 treatments: error 500 after 2.3 s; still to send 3 treatments and 12 readings; "
                + "pump's newest reading here 2027-01-15T08:00:00Z; next try in 60 s")
    }

    @Test func anUploadThatWentSaysWhatWasSent() {
        var report = UploadReport()
        #expect(report.logLine(retryIn: 0) == nil)
        report.lacked = .init(treatments: 0, readings: 1, newestReading: now)
        report.requests = [
            .init(collection: .entries, records: 1, newest: now, seconds: 0.31),
            .init(collection: .devicestatus, records: 1, newest: now, seconds: 0.2)
        ]
        #expect(
            report.logLine(retryIn: 0)
                == "sent 1 reading, the newest from 2027-01-15T08:00:00Z, in 0.3 s; sent status in 0.2 s; "
                + "pump's newest reading here 2027-01-15T08:00:00Z")
    }

    /// The site's address, and what it says of itself, stay out of the log.
    @Test func aFailuresCodeNamesNoSite() {
        #expect(NightscoutFailure.redirected(to: "private.example").code == "redirected")
        #expect(!NightscoutFailure.tooOld("private 1").code.contains("private"))
        #expect(NightscoutFailure.server(502).code == "error 502")
    }
}
