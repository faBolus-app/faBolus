import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's sensor type and pairing its running G7 again, through the app: offered while no session runs, sent
/// through the policy, worded in faBolus's words with where the screen goes next. A t:slim is offered neither.
@MainActor
@Suite struct MobiSensorTypeAppTests {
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

    func stopped(_ pump: ScriptedPump) {
        pump.cgmSessionState = 0
        pump.cgmSensorType = 1
    }

    @Test func aG6IsTakenAndTheScreenGoesBack() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        #expect(model.canChangeCGMSensorType)
        #expect(model.cgmSensorChoices == [.g6, .g7])
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g6) }
        #expect(
            result
                == CGMSensorTypeResult(
                    succeeded: true, title: nil, message: CGMSensorTypeCopy.taken, next: .sensorControls))
        #expect(phone.mock.pump.sensorTypesSet == [1])
    }

    /// A G7 taken with no session running goes on to its pairing code, and the sensor shown is the pump's.
    @Test func aG7GoesOnToPairing() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(result?.succeeded == true && result?.next == .pairG7)
        #expect(await phone.until(model) { model.pumpCGMSensor == .g7 })
    }

    @Test func thePumpsReasonIsSaid() async {
        let (phone, model) = await connected(.mobi()) {
            stopped($0)
            $0.sensorTypeAcknowledgement = 3
        }
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(
            result
                == CGMSensorTypeResult(
                    succeeded: false, title: CGMSensorTypeCopy.notChangedTitle,
                    message: CGMSensorTypeCopy.notChanged(.malfunction), next: nil))
    }

    /// Not offered or sent while a session runs, as Tandem's Mobi app opens the screen only then.
    @Test func notWhileASessionRuns() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 1 }
        #expect(model.pumpCGMSessionRunning && !model.canChangeCGMSensorType)
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g7) }
        #expect(result?.succeeded == false)
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    @Test func readOnlyStopsIt() async {
        let (phone, model) = await connected(.mobi()) { stopped($0) }
        model.settings.phoneReadOnly = true
        var result: CGMSensorTypeResult?
        await phone.driving(model) { result = await model.setCGMSensorType(.g6) }
        #expect(result?.succeeded == false)
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
    }

    /// A running G7 is paired again from its own entry with the G7 pairing write.
    @Test func aRunningG7IsPairedAgain() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 3 }
        #expect(model.canRejoinG7)
        var result: DexcomResult?
        await phone.driving(model) { result = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(result?.message == DexcomCopy.g7Paired)
        #expect(phone.mock.pump.g7PairingCodes == [1234])
    }

    /// Not for a G6, nor a G7 with no session running (its pairing is in the sensor's controls then).
    @Test func rejoiningNeedsARunningG7() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSensorType = 3
            $0.cgmSessionState = 0
        }
        #expect(!model.canRejoinG7)
        await phone.driving(model) { _ = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(phone.mock.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
    }

    @Test func aTslimIsOfferedNeither() async {
        let (phone, model) = await connected(.tslimX2()) { stopped($0) }
        #expect(!model.canChangeCGMSensorType && !model.canRejoinG7)
        await phone.driving(model) { _ = await model.setCGMSensorType(.g6) }
        await phone.driving(model) { _ = await model.rejoinG7(code: "1234", verify: "1234") }
        #expect(phone.mock.pump.arrivals(of: SetSensorTypeRequest.self).isEmpty)
        #expect(phone.mock.pump.arrivals(of: SetDexcomG7PairingCodeRequest.self).isEmpty)
    }
}
