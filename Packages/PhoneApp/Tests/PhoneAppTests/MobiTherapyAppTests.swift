import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// Stopping and resuming insulin and the cartridge steps through the app, in Tandem's Mobi app's words. A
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
        #expect(resumed.title == "Cartridge Not Installed")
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
