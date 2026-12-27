import Foundation
import PumpScript
import PumpSession
import RemoteHost
import RemoteProtocol
import TandemMessages
import Testing
import faBolusCore

@testable import PhoneApp

/// The watch and the Mac answered at once, through the real hosts, composer, ledger and session on the scripted
/// pump: each has its own switch and answers, and there is still one bolus at a time.
@MainActor
@Suite struct TwoRemotesTests {
    private func connected(watch: Bool = true, mac: Bool = true) async -> (Phone, AppModel) {
        let phone = Phone()
        let model = await phone.launch()
        model.settings.garminBolusEnabled = watch
        model.settings.macsMayBolus = mac ? [0] : []
        await model.settingsChanged()
        phone.watch.connect()
        phone.mac.connect()
        #expect(await phone.until(model) { model.phoneBolusAvailability == nil })
        await phone.run(model, for: 5)
        return (phone, model)
    }

    private func bolus(_ id: String, _ model: AppModel, milliunits: Int = 1000) -> RemoteMessage {
        .bolus(
            BolusRequestPayload(
                requestId: id, sentAt: Int(model.now.timeIntervalSince1970), amount: .units(milliunits: milliunits),
                glucoseMgdl: nil, includeStaleGlucose: false, noScreenPump: true))
    }

    private func outcomes(_ remote: WatchTransportStub) -> [BolusOutcomePayload] {
        remote.sent.compactMap { if case .bolusOutcome(let p) = $0 { p } else { nil } }
    }

    private func lastStatus(_ remote: WatchTransportStub) -> StatusPayload? {
        remote.sent.compactMap { if case .status(let s) = $0 { s } else { nil } }.last
    }

    private func initiated(_ phone: Phone) -> Int { phone.mock.pump.arrivals(of: InitiateBolusRequest.self).count }

    @Test func bothAreToldTheStatusAndTheirOwnConfig() async throws {
        let (phone, model) = await connected(watch: true, mac: false)
        #expect(try #require(model.remoteLinks[.watch]?.config).bolusEnabled)
        #expect(try #require(model.remoteLinks[.mac(0)]?.config).bolusEnabled == false)
        #expect(lastStatus(phone.watch)?.bolusBlock == nil)
        #expect(lastStatus(phone.mac)?.bolusBlock == .watchBolusOff)
        #expect(lastStatus(phone.mac)?.glucose == lastStatus(phone.watch)?.glucose)
        await model.shutdown()
    }

