import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// The pump information screen's reads, in every build: PumpVersion as the screen opens, giving the pump's own
/// numbers, and each processor's software once a connection.
@MainActor
@Suite struct MobiPumpInfoTests {
    @Test func itReadsThePumpsVersion() async {
        let rig = Rig(model: .mobi, configure: { $0.partNumber = 1_005_678 })
        await rig.startHeld()
        let session = rig.session
        let before = rig.pump.arrivals(of: PumpVersionRequest.self).count
        let info = await rig.run(upTo: 30) { await session.readPumpVersion() } ?? nil
        #expect(
            info
                == PumpVersionInfo(
                    serialNumber: 1693, partNumber: 1_005_678, armSoftwareVersion: rig.pump.softwareVersion,
                    mspSoftwareVersion: rig.pump.softwareVersion, modelNumber: 1_004_000))
        // One PumpVersion, and nothing else asked for the screen.
        #expect(rig.pump.arrivals(of: PumpVersionRequest.self).count == before + 1)
    }

    /// With no link, nothing is sent and nothing is shown as read.
    @Test func withNoLinkItReadsNothing() async {
        let rig = Rig(model: .mobi)
        #expect(await rig.session.readPumpVersion() == nil)
        #expect(rig.pump.arrivals(of: PumpVersionRequest.self).isEmpty)
    }

    // MARK: - Each processor's software

    static let scripted = PumpSoftwareVersions(arm: "1.0.0-arm", ble: "1.0.0-ble", msp: "1.0.0-msp")

    /// ARM, BLE and MSP are each asked for once a connection, as Tandem's Mobi app asks on connecting, and not
    /// again while it lasts.
    @Test func eachProcessorsSoftwareIsReadOnceAConnection() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        #expect(await rig.session.state.pumpSoftware?.value == Self.scripted)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).map(\.cargo) == [[0], [1], [2]])
        await rig.run(for: 15 * 60, step: 30)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).count == 3)
    }

    /// The next connection asks again, so a software update shows once the pump is back.
    @Test func theNextConnectionReadsItAgain() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).count == 3)
        rig.pump.processorSoftware[0] = "1.0.1-arm"
        rig.transport.drop()
        await rig.untilConnected(limit: 5)
        #expect(await rig.session.state.link == .connected)
        await rig.run(for: 60, step: 5)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).count == 6)
        #expect(await rig.session.state.pumpSoftware?.value.arm == "1.0.1-arm")
    }

    /// A processor that gives no version on the next connection shows none, not the one an earlier connection read.
    @Test func theNextConnectionShowsOnlyItsOwnAnswers() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        #expect(await rig.session.state.pumpSoftware?.value == Self.scripted)
        let noVersion = [UInt8(1)] + [UInt8](repeating: 0, count: PumpSoftwareInfoResponse.size - 1)
        rig.pump.nextAnswers[MessageKey(CommonSoftwareInfoRequest.self)] = [.normal, .cargo(noVersion), .normal]
        rig.transport.drop()
        await rig.untilConnected(limit: 5)
        #expect(await rig.session.state.link == .connected)
        await rig.run(for: 60, step: 5)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).count == 6)
        let expected = PumpSoftwareVersions(arm: "1.0.0-arm", msp: "1.0.0-msp")
        #expect(await rig.session.state.pumpSoftware?.value == expected)
    }

    /// A refusal (op-77 BAD_OPCODE) shows nothing, and the connection and its other reads go on as before.
    @Test func aRefusedSoftwareReadBreaksNothing() async {
        await checkNothingBreaks(.error(code: 6, drops: false))
    }

    /// An empty reply, or one with no version, shows nothing either.
    @Test(arguments: [[UInt8](), [UInt8](repeating: 0, count: PumpSoftwareInfoResponse.size)])
    func anEmptySoftwareReplyBreaksNothing(_ cargo: [UInt8]) async {
        await checkNothingBreaks(.cargo(cargo))
    }

    func checkNothingBreaks(_ answer: ScriptedPump.Answer) async {
        let rig = Rig(model: .mobi, configure: { $0.answers[MessageKey(CommonSoftwareInfoRequest.self)] = answer })
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        #expect(!rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).isEmpty)
        #expect(await rig.session.state.pumpSoftware == nil)
        #expect(await rig.session.state.link == .connected)
        // The status reads still come due and are answered.
        let battery = rig.pump.arrivals(of: CurrentBatteryV2Request.self).count
        rig.pump.batteryPercent = 55
        await rig.run(for: 5 * 60, step: 10)
        #expect(rig.pump.arrivals(of: CurrentBatteryV2Request.self).count > battery)
        #expect(await rig.session.state.battery?.value.percent == 55)
        #expect(await rig.session.state.link == .connected)
    }

    /// One processor's read failing leaves the others' versions.
    @Test func oneProcessorFailingKeepsTheOthers() async {
        let noVersion = [UInt8(1)] + [UInt8](repeating: 0, count: PumpSoftwareInfoResponse.size - 1)
        let answers: [ScriptedPump.Answer] = [.normal, .cargo(noVersion), .normal]
        let rig = Rig(model: .mobi, configure: { $0.nextAnswers[MessageKey(CommonSoftwareInfoRequest.self)] = answers })
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        let expected = PumpSoftwareVersions(arm: "1.0.0-arm", msp: "1.0.0-msp")
        #expect(await rig.session.state.pumpSoftware?.value == expected)
    }

    /// A t:slim is asked for none: no t:slim is on record answering it.
    @Test func aTslimIsAskedForNone() async {
        let rig = Rig(configure: { $0.unsupportedReads = [] })
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).isEmpty)
        #expect(await rig.session.state.pumpSoftware == nil)
    }

    static func softwareReply(_ mcuType: UInt8, _ version: String) -> CommonSoftwareInfoResponse {
        var cargo = [UInt8](repeating: 0, count: PumpSoftwareInfoResponse.size)
        cargo[0] = mcuType
        let bytes = Array(version.utf8)
        cargo.replaceSubrange(1..<(1 + bytes.count), with: bytes)
        return CommonSoftwareInfoResponse(cargo: cargo)
    }

    /// A reply is taken for the processor it names, in a Mobi's layout only; a type not asked for, no version, a
    /// reply too short or one read on a t:slim's plan changes nothing, and each reply keeps the others' versions.
    @Test func aSoftwareReplyIsTakenForTheProcessorItNames() {
        var state = PumpState()
        var alerts = PumpAlertLists()
        var basal = PumpBasalParts()
        func apply(_ reply: CommonSoftwareInfoResponse, plan: PumpReadPlan = .mobi) -> Set<PumpState.Reading> {
            PumpReadings.apply(
                reply, to: &state, alerts: &alerts, basal: &basal,
                context: .init(receivedAt: Date(), anchor: nil, plan: plan))
        }
        let ble = apply(Self.softwareReply(1, "2.0.1"))
        #expect(ble == [.pumpSoftware])
        #expect(state.pumpSoftware?.value == PumpSoftwareVersions(ble: "2.0.1"))
        let arm = apply(Self.softwareReply(0, "7.9.0.2"))
        #expect(arm == [.pumpSoftware])
        let ignored = [
            apply(Self.softwareReply(3, "9.9")), apply(Self.softwareReply(2, "")),
            apply(CommonSoftwareInfoResponse(cargo: [2, 0x33])), apply(Self.softwareReply(2, "3.0"), plan: .tconnect)
        ]
        #expect(ignored.allSatisfy { $0.isEmpty })
        #expect(state.pumpSoftware?.value == PumpSoftwareVersions(arm: "7.9.0.2", ble: "2.0.1"))
    }
}
