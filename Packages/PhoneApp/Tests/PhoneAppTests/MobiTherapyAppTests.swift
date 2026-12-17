import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Stopping and resuming insulin and the cartridge steps through the app, with the meaning of Tandem's Mobi app's texts. A
/// t:slim is offered neither.
@MainActor
@Suite struct MobiTherapyAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        return (phone, model)
    }

    @Test func stopAndResume() async {
        let (phone, model) = await connected(.mobi())
        #expect(model.managesInsulin && model.managesCartridge)
        var message = ""
        await phone.driving(model) { message = await model.stopInsulin() }
        #expect(message == PumpTherapyCopy.stopped)
        #expect(await phone.until(model) { model.insulinStopped })
        var resumed: (title: String?, message: String) = (nil, "")
        await phone.driving(model) { resumed = await model.resumeInsulin() }
        #expect(resumed.message == PumpTherapyCopy.resumed)
    }

    @Test func aResumeWithoutACartridgeIsRefusedInTandemsWords() async {
        let (phone, model) = await connected(.mobi()) {
            $0.suspended = true
            $0.cartridgeLoaded = false
        }
        var resumed: (title: String?, message: String) = (nil, "")
        await phone.driving(model) { resumed = await model.resumeInsulin() }
        #expect(resumed.title == ResumeRefusal.cartridgeNotInstalled.title)
        #expect(phone.mock.pump.arrivals(of: ResumePumpingRequest.self).isEmpty)
    }

    @Test func aCartridgeStepAndItsProgress() async {
        let (phone, model) = await connected(.mobi()) { $0.suspended = true }
        #expect(await model.deliveringTherapy() == false)
        var ok = false
        await phone.driving(model) { ok = await model.cartridgeStep(.startChange) }
        #expect(ok)
        #expect(await phone.until(model) { model.cartridgeProgress.contains(.readyForCartridge) })
    }

    /// The pump's prime-limit pause during a tubing fill brings up the "let go of the button" modal; its OK
    /// acknowledges the alert with the same bytes Tandem's app sends, and the modal goes once the pump has taken
    /// it. An incomplete tubing fill comes after it.
    @Test func theFillModalsAreAcknowledgedOnThePhone() async throws {
        let (phone, model) = await connected(.mobi()) {
            $0.suspended = true
            $0.raisesNotices = true
        }
        phone.mock.pump.alertBitmap =
            (1 << UInt64(FillAlert.primeLimit.alertId))
            | (1 << UInt64(FillAlert.incompleteTubing.alertId))
        #expect(await phone.until(model) { model.fillAlert != nil })
        let alert = try #require(model.fillAlert)
        #expect(FillAlert(alert) == .primeLimit)
        #expect(FillAlert(alert)?.title == "Let go of the button")
        var acknowledged = false
        await phone.driving(model) { acknowledged = await model.acknowledgeFillAlert(alert) }
        #expect(acknowledged)
        #expect(
            phone.mock.pump.arrivals(of: DismissNotificationRequest.self).last?.cargo
                == DismissNotificationRequest.acknowledgingPrimeLimit().cargo)
        #expect(await phone.until(model) { model.fillAlert.flatMap(FillAlert.init) == .incompleteTubing })
        let next = try #require(model.fillAlert)
        await phone.driving(model) { acknowledged = await model.acknowledgeFillAlert(next) }
        #expect(acknowledged)
        #expect(
            phone.mock.pump.arrivals(of: DismissNotificationRequest.self).last?.cargo
                == DismissNotificationRequest.acknowledgingIncompleteTubing().cargo)
        #expect(model.fillAlert == nil)
    }

    /// A t:slim never shows them.
    @Test func aTslimShowsNoFillModal() async {
        let (phone, model) = await connected(.tslimX2()) { $0.raisesNotices = true }
        phone.mock.pump.alertBitmap = 1 << UInt64(FillAlert.primeLimit.alertId)
        #expect(await phone.until(model) { model.display.alerts?.value.contains { $0.id == 49 } == true })
        #expect(model.fillAlert == nil)
    }

    /// Read-only stops a resume and a cartridge step, never a stop.
    @Test func readOnlyStopsAResumeButNotAStop() async {
        let (phone, model) = await connected(.mobi())
        model.settings.phoneReadOnly = true
        var message = ""
        await phone.driving(model) { message = await model.stopInsulin() }
        #expect(message == PumpTherapyCopy.stopped)
        var resumed: (title: String?, message: String) = (nil, "")
        await phone.driving(model) { resumed = await model.resumeInsulin() }
        #expect(resumed.message == PumpTherapyCopy.notResumed)
        #expect(phone.mock.pump.arrivals(of: ResumePumpingRequest.self).isEmpty)
        #expect(!(await model.cartridgeStep(.startChange)))
    }

    @Test func aTslimIsOfferedNeither() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.managesInsulin && !model.managesCartridge)
        await phone.driving(model) { _ = await model.stopInsulin() }
        #expect(phone.mock.pump.arrivals(of: SuspendPumpingRequest.self).isEmpty)
    }
}