    /// The Mac's switch is off: its request reaches the phone and nothing reaches the pump, though the watch may
    /// bolus.
    @Test func theMacCantBolusWhileItsSwitchIsOff() async {
        let (phone, model) = await connected(watch: true, mac: false)
        await phone.driving(model) {
            phone.mac.receive(bolus("m1", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(outcomes(phone.mac).last?.outcome == .failed)
        #expect(outcomes(phone.watch).isEmpty)
        #expect(initiated(phone) == 0)
        await model.shutdown()
    }

    /// The remotes' read-only switch closes the Mac as it does the watch.
    @Test func readOnlyClosesTheMac() async {
        let (phone, model) = await connected()
        model.settings.remotesReadOnly = true
        await model.settingsChanged()
        await phone.driving(model) {
            phone.mac.receive(bolus("m1", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(outcomes(phone.mac).last?.outcome == .failed)
        #expect(initiated(phone) == 0)
        await model.shutdown()
    }

    /// Both ask at the same moment, even under one request ID: one bolus goes, and the other is told no.
    @Test func bothAskingAtOnceDeliversOneBolus() async throws {
        let (phone, model) = await connected()
        await phone.driving(model) {
            phone.watch.receive(bolus("same", model))
            phone.mac.receive(bolus("same", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(initiated(phone) == 1)
        let last = [outcomes(phone.watch).last?.outcome, outcomes(phone.mac).last?.outcome]
        #expect(last.contains(.delivering) || last.contains(.delivered))
        #expect(last.contains(.failed))
        await model.shutdown()
    }

    /// Two Macs, one allowed to bolus: the other is told it may not and its request sends nothing, both see the bolus the
    /// first gives, and the other's Cancel stops it.
    @Test func twoMacsHaveTheirOwnSwitchesAndOneBolus() async throws {
        let (phone, model) = await connected(watch: false, mac: false)
        phone.secondMac.connect()
        model.settings.macsMayBolus = [1]
        await model.settingsChanged()
        await phone.run(model, for: 5)
        #expect(lastStatus(phone.mac)?.bolusBlock == .watchBolusOff)
        #expect(lastStatus(phone.secondMac)?.bolusBlock == nil)
        await phone.driving(model) {
            phone.mac.receive(bolus("same", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 5)
        #expect(outcomes(phone.mac).last?.outcome == .failed)
        #expect(initiated(phone) == 0)
        await phone.driving(model) {
            phone.secondMac.receive(bolus("same", model, milliunits: 5000))
            await phone.settle(model)
        }
        await phone.run(model, for: 3)
        #expect(initiated(phone) == 1, "one Mac's request ID is never another's")
        #expect(lastStatus(phone.mac)?.activeBolus?.requestedMilliunits == 5000)
        await phone.driving(model) {
            phone.mac.receive(.cancel(CancelPayload(requestId: "x1", bolusRequestId: nil)))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.activeBolus == nil)
        #expect(outcomes(phone.secondMac).last?.outcome == .stopped)
        await model.shutdown()
    }

    /// The Mac's Cancel stops the bolus the watch started, and each is told only of its own request.
    @Test func theMacsCancelStopsTheWatchsBolus() async throws {
        let (phone, model) = await connected()
        await phone.driving(model) {
            phone.watch.receive(bolus("w1", model, milliunits: 5000))
            await phone.settle(model)
        }
        await phone.run(model, for: 3)
        #expect(phone.mock.pump.activeBolus != nil)
        #expect(lastStatus(phone.mac)?.activeBolus?.requestedMilliunits == 5000, "the Mac sees it going")
        await phone.driving(model) {
            phone.mac.receive(.cancel(CancelPayload(requestId: "x1", bolusRequestId: nil)))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.activeBolus == nil)
        #expect(outcomes(phone.watch).last?.outcome == .stopped)
        #expect(outcomes(phone.mac).isEmpty)
        await model.shutdown()
    }

    /// The Garmin, the Mac and the Apple Watch ask at the same moment under one request ID: one bolus goes, and the others
    /// are told no.
    @Test func threeAskingAtOnceDeliverOneBolus() async throws {
        let (phone, model) = await connected()
        phone.appleWatch.connect()
        model.settings.appleWatchBolusEnabled = true
        await model.settingsChanged()
        await phone.run(model, for: 5)
        let all = [phone.watch, phone.mac, phone.appleWatch]
        await phone.driving(model) {
            for remote in all { remote.receive(self.bolus("same", model)) }
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(initiated(phone) == 1)
        let last = all.map { outcomes($0).last?.outcome }
        #expect(last.filter { $0 == .failed }.count == 2)
        #expect(last.contains(.delivering) || last.contains(.delivered))
        await model.shutdown()
    }

    /// The Apple Watch's switch is off while the others' are on: its request reaches the phone and nothing reaches the
    /// pump. Its Cancel still stops the Garmin's bolus.
    @Test func theAppleWatchsSwitchIsItsOwn() async throws {
        let (phone, model) = await connected()
        phone.appleWatch.connect()
        await phone.run(model, for: 5)
        #expect(try #require(model.remoteLinks[.appleWatch]?.config).bolusEnabled == false)
        #expect(lastStatus(phone.appleWatch)?.bolusBlock == .watchBolusOff)
        await phone.driving(model) {
            phone.appleWatch.receive(self.bolus("a1", model))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(outcomes(phone.appleWatch).last?.outcome == .failed)
        #expect(initiated(phone) == 0)
        await phone.driving(model) {
            phone.watch.receive(self.bolus("w1", model, milliunits: 5000))
            await phone.settle(model)
        }
        await phone.run(model, for: 3)
        #expect(phone.mock.pump.activeBolus != nil)
        await phone.driving(model) {
            phone.appleWatch.receive(.cancel(CancelPayload(requestId: "x1", bolusRequestId: nil)))
            await phone.settle(model)
        }
        await phone.run(model, for: 10)
        #expect(phone.mock.pump.activeBolus == nil)
        await model.shutdown()
    }

    /// Forgetting the pump empties both remotes' dismiss results, a remote this launch doesn't run included.
    @Test func forgettingThePumpEmptiesBothRemotesResults() async throws {
        let phone = Phone()
        let model = await phone.launch(adjust: {
            $0.makeMacTransports = { [] }
            $0.makeAppleWatchTransport = { nil }
        })
        let stored = [DismissResultPayload(requestId: "r", alertId: "a", result: .cleared)]
        let stores = try [RemotePeer.watch, .mac(0), .appleWatch].map {
            try #require(model.dismissResultStore(for: $0))
        }
        for store in stores { try store.save(stored) }
        await model.forgetDismissResults()
        for store in stores { #expect(store.load().isEmpty) }
        await model.shutdown()
    }
}
