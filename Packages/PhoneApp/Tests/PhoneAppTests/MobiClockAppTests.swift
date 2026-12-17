import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's clock follows the phone's through the app: the session is told the settings allow it, the change
/// is announced and logged, and the phone's read-only switch stops it. A t:slim's clock is never written.
@MainActor
@Suite struct MobiClockAppTests {
    /// The phone's local time now on the pump's scale, less `behind` seconds.
    static func pumpTime(_ phone: Phone, behind: Int64) -> UInt32 {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let local =
            Int64(now.timeIntervalSince(InsulinDeliveryProfile.pumpEpoch))
            + Int64(TimeZone.autoupdatingCurrent.secondsFromGMT(for: now))
        return UInt32(truncatingIfNeeded: local - behind)
    }

    func launched(_ profile: ScriptedPump.Profile, behind: Int64, readOnly: Bool = false) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.wallClockAtStart = Self.pumpTime(phone, behind: behind)
        let model = await phone.launch()
        // Before the link has held: no clock change can have started.
        if readOnly { model.settings.phoneReadOnly = true }
        _ = await phone.until(model) { model.pump.link == .connected }
        return (phone, model)
    }

    @Test func aMobisClockFollowsThePhoneWithANoticeAndALogbookEntry() async {
        let (phone, model) = await launched(.mobi(), behind: 3600)
        #expect(await phone.until(model) { !phone.mock.pump.clockSetTo.isEmpty })
        #expect(await phone.until(model) { model.logbook.contains { $0.category == .clock } })
        #expect(await phone.notifications.added.contains { $0.category == .pumpClock })
        #expect(model.switchableAlertCategories.contains(.pumpClock))
    }

    @Test func readOnlyStopsIt() async {
        let (phone, model) = await launched(.mobi(), behind: 3600, readOnly: true)
        await phone.run(model, for: 60)
        #expect(phone.mock.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
    }

    @Test func aTslimsClockIsNeverWritten() async {
        let (phone, model) = await launched(.tslimX2(), behind: 3600)
        await phone.run(model, for: 60)
        #expect(phone.mock.pump.arrivals(of: ChangeTimeDateRequest.self).isEmpty)
        #expect(!model.switchableAlertCategories.contains(.pumpClock))
    }
}
