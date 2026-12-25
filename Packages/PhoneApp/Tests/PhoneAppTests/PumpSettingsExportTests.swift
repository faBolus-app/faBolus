import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The pump's settings and profiles as a text file.
@MainActor
// One at a time: the file is named by its day alone.
@Suite(.serialized) struct PumpSettingsExportTests {
    private func connected(_ profile: ScriptedPump.Profile) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.profiles = [
            ScriptedProfile(), ScriptedProfile(id: 2, name: "Weekend", segments: [.init(startMinute: 390)])
        ]
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 40)
        return (phone, model)
    }

    private func exported(_ phone: Phone, _ model: AppModel) async throws -> String {
        var result: AppModel.SettingsExport?
        await phone.driving(model) { result = await model.exportPumpSettings() }
        guard case .file(let url)? = result else { throw CocoaError(.fileNoSuchFile) }
        defer { try? FileManager.default.removeItem(at: url) }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// Without the user having opened any of the pages that read them.
    @Test func aMobisFileHasEveryProfileAndSetting() async throws {
        let (phone, model) = await connected(.mobi())
        #expect(model.pumpReminders == nil && model.personalProfiles == nil)
        let text = try await exported(phone, model)
        for title in [
            "Pump: Mobi", "Profile \"Weekday\", in use (read ", "Profile \"Weekend\" (read ", "  From 06:30: basal ",
            "Limits (read ", "  Maximum bolus: ", "Control-IQ (read ", "Sleep schedules (read ",
            "Low insulin and Auto-Off (read ", "Glucose alerts (read ", "  High: ", "Reminders (read ",
            "  Meal bolus 4: ", "Alert snooze (read ", "Sounds (read ", "Button bolus (read "
        ] {
            #expect(text.contains(title), "\(title)\n\(text)")
        }
        #expect(!text.contains("Not read from the pump"), "\(text)")
        let writes = phone.mock.pump.arrivals(of: SetLowInsulinAlertRequest.self).count
        #expect(writes == 0)
    }

    /// It isn't asked what only a Mobi has, and the file says so.
    @Test func aTslimsFileNamesWhatWasNotRead() async throws {
        let (phone, model) = await connected(.tslimX2())
        let text = try await exported(phone, model)
        #expect(text.contains("Profile \"Weekday\", in use (read ") && text.contains("Low insulin and Auto-Off (read "))
        let missing = try #require(text.components(separatedBy: "isn't the same as off:").dropFirst().first)
        #expect(missing.contains("Other profiles") && missing.contains("Reminders"))
        #expect(phone.mock.pump.arrivals(of: RemindersRequest.self).isEmpty)
    }

    @Test func withNothingReadThereIsNoFile() async {
        let model = await Phone().launch(paired: false)
        guard case .failed = await model.exportPumpSettings() else {
            Issue.record("a file of nothing")
            return
        }
    }

    @Test func numbersAndTimesReadTheSameEverywhere() {
        var pump = PumpState()
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        pump.profile = Observed(
            InsulinDeliveryProfile(
                profileID: 1, name: "A", insulinDurationMinutes: 270, carbEntryEnabled: false,
                segments: [
                    .init(
                        startMinute: 0, basalUnitsPerHour: 0.825, carbRatio: 9.5, targetMgdl: nil,
                        insulinSensitivity: 45)
                ], wallClockOffset: 0), measuredAt: at, receivedAt: at)
        pump.maxBolusUnits = Observed(12.5, measuredAt: at, receivedAt: at)
        let text = PumpSettingsText.text(pump, now: at.addingTimeInterval(120), timeZone: .gmt)
        #expect(text.contains("  Maximum bolus: 12.5 U\n  Maximum basal: not read\n"))
        #expect(text.hasPrefix("Pump settings, exported from faBolus 2027-01-15 08:02\n"))
        #expect(
            text.contains(
                """
                Profile "A", in use (read 2027-01-15 08:00)
                  Insulin duration: 4.5 hours
                  Carbs: off
                  From 00:00: basal 0.825 U/h, carb ratio 1 U to 9.5 g, correction factor 1 U to 45 mg/dL, target not set
                """))
    }
}
