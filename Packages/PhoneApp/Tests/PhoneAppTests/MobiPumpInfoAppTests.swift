import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The information rows for a pump with no screen, through the app: its version read for the information screen and
/// each processor's software read on connecting, its maker's user guide linked, its CGM alert levels on the chart
/// when asked for, and its alarms full screen until acknowledged, which sends the pump its dismissal. A t:slim gets
/// none of them.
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

    /// A read that doesn't come back keeps the last numbers and says they are from an earlier one; the next good read
    /// clears that.
    @Test func aFailedReadKeepsTheLastNumbersAndSaysSo() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpInfo() }
        let read = model.pumpVersionInfo
        #expect(read != nil && !model.pumpVersionReadFailed)
        phone.mock.pump.nextAnswers[MessageKey(PumpVersionRequest.self)] = [.silent]
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo == read && model.pumpVersionReadFailed)
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(!model.pumpVersionReadFailed)
    }

    /// Forgetting the pump forgets its numbers, so another pump's screen never shows them.
    @Test func forgettingThePumpForgetsItsVersion() async {
        let (phone, model) = await connected(.mobi())
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo != nil)
        await phone.driving(model) { _ = await model.forgetPump(chargingPadWarned: true) }
        #expect(model.pumpVersionInfo == nil)
    }

    /// Each processor's software, read as a Mobi connects with no screen open, is there for the information screen,
    /// and goes with the pump when it is forgotten.
    @Test func aMobisProcessorSoftwareIsReadOnConnecting() async {
        let (phone, model) = await connected(.mobi())
        #expect(await phone.until(model) { model.pumpSoftwareVersions != nil })
        let scripted = PumpSoftwareVersions(arm: "1.0.0-arm", ble: "1.0.0-ble", msp: "1.0.0-msp")
        #expect(model.pumpSoftwareVersions == scripted)
        await phone.driving(model) { _ = await model.forgetPump(chargingPadWarned: true) }
        #expect(model.pumpSoftwareVersions == nil)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersPumpInfo)
        #expect(model.pumpSoftwareVersions == nil)
        #expect(phone.mock.pump.arrivals(of: CommonSoftwareInfoRequest.self).isEmpty)
        let before = phone.mock.pump.arrivals(of: PumpVersionRequest.self).count
        await phone.driving(model) { await model.refreshPumpInfo() }
        #expect(model.pumpVersionInfo == nil)
        #expect(phone.mock.pump.arrivals(of: PumpVersionRequest.self).count == before)
        #expect(model.pumpUserGuideURL == nil)
        #expect(!model.offersChartAlertLevels)
    }

    // MARK: - The user guide

    @Test func aMobiLinksItsUserGuide() async {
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

    /// A Mobi's alarm comes up full screen; Acknowledge closes it, stops the repeat and sends the pump its dismissal
    /// as the Alerts tab's Dismiss does, after which the pump's read has the alarm gone.
    @Test func aMobisAlarmComesUpFullScreenUntilAcknowledged() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        #expect(alarm.identifier == AlertEngine.pumpAlertIdentifier(Self.alarm))
        var outcome: DismissOutcome?
        await phone.driving(model) { outcome = await model.acknowledgeAlarmScreen(alarm) }
        #expect(outcome == .cleared)
        #expect(await phone.until(model) { model.alarmScreen == nil })
        // The alarm's id and the alarm kind (2), as the Alerts tab's Dismiss sends them.
        let sent = phone.mock.pump.arrivals(of: DismissNotificationRequest.self).map { Array($0.cargo.prefix(5)) }
        #expect(sent == [[3, 0, 0, 0, 2]])
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == false })
    }

    /// An alarm still up with the pump out of reach, or from before faBolus was closed, says when the pump last reported
    /// it; one the pump is reporting says nothing of its age.
    @Test func anAlarmNotReadNowSaysWhenItWas() async {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        #expect(model.alarmLastReport == nil)
        phone.mock.transport.pumpWalksAway()
        #expect(await phone.until(model) { model.pump.link != .connected })
        let read = model.pump.alerts?.receivedAt
        #expect(read != nil && model.alarmLastReport == read.map(AlarmLastReport.at))
        await model.shutdown()
        let again = await phone.launch()
        #expect(await phone.until(again) { again.alarmScreen != nil })
        #expect(again.alarmLastReport == .beforeLaunch)
        phone.mock.transport.pumpComesBack()
        #expect(await phone.until(again) { again.alarmLastReport == nil })
        #expect(again.alarmScreen != nil)
        await again.shutdown()
    }

    /// The pump refuses the dismissal, or never answers it: the alarm stays acknowledged in the app (closed, not
    /// repeating) and stays in the pump's alerts, its row saying the pump hasn't cleared it as after the Alerts
    /// tab's own Dismiss, until the pump no longer reports it.
    @Test(arguments: [(ScriptedPump.Answer.cargo([1]), DismissOutcome.refused), (.silent, .unconfirmed)])
    func theAcknowledgementStays(_ answer: ScriptedPump.Answer, _ expected: DismissOutcome) async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        // The pump keeps the alarm whatever it answers.
        phone.mock.pump.dismissLeavesAlert = true
        phone.mock.pump.answers[MessageKey(DismissNotificationRequest.self)] = answer
        var outcome: DismissOutcome?
        await phone.driving(model) { outcome = await model.acknowledgeAlarmScreen(alarm) }
        #expect(outcome == expected)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 1)
        #expect(model.alarmScreen == nil)
        #expect(model.pump.alerts?.value.contains { $0.kind == .alarm && $0.id == 3 } == true)
        let active = await model.alerts.snapshot.active.first { $0.identifier == alarm.identifier }
        #expect(active != nil && active?.repeatsUntilAcknowledged == false)
        let row = try #require(model.pump.alerts?.value.first { $0.kind == .alarm && $0.id == 3 })
        let said = expected == .refused ? model.pumpWording.clearRefused : model.pumpWording.clearUnanswered
        #expect(model.alertClearMessage(row) == said)

        // Gone from the pump, the row's message goes with it: raised again, the alarm starts with nothing said.
        phone.mock.pump.alarmBitmap = 0
        #expect(await phone.until(model) { model.alertClearMessage(row) == nil })
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == true })
        #expect(model.alertClearMessage(row) == nil)
    }

    /// The message an unaccepted Acknowledge leaves on the alarm's row goes the way the Alerts tab's own goes: a
    /// Dismiss from the tab the pump takes leaves nothing said.
    @Test func theAlertsTabsDismissReplacesTheAcknowledgementsMessage() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        phone.mock.pump.dismissLeavesAlert = true
        phone.mock.pump.answers[MessageKey(DismissNotificationRequest.self)] = .cargo([1])
        await phone.driving(model) { _ = await model.acknowledgeAlarmScreen(alarm) }
        let row = try #require(model.pump.alerts?.value.first { $0.kind == .alarm && $0.id == 3 })
        #expect(model.alertClearMessage(row) == model.pumpWording.clearRefused)

        phone.mock.pump.dismissLeavesAlert = false
        phone.mock.pump.answers[MessageKey(DismissNotificationRequest.self)] = nil
        var outcome: DismissOutcome?
        await phone.driving(model) { outcome = await model.dismiss(row) }
        #expect(outcome == .cleared)
        #expect(model.alertClearMessage(row) == nil)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 2)
    }

    /// Acknowledge pressed twice, or the Alerts tab's Dismiss pressed while Acknowledge's dismissal is with the pump,
    /// sends the pump one dismissal: a second, once the first has cleared the alarm, would be refused.
    @Test(arguments: [false, true])
    func aSecondPressSendsNoSecondDismissal(fromTheAlertsTab: Bool) async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        let row = try #require(model.pump.alerts?.value.first { $0.kind == .alarm && $0.id == 3 })
        let first = Task { await model.acknowledgeAlarmScreen(alarm) }
        let second = Task { () -> DismissOutcome? in
            if fromTheAlertsTab { return await model.dismiss(row) }
            return await model.acknowledgeAlarmScreen(alarm)
        }
        await phone.run(model, for: 5)
        let firstOutcome = await first.value
        let secondOutcome = await second.value
        let outcomes = [firstOutcome, secondOutcome]
        #expect(outcomes.filter { $0 == .cleared }.count == 1)
        #expect(outcomes.filter { $0 == nil }.count == 1)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 1)
        #expect(!model.alertClearUnderWay(row))
        #expect(model.alertClearOutcomes.isEmpty)
    }

    /// A clear answered for an alarm the pump no longer reports leaves nothing on its row: raised again on the same
    /// bit, the alarm opens with nothing said.
    @Test func aClearForAnAlarmGoneKeepsNoResult() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == true })
        let row = try #require(model.pump.alerts?.value.first { $0.kind == .alarm && $0.id == 3 })
        // Gone from the pump by the time the clear is answered; the pump refuses a clear of an alarm it doesn't have.
        phone.mock.pump.alarmBitmap = 0
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == false })
        phone.mock.pump.answers[MessageKey(DismissNotificationRequest.self)] = .cargo([1])
        var outcome: DismissOutcome?
        await phone.driving(model) { outcome = await model.dismiss(row) }
        #expect(outcome == .refused)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).count == 1)
        #expect(model.alertClearOutcomes.isEmpty)

        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == true })
        #expect(model.alertClearMessage(row) == nil)
    }

    /// An alarm the pump stopped reporting before Acknowledge is acknowledged in the app only: the pump is sent
    /// nothing, as the Alerts tab sends only for a row it lists.
    @Test func anAlarmThePumpNoLongerReportsIsSentNothing() async throws {
        let (phone, model) = await connected(.mobi())
        phone.mock.pump.alarmBitmap = 1 << 3
        #expect(await phone.until(model) { model.alarmScreen != nil })
        let alarm = try #require(model.alarmScreen)
        phone.mock.pump.alarmBitmap = 0
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.kind == .alarm } == false })
        var outcome: DismissOutcome?
        await phone.driving(model) { outcome = await model.acknowledgeAlarmScreen(alarm) }
        #expect(outcome == nil)
        #expect(phone.mock.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        let active = await model.alerts.snapshot.active.first { $0.identifier == alarm.identifier }
        #expect(active?.repeatsUntilAcknowledged != true)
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
