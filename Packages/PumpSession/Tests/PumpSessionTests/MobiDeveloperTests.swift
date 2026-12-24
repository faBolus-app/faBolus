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

/// The Debug menu's pump writes and reads: only to a Mobi in a launch that turned them on, each after its own
/// checks, and the API window override reaching the link.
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

    /// The bytes are the reset's key, the pump's serial and shelf mode off, sent only with insulin stopped.
    @Test func aFactoryResetGoesWithInsulinStopped() async {
        let rig = await heldRig { $0.suspended = true }
        #expect(await reset(rig) == .sent(.accepted))
        #expect(rig.pump.factoryResets == [1693])
        #expect(
            rig.pump.arrivals(of: FactoryResetBRequest.self).map(\.cargo)
                == [[0x3C, 0x55, 0xC3, 0xAA, 0x9D, 0x06, 0x00, 0x00, 0x00]])
    }

    /// A bolus only this app can settle, its outcome unknown, refuses the reset even with insulin stopped: the reset
    /// would erase the history that settles it, and leave a pairing faBolus couldn't forget.
    @Test func anUnsettledBolusRefusesIt() async {
        let rig = await heldRig()
        rig.pump.nextAnswers[MessageKey(InitiateBolusRequest.self)] = [.drop(acted: true)]
        guard case .started(_, .unknown) = await rig.session.deliver(composed(1.0)) else {
            Issue.record("expected an unknown outcome")
            return
        }
        // The pump's records go unread, so nothing settles it.
        rig.pump.answers[MessageKey(HistoryLogRequest.self)] = .silent
        rig.pump.answers[MessageKey(LastBolusStatusV3Request.self)] = .silent
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 1000) + 60, step: 1)
        rig.pump.suspended = true
        await rig.untilConnected(limit: 60)
        #expect(await rig.session.bolusKeepsThePump(), "the outcome is still unsettled")
        #expect(await reset(rig) == .refused(.bolusUnderway))
        #expect(rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty)
    }

    @Test func insulinRunningRefusesIt() async {
        let rig = await heldRig()
        #expect(await reset(rig) == .refused(.insulinRunning))
        #expect(rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty)
    }

    @Test func aDoseBegunDuringTheCheckRefusesIt() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        let checks = rig.pump.arrivals(of: PumpStatusRequest.self).count
        rig.pump.nextAnswers[MessageKey(PumpStatusRequest.self)] = [.late(seconds: 3)]
        let reset = Task { await session.factoryReset(typedSerial: "1693") }
        #expect(await rig.until { rig.pump.arrivals(of: PumpStatusRequest.self).count > checks })
        await session.setPreparingDose(1)
        let clocks = rig.pump.arrivals(of: TimeSinceResetRequest.self).count
        await rig.run(for: 5)
        #expect(await rig.value(of: reset) == .refused(.bolusUnderway))
        #expect(rig.pump.arrivals(of: TimeSinceResetRequest.self).count == clocks)
        #expect(rig.pump.factoryResets.isEmpty)
    }

    /// Insulin isn't resumed between the check that it is stopped and the reset.
    @Test func noResumeGoesWhileAResetIsOut() async {
        let rig = await heldRig { $0.suspended = true }
        let session = rig.session
        rig.pump.answers[MessageKey(FactoryResetBRequest.self)] = .late(seconds: 5)
        let reset = Task { await session.factoryReset(typedSerial: "1693") }
        #expect(await rig.until { !rig.pump.arrivals(of: FactoryResetBRequest.self).isEmpty })
        #expect(await rig.run(upTo: 5) { await session.resumeInsulin() } == .sent(.notSent))
        await rig.run(for: 10)
        #expect(await rig.value(of: reset) == .sent(.accepted))
        #expect(rig.pump.arrivals(of: ResumePumpingRequest.self).isEmpty)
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

    /// A reply with no status byte says nothing: the reset counts as unconfirmed, never as taken.
    @Test func anEmptyReplyIsUnconfirmed() async {
        let rig = await heldRig {
            $0.suspended = true
            $0.developerWriteReply = []
        }
        #expect(await reset(rig) == .sent(.unconfirmed))
        #expect(await shelf(rig) == .sent(.unconfirmed))
    }

    /// Nothing goes while a bolus is followed: a factory reset or shelf mode must not land in the middle of one.
    @Test func nothingGoesWhileABolusIsFollowed() async {
        let rig = await heldRig()
        let dose = ComposedDose(
            request: DoseRequest(
                id: "phone-1", origin: .phone, shape: .extended(nowUnits: 0.5, laterUnits: 2, duration: 1800)),
            calculatorIOBUnits: nil, correctionGlucoseMgdl: nil, calculatorCarbUnits: nil,
            usedIncludedStaleGlucose: false, notices: [])
        guard case .started = await rig.session.deliver(dose) else {
            Issue.record("the extended bolus must start")
            return
        }
        await rig.run(for: rig.pump.deliverySeconds(milliunits: 500) + 60, step: 1)
        #expect(await shelf(rig) == .refused(.bolusUnderway))
        #expect(rig.pump.arrivals(of: ActivateShelfModeRequest.self).isEmpty)
    }

    /// A second developer write isn't sent while one is out.
    @Test func aSecondWriteWhileOneIsOutIsntSent() async {
        let rig = await heldRig()
        let session = rig.session
        let results = await rig.run(upTo: 60) {
            async let a = session.activateShelfMode()
            async let b = session.activateShelfMode()
            return await [a, b]
        }
        #expect(results?.contains(.sent(.accepted)) == true)
        #expect(results?.contains(.refused(.anotherWriteUnderway)) == true)
        #expect(rig.pump.arrivals(of: ActivateShelfModeRequest.self).count == 1)
    }

    /// TandemKit's own form check, made before anything is queued: a reset with another key or with shelf mode on
    /// isn't built.
    @Test func onlyTheKnownFormIsBuilt() {
        #expect(PumpSession.developerRequest(FactoryResetBRequest(serialNumber: 1693), "FactoryResetB") != nil)
        #expect(
            PumpSession.developerRequest(
                FactoryResetBRequest(key: 1, serialNumber: 1693, enableShelfMode: false), "FactoryResetB") == nil)
        #expect(
            PumpSession.developerRequest(
                FactoryResetBRequest(key: FactoryResetBRequest.tandemKey, serialNumber: 1693, enableShelfMode: true),
                "FactoryResetB") == nil)
    }

    /// A pump whose control features don't report the test is sent no test request.
    @Test func aTestRequestNeedsItsFeatureBit() async {
        let rig = await heldRig { $0.controlFeatures = 0x3FFF_FFFF }
        let session = rig.session
        let test = DeveloperTestRequest.batteryOverride(percent: 20, delaySeconds: 0)!
        let outcome = await rig.run(upTo: 40) { await session.sendTestRequest(test) }
        #expect(outcome == .refused(.testFeatureOff))
        #expect(rig.pump.arrivals(of: SendTipsControlGenericTestRequest.self).isEmpty)
    }

    /// With bit 30 of the control features set, the test goes with its six parameters, and the pump's status
    /// decides how it went.
    @Test func aTestRequestGoesWithItsFeatureBit() async {
        let rig = await heldRig { $0.controlFeatures = 0x4000_0000 }
        let session = rig.session
        let test = DeveloperTestRequest.batteryOverride(percent: 20, delaySeconds: 5)!
        let taken = await rig.run(upTo: 40) { await session.sendTestRequest(test) }
        #expect(taken == .sent(.accepted))
        #expect(rig.pump.testRequests == [[1, 20, 5, 0, 0, 0]])
        rig.pump.testRequestStatus = 2
        let refused = await rig.run(upTo: 40) { await session.sendTestRequest(test) }
        #expect(refused == .sent(.refused))
        #expect(rig.pump.testRequests.count == 1)
    }

    /// Without the switch, or to a t:slim, none goes.
    @Test(arguments: [(TestPump.mobi, TestPump.mobi.support), (.tslim, mobiWithWrites)])
    func noneGoesUnlessOffered(_ model: TestPump, _ support: PumpSupport) async {
        let rig = await heldRig(model, support: support) { $0.suspended = true }
        // Refused for what the pump is offered, not for a link that isn't up.
        #expect(await rig.session.state.link == .connected)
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
    @Test func aMobiOutsideTheAPIWindowConnectsOnlyWithTheOverride() async {
        let closed = await heldRig(support: TestPump.mobi.support) { $0.apiVersion = (3, 5) }
        #expect(await closed.session.state.link != .connected)
        var support = TestPump.mobi.support
        support.mobiAPIWindowOverride = MobiAPIWindowOverride(minimum: PumpAPIVersion(major: 3, minor: 5))
        let open = await heldRig(support: support) { $0.apiVersion = (3, 5) }
        #expect(await open.session.state.link == .connected)
    }

    /// A delay holds only the chosen request; the other choice holds it a second past its own deadline.
    @Test func aDelayAppliesToItsRequestOnly() throws {
        // By the name the session lists it under: TandemKit's `PumpStatusRequest` is an alias of another type.
        let name = String(describing: type(of: PumpStatusRequest()))
        let delay = RequestDelay(request: name, seconds: 5)
        #expect(delay.wait(before: PumpStatusRequest(), deadline: 60) == 5)
        #expect(delay.wait(before: AlarmStatusRequest(), deadline: 60) == nil)
        #expect(RequestDelay(request: name, seconds: 0).wait(before: PumpStatusRequest(), deadline: 60) == nil)
        let pastDeadline = RequestDelay(request: name, seconds: nil)
        #expect(pastDeadline.wait(before: PumpStatusRequest(), deadline: 60) == 61)
        #expect(pastDeadline.wait(before: AlarmStatusRequest(), deadline: 60) == nil)
        #expect(PumpSession.delayableRequests.contains(name))
        // The requests that stop insulin are never delayed, even by a delay saved on one of them.
        let cancel = String(describing: CancelBolusRequest.self)
        #expect(!PumpSession.delayableRequests.contains(cancel))
        let savedOnACancel = RequestDelay(request: cancel, seconds: nil)
        let cancelRequest = try #require(CancelBolusRequest(bolusId: 1))
        #expect(savedOnACancel.wait(before: cancelRequest, deadline: 60) == nil)
    }

    /// The delay counts against the request's own deadline: one past it ends the request as timed out with
    /// nothing sent, and a shorter one lets it go. The delay waits in real time, so the deadlines here are short.
    @Test func aDelayCountsAgainstTheRequestsDeadline() async {
        let rig = await heldRig()
        let session = rig.session
        let before = rig.pump.arrivals(of: AlarmStatusRequest.self).count
        await session.setRequestDelay(RequestDelay(request: "AlarmStatusRequest", seconds: nil))
        let timedOut = await rig.value(
            of: Task { await session.exchange(AlarmStatusRequest(), priority: .user, deadline: 0.3) })
        #expect(timedOut == .unknown(.timedOut))
        #expect(rig.pump.arrivals(of: AlarmStatusRequest.self).count == before)
        await session.setRequestDelay(RequestDelay(request: "AlarmStatusRequest", seconds: 0.1))
        let answered = await rig.value(
            of: Task { await session.exchange(AlarmStatusRequest(), priority: .user, deadline: 10) })
        if case .reply = answered {} else { Issue.record("a delay inside the deadline lets the request go") }
        #expect(rig.pump.arrivals(of: AlarmStatusRequest.self).count == before + 1)
    }
}
#endif
