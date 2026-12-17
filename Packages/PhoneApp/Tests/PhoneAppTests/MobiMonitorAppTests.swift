import Alerts
import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The app over the scripted Mobi, run with a test-only support that connects to it: what the phone shows for
/// a pump with no screen, its alerts through the alert pipeline, the recall warning, and the pairing steps.
@MainActor
@Suite struct MobiMonitorAppTests {
    /// The app's state takes the build's support from the session, before the first event as after.
    @Test func theAppsStateTakesTheSessionsSupport() async {
        let phone = Phone(profile: .mobi())
        let env = phone.mock.environment(directory: phone.directory, settings: phone.settings, paired: true)
        let model = AppModel(environment: env)
        #expect(model.pump.support == phone.mock.support)
        #expect(model.display.support == phone.mock.support)
        #expect(model.session.support == phone.mock.support)
        // The shipped app's support is this build's: a t:slim's phone.
        let tslim = Phone()
        let shipped = AppModel(
            environment: tslim.mock.environment(directory: tslim.directory, settings: tslim.settings, paired: true))
        #expect(shipped.pump.support == .thisBuild)
    }

    @Test func aMobiConnectsAndTheDashboardShowsWhatItsScreenWouldNot() async {
        let phone = Phone(profile: .mobi())
        let pump = phone.mock.pump
        pump.raisesNotices = true
        pump.tempRatePercent = 130
        pump.cartridgeFillStatus = 2
        pump.reservoirUnits = 35
        pump.charging = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.link == .connected })
        await phone.run(model, for: 30)
        #expect(model.pump.model == .mobi)
        #expect(!model.display.capabilities.hasOwnScreen)
        let display = model.pumpDisplay(now: model.now)
        #expect(display.reservoirIsLow)
        #expect(display.cartridgeStatus == "Low")
        #expect(display.cartridgeFill.map { abs($0 - 35.0 / 200) < 0.001 } == true)
        #expect(display.tempRate == "Temp rate 130%")
        #expect(display.tempRateTimeLeft != nil)
        #expect(display.battery?.isCharging == true)
        #expect(display.pumpClock(in: .gmt) != nil)
        #expect(display.maxBolusSetting == "25.0 U")
        // The wording points back to faBolus, never to a screen the pump doesn't have.
        #expect(!model.pumpWording.checkBeforeDosingAgain.contains("Check the pump."))
    }

    /// A Mobi's alarm reaches the alert pipeline and is posted, as a t:slim's is; its malfunction twin isn't.
    @Test func aMobisAlarmIsPostedAndItsTwinIsNot() async {
        let phone = Phone(profile: .mobi())
        phone.mock.pump.raisesNotices = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.link == .connected })
        phone.mock.pump.alarmBitmap = 1 << 5
        phone.mock.pump.malfunctionBitmap = 1 << 5
        #expect(await phone.until(model) { await phone.notifications.added.contains { $0.category == .pumpAlert } })
        #expect(model.pump.alerts?.value.contains { $0.isMalfunction } == false)
        #expect(model.pump.alerts?.value.contains { $0.kind == .alarm && $0.id == 5 } == true)
    }

    /// The pump-state card is for a paired pump whose display is the phone: never a paired t:slim, not even
    /// before its model is read back at launch (its empty state is an unknown pump, which has no screen either).
    @Test func thePumpStateCardIsOnlyForAPumpWhoseDisplayIsThePhone() async {
        let tslim = Phone()
        let env = tslim.mock.environment(directory: tslim.directory, settings: tslim.settings, paired: true)
        let fresh = AppModel(environment: env)
        fresh.pairing = MockPump.pairing
        #expect(fresh.display.model == .unknown)
        #expect(!fresh.showsPumpStateCard)
        let launched = await tslim.launch()
        #expect(await tslim.until(launched) { launched.pump.link == .connected })
        #expect(!launched.showsPumpStateCard)

        let mobi = Phone(profile: .mobi())
        let model = await mobi.launch()
        #expect(model.showsPumpStateCard)
    }

    /// A malfunction is posted once: its code, read after it, changes no notification, and a reconnect with
    /// the malfunction still standing posts nothing new.
    @Test func aMobisMalfunctionIsPostedOnceAndNotAgainOnReconnect() async {
        let phone = Phone(profile: .mobi())
        phone.mock.pump.raisesNotices = true
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pump.link == .connected })
        phone.mock.pump.highestAam = (9, 0x1234)
        phone.mock.pump.malfunctionBitmap = 1 << 9
        #expect(await phone.until(model) { model.pump.alerts?.value.contains { $0.faultCode == "9-0x1234" } == true })
        await phone.run(model, for: 10)
        // The alert itself, not the request that repeats it until acknowledged (a Mobi's alarms repeat).
        func malfunctionPosts() async -> Int {
            await phone.notifications.added.filter { $0.title == PumpMalfunctionCopy.title && $0.repeatsFor == nil }
                .count
        }
        #expect(await malfunctionPosts() == 1)
        // A Mobi reconnects at once: the drop shows as a second handshake.
        let handshakes = phone.mock.pump.arrivals(of: ApiVersionRequest.self).count
        phone.mock.transport.drop()
        #expect(await phone.until(model) { phone.mock.pump.arrivals(of: ApiVersionRequest.self).count > handshakes })
        #expect(await phone.until(model) { model.pump.link == .connected })
        await phone.run(model, for: 30)
        #expect(await malfunctionPosts() == 1)
    }

    /// A paired Mobi on the FDA's recall list is warned about until the user goes on with it, across launches;
    /// one not on the list never is.
    @Test func aRecalledMobiIsWarnedAboutUntilTheUserGoesOn() async {
        let phone = Phone(profile: .mobi())
        phone.mock.pump.serialNumber = 1_283_512
        let model = await phone.launch()
        #expect(await phone.until(model) { model.pairing?.trustedSerial == 1_283_512 })
        #expect(model.recallWarning?.serial == 1_283_512)
        #expect(model.recallWarning?.message.contains(PumpMalfunctionCopy.supportPhone) == true)
        model.acknowledgeRecall()
        #expect(model.recallWarning == nil)
        await model.shutdown()
        let again = await phone.launch()
        #expect(again.recallWarning == nil)

        let clean = Phone(profile: .mobi())
        let cleanModel = await clean.launch()
        #expect(await clean.until(cleanModel) { cleanModel.pairing?.trustedSerial == 1693 })
        #expect(cleanModel.recallWarning == nil)
    }

    /// The pairing step a found pump advertises moves with it; an advertisement without one leaves it.
    @Test func aFoundPumpsPairingStepFollowsItsAdvertisements() async {
        let phone = Phone(profile: .mobi())
        let model = await phone.launch(paired: false)
        let id = UUID()
        await model.handle(.pumpFound(peripheralID: id, name: "Tandem Mobi 1", model: .mobi, rssi: -50))
        #expect(model.pumpsFound.first?.pairingStep == nil)
        await model.handle(
            .pumpFound(peripheralID: id, name: "Tandem Mobi 1", model: .mobi, rssi: -50, pairingStep: .onChargingPad))
        #expect(model.pumpsFound.first?.pairingStep == .onChargingPad)
        #expect(MobiPairingPhase.current(steps: model.pumpsFound.map(\.pairingStep)) == .pressButtonTwice)
        await model.handle(.pumpFound(peripheralID: id, name: "Tandem Mobi 1", model: .mobi, rssi: -48))
        #expect(model.pumpsFound.first?.pairingStep == .onChargingPad)
        await model.handle(
            .pumpFound(peripheralID: id, name: "Tandem Mobi 1", model: .mobi, rssi: -48, pairingStep: .readyForCode))
        #expect(MobiPairingPhase.current(steps: model.pumpsFound.map(\.pairingStep)) == .enterCode)
        #expect(model.pumpsFound.count == 1)
    }

    /// A pump's fixed code is kept only when saved, and goes when the user unsaves it.
    @Test func theFixedPairingCodeIsKeptOnlyWhenSaved() async {
        let phone = Phone(profile: .mobi())
        let model = await phone.launch(paired: false)
        #expect(model.savedPairingCode == nil)
        model.savePairingCode(ScriptedPump.mobiCode)
        #expect(model.savedPairingCode == ScriptedPump.mobiCode)
        await model.forgetPump()
        #expect(model.savedPairingCode == ScriptedPump.mobiCode)
        model.savePairingCode(nil)
        #expect(model.savedPairingCode == nil)
    }
}

