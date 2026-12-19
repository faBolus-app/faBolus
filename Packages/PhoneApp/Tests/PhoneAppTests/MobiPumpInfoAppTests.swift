import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The information rows for a pump with no screen, through the app: its version read for the information screen,
/// its maker's user guide linked, its CGM alert levels on the chart when asked for, and its alarms full screen
/// until acknowledged, sending nothing to the pump. A t:slim gets none of them.
@MainActor
@Suite struct MobiPumpInfoAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        phone.mock.pump.raisesNotices = true
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    // MARK: - Pump information

    @Test func aMobiReadsItsVersionForTheInformationScreen() async {
        let (phone, model) = await connected(.mobi()) { $0.partNumber = 1_005_678 }
        #expect(model.offersPumpInfo)
        #expect(model.pumpVersionInfo == nil)
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo?.serialNumber == 1693)
        #expect(model.pumpVersionInfo?.partNumber == 1_005_678)
        #expect(model.pumpVersionInfo?.modelNumber == 1_004_000)
        #expect(!model.pumpVersionReading)
    }

    /// Forgetting the pump forgets its numbers, so another pump's screen never shows them.
    @Test func forgettingThePumpForgetsItsVersion() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo != nil)
        await phone.driving(model) { _ = await model.forgetPump(chargingPadWarned: true) }
        #expect(model.pumpVersionInfo == nil)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpInfo)
        let before = phone.mock.pump.arrivals(of: PumpVersionRequest.self).count
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo == nil)
        #expect(phone.mock.pump.arrivals(of: PumpVersionRequest.self).count == before)
        #expect(model.pumpUserGuideURL == nil)
        #expect(!model.offersChartAlertLevels)
    }

    // MARK: - The user guide

    @Test func aMobiLinksTandemsUserGuide() async {
        let (_, model) = await connected(.mobi())
        #expect(model.pumpUserGuideURL == URL(string: PumpUserGuide.mobiAddress))
        #expect(model.pumpUserGuideURL?.scheme == "https")
    }

    // MARK: - The chart's CGM alert levels

    /// Off by default; turned on, the chart draws the pump's high and low levels once read, and one turned off on the
    /// pump isn't drawn.
    @Test func theChartDrawsThePumpsAlertLevelsWhenAsked() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmLowAlert = (false, 80, 0) }
        #expect(model.offersChartAlertLevels)
        #expect(!model.settings.showPumpCGMAlertLimits)
        #expect(model.chartAlertLevels.isEmpty)
        model.settings.showPumpCGMAlertLimits = true
        await phone.driving(model) { await model.readChartAlertLevelsIfNeeded() }
        #expect(await phone.until(model) { model.pumpCGMGlucoseAlerts != nil })
        #expect(model.chartAlertLevels == [ChartAlertLevel(kind: .high, mgdl: 200)])
        // Once read, the chart doesn't ask again: the alerts' own screens and saves read them.
        let reads = phone.mock.pump.arrivals(of: CGMGlucoseAlertSettingsRequest.self).count
        await phone.driving(model) { await model.readChartAlertLevelsIfNeeded() }
        #expect(phone.mock.pump.arrivals(of: CGMGlucoseAlertSettingsRequest.self).count == reads)
        model.settings.showPumpCGMAlertLimits = false
        #expect(model.chartAlertLevels.isEmpty)
    }

    // MARK: - The full-screen alarm

    static let alarm = PumpAlert(id: 3, kind: .alarm, title: "")

    /// A Mobi's alarm comes up full screen; Acknowledge closes it and stops the repeat, sends the pump nothing, and
    /// leaves the alarm in the pump's alerts and its notification held.
    @Test func aMobisAlarmComesUpFullScreenUntilAcknowledged() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        #expect(alarm.identifier == AlertEngine.pumpAlertIdentifier(Self.alarm))
        await phone.driving(model) { await model.acknowledgeAlarmScreen(alarm) }
        #expect(await phone.until(model) { model.alarmScreen == nil })
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        #expect(model.pump.alerts?.value.contains { $0.kind == .alarm && $0.id == 3 } == true)
        let active = await model.alerts.snapshot.active.first { $0.identifier == alarm.identifier }
        #expect(active != nil && active?.repeatsUntilAcknowledged == false)
    }

    /// A malfunction's own message comes first: the alarm beside it waits until that closes.
    @Test func aMalfunctionsMessageComesFirst() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        phone.mock.pump.highestAam = (9, 0x1234)
        phone.mock.pump.malfunctionBitmap = 1 << 9
        #expect(await phone.until(model) { model.malfunctionScreen != nil })
        #expect(model.alarmScreen == nil)
        let malfunction = try #require(model.malfunctionScreen)
        await phone.driving(model) { await model.closeMalfunctionScreen(malfunction) }
        #expect(await phone.until(model) { model.alarmScreen?.alert.id == 3 })
    }

    /// A t:slim sounds its own alarms: nothing comes up on the phone.
    @Test func aTslimsAlarmStaysInTheList() async {
        let phone = Phone()
        phone.mock.pump.alarmBitmap = 1 << 3
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == true }
        await phone.run(model, for: 5)
        #expect(model.alarmScreen == nil)
    }

    // MARK: - Software licences

    /// Every component names its licence and copyright once, and a licence whose text the app doesn't carry links
    /// it.
    @Test func theLicenceListIsComplete() {
        let components = SoftwareLicences.components
        #expect(!components.isEmpty)
        #expect(Set(components.map(\.id)).count == components.count)
        for component in components {
            #expect(!component.copyright.isEmpty && !component.use.isEmpty && !component.source.isEmpty)
            switch component.licence {
            case .mit, .proprietary: #expect(component.licence.textURL == nil)
            case .apache2OrGPL2, .ccBySA3: #expect(component.licence.textURL?.scheme == "https")
            }
        }
        #expect(components.contains { $0.name == "TandemKit" && $0.licence == .mit })
        #expect(components.contains { $0.name == "Mbed TLS" && $0.licence == .apache2OrGPL2 })
    }
}
