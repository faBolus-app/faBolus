import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A temp rate from the phone, through the app: offered on a pump with no screen beside the Actions tab, planned
/// over the active profile, sent through the policy, and stopped. A t:slim is offered none.
@MainActor
@Suite struct MobiTempBasalAppTests {
    func connected(_ profile: ScriptedPump.Profile, configure: (ScriptedPump) -> Void = { _ in }) async
        -> (Phone, AppModel)
    {
        let phone = Phone(profile: profile)
        configure(phone.mock.pump)
        let model = await phone.launch()
        _ = await phone.until(model) { model.pump.link == .connected }
        await phone.run(model, for: 25)
        _ = await phone.until(model) { model.pump.profile != nil }
        return (phone, model)
    }

    @Test func aMobiOffersTheActionsTabAndATempRate() async {
        let (_, model) = await connected(.mobi())
        #expect(model.offersActionsTab && model.offersTempBasal && model.canOpenTempBasal)
    }

    /// The scripted profile is one 0.8 U/hr segment: 10 % would be 0.08 U/hr, under the pump's lowest, so the
    /// plan raises it; 100 % can't start.
    @Test func thePlanKeepsThePercentInsideThePumpsRates() async {
        let (_, model) = await connected(.mobi())
        let low = model.tempBasalPlan(percent: 10, minutes: 60)
        #expect(low.percent == 13 && low.adjustment == .raisedToLowest && low.canStart)
        #expect(low.stretches.first?.basalUnitsPerHour == 0.8)
        #expect(!model.tempBasalPlan(percent: 100, minutes: 60).canStart)
        let zero = model.tempBasalPlan(percent: 0, minutes: 60)
        #expect(zero.note == TempBasalCopy.zero && zero.canStart)
    }

    @Test func startAndStop() async {
        let (phone, model) = await connected(.mobi())
        var result = TempBasalResult(succeeded: false, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result == TempBasalResult(succeeded: true, message: TempBasalCopy.started(percent: 50, minutes: 30)))
        #expect(await phone.until(model) { model.runningTempRate?.percent == 50 })
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(result.succeeded && result.message == TempBasalCopy.stopped)
        #expect(await phone.until(model) { model.runningTempRate == nil })
    }

    /// A percent the plan would change isn't sent as it is: the screen shows the change first.
    @Test func aPercentThePlanChangesIsNotSent() async {
        let (phone, model) = await connected(.mobi())
        var result = TempBasalResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 10, minutes: 30) }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }

    @Test func thePumpsReasonIsSaid() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRateResult = 2 }
        var result = TempBasalResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(result == TempBasalResult(succeeded: false, message: TempBasalCopy.notStarted(.pumpCannotStartNow)))
    }

    @Test func readOnlyStopsBoth() async {
        let (phone, model) = await connected(.mobi()) { $0.tempRatePercent = 150 }
        model.settings.phoneReadOnly = true
        var result = TempBasalResult(succeeded: true, message: "")
        await phone.driving(model) { result = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(!result.succeeded)
        await phone.driving(model) { result = await model.stopTempBasal() }
        #expect(!result.succeeded)
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: StopTempRateRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNone() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.offersActionsTab && !model.offersTempBasal && !model.canOpenTempBasal)
        await phone.driving(model) { _ = await model.startTempBasal(percent: 50, minutes: 30) }
        #expect(phone.mock.pump.arrivals(of: SetTempRateRequest.self).isEmpty)
    }
}