/// The pump's own clock, as a pump with no screen shows it on the phone.
@Suite struct PumpClockDisplayTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let la = TimeZone(identifier: "America/Los_Angeles")!

    func display(pumpTime: UInt32, model: faBolusCore.PumpModel = .mobi) -> PumpDisplay {
        var state = PumpState(support: PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2]))
        state.model = model
        state.pumpTime = Observed(
            pumpTime, measuredAt: now.addingTimeInterval(-60), receivedAt: now.addingTimeInterval(-60))
        return PumpDisplay(
            pump: state, freshness: .standard, unit: .mgdl, showUnitLabels: false, lastAutoCorrection: nil, now: now)
    }

    /// The phone's local time now, in the pump's seconds since 2008.
    var phoneLocal: UInt32 { UInt32(now.timeIntervalSince1970 - 8 * 3600 - 1_199_145_600) }

    @Test func thePumpsClockShowsItsWallTimeAndHowFarItIsFromThePhone() {
        // Read a minute ago, in step with the phone.
        #expect(display(pumpTime: phoneLocal - 60).pumpClock(in: la)?.contains("the phone") == false)
        let behind = display(pumpTime: phoneLocal - 60 - 180).pumpClock(in: la)
        #expect(behind?.hasSuffix("3 min behind the phone") == true)
        let ahead = display(pumpTime: phoneLocal - 60 + 2 * 3600 + 60).pumpClock(in: la)
        #expect(ahead?.hasSuffix("2 h 1 min ahead of the phone") == true)
        #expect(
            display(pumpTime: phoneLocal - 60 - 3 * 86400).pumpClock(in: la)?.hasSuffix("3 days behind the phone")
                == true)
        // A t:slim keeps its own clock on its own screen.
        #expect(display(pumpTime: phoneLocal, model: .tslimX2).pumpClock(in: la) == nil)
    }
}
