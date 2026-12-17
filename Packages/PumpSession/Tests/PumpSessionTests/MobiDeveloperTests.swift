#if DEBUG
import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A Mobi's test support with the developer writes on.
private let mobiWithWrites: PumpSupport = {
    var support = TestPump.mobi.support
    support.allowsDeveloperWrites = true
    return support
}()

/// The Debug menu's pump writes and reads, as Tandem's Mobi app's developer menu sends them: only to a Mobi in a
/// launch that turned them on, each after its own checks, and the API window override reaching the link.
@MainActor
@Suite struct MobiDeveloperTests {
    func heldRig(
        _ model: TestPump = .mobi, support: PumpSupport? = mobiWithWrites,
        configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }
    ) async -> Rig {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            }, support: support)
        await rig.startHeld()
        return rig
    }

    func reset(_ rig: Rig, serial: String = "1693") async -> DeveloperWriteOutcome? {
        let session = rig.session
        return await rig.run(upTo: 40) { await session.factoryReset(typedSerial: serial) }
    }

    func shelf(_ rig: Rig) async -> DeveloperWriteOutcome? {
        let session = rig.session
        return await rig.run(upTo: 40) { await session.activateShelfMode() }
    }

    /// Tandem's bytes: its key, the pump's serial and shelf mode off, sent only with insulin stopped.
    @Test func aFactoryResetGoesWithInsulinStopped() async {
        let rig = await heldRig { $0.suspended = true }
        #expect(await reset(rig) == .sent(.accepted))
        #expect(rig.pump.factoryResets == [1693])
        #expect(
            rig.pump.arrivals(of: FactoryResetBRequest.self).map(\.cargo)
                == [[0x3C, 0x55, 0xC3, 0xAA, 0x9D, 0x06, 0x00, 0x00, 0x00]])
    }

    @Test func insulinRunningRefusesIt() async {
        let rig = await heldRig()
        #expect(await reset(rig) == .refused(.insulinRunning))
        #expect(rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty)
    }

    @Test func anotherSerialRefusesIt() async {
        let rig = await heldRig { $0.suspended = true }
        #expect(await reset(rig, serial: "1694") == .refused(.serialMismatch))
        #expect(rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty)
    }

    /// Shelf mode goes with an empty cargo; a reply whose first byte isn't 0 is a refusal.
    @Test func shelfMode() async {
        let rig = await heldRig()
        #expect(await shelf(rig) == .sent(.accepted))
        #expect(rig.pump.shelfModeStarts == 1)
        #expect(rig.pump.arrivals(of: ActivateShelfModeRequest.self).map(\.cargo) == [[]])
        rig.pump.developerWriteReply = [1]
        #expect(await shelf(rig) == .sent(.refused))
        #expect(rig.pump.shelfModeStarts == 1)
        #expect(await rig.session.controlMessageLog.contains { $0.request == "ActivateShelfModeRequest" })
    }

    /// Which feature bit marks the test isn't known: no test request goes.
    @Test func aTestRequestWaitsForItsFeatureBit() async {
        let rig = await heldRig()
        let session = rig.session
        let test = DeveloperTestRequest.batteryOverride(percent: 20, delaySeconds: 0)!
        let outcome = await rig.run(upTo: 40) { await session.sendTestRequest(test) }
        #expect(outcome == .refused(.testFeatureUnknown))
        #expect(rig.pump.arrivals(of: SendTipsControlGenericTestRequest.self).isEmpty)
    }

    /// Without the switch, or to a t:slim, none goes.
    @Test(arguments: [(TestPump.mobi, TestPump.mobi.support), (.tslim, mobiWithWrites)])
    func noneGoesUnlessOffered(_ model: TestPump, _ support: PumpSupport) async {
        let rig = await heldRig(model, support: support) { $0.suspended = true }
        #expect(await reset(rig) == .refused(.notOffered))
        #expect(await shelf(rig) == .refused(.notOffered))
        #expect(rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty)
        #expect(rig.pump.arrivals(of: ActivateShelfModeRequest.self).isEmpty)
    }

    @Test func theAlarmsAreReadWithTheirBits() async {
        let rig = await heldRig { $0.alarmBitmap = (1 << 2) | (1 << 18) }
        let session = rig.session
        let status = await rig.run(upTo: 30) { await session.readAlarmStatus() } ?? nil
        #expect(status?.alarms.map(\.bit) == [2, 18])
        #expect(status?.alarms.first?.name == AlarmStatusResponse.name(for: 2)?.title)
    }

    @Test func thePumpInfoReadsItsVersion() async {
        let rig = await heldRig()
        let session = rig.session
        let info = await rig.run(upTo: 300) { await session.readPumpInfo() }
        #expect(info?.serialNumber == 1693)
        #expect(info?.armSoftwareVersion == rig.pump.softwareVersion)
    }

    /// The link is built from the same support: its developer-write switch and the Mobi's API window.
    @Test func theLinkTakesTheOverrides() {
        var support = mobiWithWrites
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(minimum: PumpAPIVersion(major: 3, minor: 5))
        let config = PumpSession.linkConfiguration(for: support)
        #expect(config.allowsDeveloperWrites)
        #expect(
            config.policies[.mobi]?.apiWindow == ApiVersion(major: 3, minor: 5)..<ApiVersion(major: 4, minor: 0))
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(unrestricted: true)
        #expect(PumpSession.linkConfiguration(for: support).policies[.mobi]?.apiWindow == nil)
        let shipped = PumpSession.linkConfiguration(for: .thisBuild)
        #expect(!shipped.allowsDeveloperWrites)
        #expect(shipped.policies[.mobi]?.apiWindow == ApiVersion(major: 3, minor: 8)..<ApiVersion(major: 4, minor: 0))
    }

    /// A Mobi at API 3.5 connects only with the window opened to it.
    @Test func aMobiOutsideTandemsWindowConnectsOnlyWithTheOverride() async {
        let closed = await heldRig(support: TestPump.mobi.support) { $0.apiVersion = (3, 5) }
        #expect(await closed.session.state.link != .connected)
        var support = TestPump.mobi.support
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(minimum: PumpAPIVersion(major: 3, minor: 5))
        let open = await heldRig(support: support) { $0.apiVersion = (3, 5) }
        #expect(await open.session.state.link == .connected)
    }

    @Test func aDelayAppliesToItsRequestOnly() {
        // By the name the session lists it under: TandemKit's `PumpStatusRequest` is an alias of another type.
        let name = String(describing: type(of: PumpStatusRequest()))
        let delay = RequestDelay(request: name, seconds: 5)
        #expect(delay.applies(to: PumpStatusRequest()))
        #expect(!delay.applies(to: AlarmStatusRequest()))
        #expect(!RequestDelay(request: name, seconds: 0).applies(to: PumpStatusRequest()))
        #expect(PumpSession.delayableRequests.contains(name))
    }
}
#endif
