import Foundation
import PumpScript
import StatusContent
import Testing
import faBolusCore

@testable import PhoneApp
@testable import PumpSession

/// The controls outside the app: what each shows is what is, and a tap goes the way the app's own switch does.
@MainActor
@Suite struct ControlsTests {
    private func shown(_ control: StatusControl, _ phone: Phone, _ model: AppModel) -> ControlsState.Shown {
        model.environment.statusStore.loadControls().shown(control, at: phone.mock.clock.date)
    }

    private func connected(_ profile: ScriptedPump.Profile = .mobi(), allowed: Bool = true) async -> (Phone, AppModel) {
        let phone = Phone(profile: profile)
        phone.mock.pump.controlIQEnabled = true
        let model = await phone.launch()
        model.settings.controlIQFollowsFocus = allowed
        await model.settingsChanged()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.controlIQ != nil && model.pump.cgmSessionActive != nil }
        await phone.run(model, for: 1)
        return (phone, model)
    }

    @Test func quietIsShownAndSet() async throws {
        let (phone, model) = await connected()
        #expect(shown(.quiet, phone, model) == .init(isOn: false, text: "Off"))
        await phone.driving(model) { try? await model.setControl(.quiet, on: true) }
        #expect(model.isQuiet && shown(.quiet, phone, model).isOn)
        await phone.driving(model) { try? await model.setControl(.quiet, on: false) }
        #expect(!model.isQuiet && !shown(.quiet, phone, model).isOn)
        // Its end shows without the app saying so again.
        model.turnOnQuiet(until: phone.mock.clock.date.addingTimeInterval(3600))
        let saved = model.environment.statusStore.loadControls()
        #expect(saved.shown(.quiet, at: phone.mock.clock.date).isOn)
        #expect(!saved.shown(.quiet, at: phone.mock.clock.date.addingTimeInterval(3601)).isOn)
    }

    /// Turned off while the run still waits for the pump's Sleep schedule, it stays off; so does a later end set by hand.
    @Test func quietTurnedOffDuringTheWaitStaysOff() async {
        let phone = Phone(profile: .mobi())
        phone.mock.pump.inRange = false
        let model = await phone.launch()
        #expect(model.isAwaitingFirstPumpRead)
        var seconds = 0
        let end = await model.turnOnQuietUntilWake {
            seconds += 1
            if seconds == 3 { model.turnOffQuiet() }
        }
        #expect(seconds > 3 && end == nil && !model.isQuiet)
        let longer = phone.mock.clock.date.addingTimeInterval(3 * 86400)
        _ = await model.turnOnQuietUntilWake { model.turnOnQuiet(until: longer) }
        #expect(model.settings.quietUntil == longer)
    }

    @Test func exerciseGoesToThePumpAndIsLogged() async {
        let (phone, model) = await connected()
        #expect(shown(.exercise, phone, model) == .init(isOn: false, text: "Off"))
        await phone.driving(model) { try? await model.setControl(.exercise, on: true) }
        #expect(phone.mock.pump.modesSet == [3])
        #expect(shown(.exercise, phone, model).isOn && !shown(.sleep, phone, model).isOn)
        let logged = await phone.until(model) {
            model.logbook.contains {
                $0.title == "Control-IQ Exercise on" && $0.detail.hasPrefix("From a control.")
            }
        }
        #expect(logged)
        await phone.driving(model) { try? await model.setControl(.exercise, on: false) }
        #expect(phone.mock.pump.modesSet == [3, 4] && !shown(.exercise, phone, model).isOn)
    }

    /// Off in Focus and Shortcuts, and on a pump with its own screen: nothing is sent, and the switch goes back.
    @Test(arguments: [true, false]) func whereItMayNotNothingIsSent(mobi: Bool) async {
        let (phone, model) = await connected(mobi ? .mobi() : .tslimX2(), allowed: !mobi)
        #expect(shown(.sleep, phone, model) == .init(isOn: false, text: mobi ? "Off in faBolus" : "Use the pump"))
        await phone.driving(model) {
            await #expect(throws: StatusControlActions.Failure.self) { try await model.setControl(.sleep, on: true) }
        }
        #expect(phone.mock.pump.modesSet.isEmpty)
    }

    /// An "on" from long ago isn't shown as on.
    @Test func anOldReportIsNotKnown() async {
        let (phone, model) = await connected()
        await phone.driving(model) { try? await model.setControl(.exercise, on: true) }
        let saved = model.environment.statusStore.loadControls()
        let later = phone.mock.clock.date.addingTimeInterval(24 * 3600)
        #expect(saved.shown(.exercise, at: later) == .init(isOn: false, text: "Not known"))
    }
}

/// Lending the Apple Watch the Dexcom Share sign-in: only while the user has that on, and never past the account's end.
@MainActor
@Suite struct WatchDexcomTests {
    @Test func itIsLentOnlyWhileItIsOnAndThere() async throws {
        let phone = Phone(profile: .tslimX2())
        let model = await phone.launch()
        #expect(!model.settings.appleWatchDexcom.isOn && model.settings.appleWatchDexcom.revision == 0)
        model.setAppleWatchDexcom(true)
        #expect(!model.settings.appleWatchDexcom.isOn, "no account to lend")
        try await model.saveShareAccount(username: "someone", password: "one", region: .ous)
        #expect(model.dexcomForWatch == nil && model.settings.appleWatchDexcom.revision == 0, "off, so nothing to tell")
        model.setAppleWatchDexcom(true)
        let first = model.settings.appleWatchDexcom.revision
        #expect(first > 0 && model.dexcomForWatch?.password == "one")
        try await model.saveShareAccount(username: "someone", password: "two", region: .ous)
        let second = model.settings.appleWatchDexcom.revision
        #expect(second > first && model.dexcomForWatch?.password == "two")
        // The sensor's switch is news to the watch, but no sign-in to try again.
        model.setAppleWatchReadsSensor(true)
        #expect(model.settings.appleWatchDexcom.revision > second)
        #expect(model.settings.appleWatchDexcom.accountRevision == second)
        model.setAppleWatchDexcom(false)
        #expect(model.settings.appleWatchDexcom.revision > second && model.dexcomForWatch == nil)
        // Kept between launches, so that the watch is told of the end even if it wasn't there for it.
        #expect(
            AppSettings(defaults: model.environment.settingsDefaults).appleWatchDexcom
                == model.settings.appleWatchDexcom)
    }

    @Test func deletingTheAccountTakesItBack() async throws {
        let phone = Phone(profile: .tslimX2())
        let model = await phone.launch()
        try await model.saveShareAccount(username: "someone", password: "one", region: .us)
        model.setAppleWatchDexcom(true)
        let lent = model.settings.appleWatchDexcom.revision
        _ = await model.fullReset(chargingPadWarned: true)
        #expect(!model.settings.appleWatchDexcom.isOn && model.settings.appleWatchDexcom.revision > lent)
        #expect(model.dexcomForWatch == nil)
    }
}
