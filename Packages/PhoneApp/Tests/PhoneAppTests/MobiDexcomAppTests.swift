import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// A Mobi's Dexcom sensor through the app, in Tandem's Mobi app's words. A t:slim's is never offered.
@MainActor
@Suite struct MobiDexcomAppTests {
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

    @Test func aG6TransmitterIDEnteredTwice() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSensorType = 1
            $0.cgmSessionState = 0
        }
        #expect(model.managesPumpCGM)
        #expect(model.canSetG6TransmitterID)
        #expect(await model.setG6TransmitterID("8ABC12", verify: "8ABC13").message == DexcomCopy.transmitterMismatch)
        #expect(phone.mock.pump.arrivals(of: SetG6TransmitterIdRequest.self).isEmpty)
        var result: DexcomResult?
        await phone.driving(model) { result = await model.setG6TransmitterID("8abc12", verify: "8ABC12") }
        #expect(result == DexcomResult(succeeded: true, title: nil, message: DexcomCopy.transmitterSaved))
    }

    /// Not while a session runs, as Tandem's Mobi app holds it back.
    @Test func noTransmitterIDWhileASessionRuns() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 1 }
        #expect(model.pumpCGMSessionRunning)
        #expect(!model.canSetG6TransmitterID)
        #expect(await model.setG6TransmitterID("8ABC12", verify: "8ABC12").message == DexcomCopy.transmitterNotSaved)
        #expect(phone.mock.pump.arrivals(of: SetG6TransmitterIdRequest.self).isEmpty)
    }

    @Test func aG6IsStartedWithACodeOrNone() async {
        let (phone, model) = await connected(.mobi()) {
            $0.cgmSensorType = 1
            $0.cgmSessionState = 0
        }
        #expect(model.canStartPumpCGMSession)
        #expect(await model.startG6Session(code: "12").message == DexcomCopy.sensorCodeInvalid)
        var result: DexcomResult?
        await phone.driving(model) { result = await model.startG6Session(code: "") }
        #expect(result?.message == DexcomCopy.started)
        #expect(phone.mock.pump.g6SensorCodes == [0])
    }

    @Test func aG7PairingAndItsRefusal() async {
        let (phone, model) = await connected(.mobi()) { $0.cgmSensorType = 3 }
        #expect(await model.joinG7(code: "6666", verify: "6666").message == DexcomCopy.g7Invalid)
        var result: DexcomResult?
        await phone.driving(model) { result = await model.joinG7(code: "1234", verify: "1234") }
        #expect(result?.message == DexcomCopy.g7Paired)
        phone.mock.pump.g7PairingStatus = 3
        await phone.driving(model) { result = await model.joinG7(code: "1235", verify: "1235") }
        #expect(
            result
                == DexcomResult(succeeded: false, title: DexcomCopy.g7NotStartedTitle, message: DexcomCopy.g7NotStarted)
        )
    }

    @Test func stoppingASession() async {
        let (phone, model) = await connected(.mobi())
        var result: DexcomResult?
        await phone.driving(model) { result = await model.stopPumpCGMSession() }
        #expect(result?.message == DexcomCopy.stopped)
        #expect(phone.mock.pump.cgmSessionState == 0)
    }

    @Test func aTslimsSensorIsNotOffered() async {
        let (phone, model) = await connected(.tslimX2())
        #expect(!model.managesPumpCGM)
        #expect(!model.canStartPumpCGMSession)
        await phone.driving(model) { _ = await model.stopPumpCGMSession() }
        #expect(phone.mock.pump.arrivals(of: StopDexcomCGMSensorSessionRequest.self).isEmpty)
    }
}
