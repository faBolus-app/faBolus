import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

private let key = RemoteBolusLedger.Key(peerId: "phone", requestId: "phone-1")

extension PumpSession {
    /// The cargo of each request with this key waiting in the send queue, in the order queued.
    fileprivate func queuedCargos(_ key: MessageKey) -> [[UInt8]] {
        queue.filter { MessageKey($0.message) == key }.map { $0.message.cargo }
    }

    /// When the settings group was last scheduled this connection, in seconds of uptime.
    fileprivate var settingsLastScheduled: Double? { lastScheduled[.settings]?.seconds }
}

/// The routine reads' send queue: a read already waiting isn't queued again, reads of one opcode that ask for
/// different things are different reads, and a cancel or a dose step never waits behind the routine reads.
/// Requests go one at a time, so each copy of a read in the queue is one more turn on the wire ahead of a cancel.
@MainActor
@Suite struct ReadQueueDuplicateTests {
    static let software = MessageKey(CommonSoftwareInfoRequest.self)
    /// A Mobi's settings reads that keep one form (its CGM status goes as B or C).
    static let settings = [
        MessageKey(BasalLimitSettingsRequest.self), MessageKey(GlobalMaxBolusSettingsRequest.self),
        MessageKey(ControlIQInfoV2Request.self)
    ]

    private func keys(_ arrivals: some Collection<ScriptedPump.Arrival>) -> [MessageKey] {
        arrivals.map { MessageKey(characteristic: $0.characteristic, opCode: $0.opCode) }
    }

    private func count(_ rig: Rig, _ key: MessageKey) -> Int { keys(rig.pump.arrivals).filter { $0 == key }.count }

    /// Until the connection holds, the routine reads all wait in the queue together: the three processor reads
    /// wait there side by side, one for each processor, and each reaches the pump once after the hold.
    @Test func aMobisThreeProcessorReadsEachReachThePumpOnce() async {
        let rig = Rig(model: .mobi)
        await rig.start()
        for _ in 0..<30
        where await rig.session.queuedCargos(Self.software).isEmpty
            && rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).isEmpty
        {
            await rig.run(for: 0.5)
        }
        #expect(await rig.session.queuedCargos(Self.software) == [[0], [1], [2]])
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).isEmpty)
        await rig.run(for: TestPump.mobi.holdSeconds + 30, step: 1)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).map(\.cargo) == [[0], [1], [2]])
        #expect(await rig.session.queuedCargos(Self.software).isEmpty)
    }

    /// A profile notice makes the settings group due at once, twice over, and a global settings notice asks for
    /// two of its reads, all while the group's reads wait behind a slow answer: each still waits once, and goes
    /// to the pump once.
    @Test func noticesForAGroupStillWaitingQueueNoSecondCopy() async {
        let rig = Rig(model: .mobi)
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        let before = Self.settings.map { count(rig, $0) }
        // The battery's answer is slow, so what is queued after it waits.
        rig.pump.nextAnswers[MessageKey(CurrentBatteryV2Request.self)] = [.late(seconds: 10)]
        rig.transport.qualifyingEvents(.battery)
        await rig.settle()
        #expect(!rig.pump.arrivals(of: CurrentBatteryV2Request.self).isEmpty)
        rig.transport.qualifyingEvents(.profileChange)
        await rig.run(for: 1, step: 1)
        for key in Self.settings { #expect(await rig.session.queuedCargos(key).count == 1) }
        rig.transport.qualifyingEvents([.profileChange, .globalPumpSettings])
        await rig.run(for: 1, step: 1)
        for key in Self.settings { #expect(await rig.session.queuedCargos(key).count == 1) }
        #expect(Self.settings.map { count(rig, $0) } == before)
        await rig.run(for: 15, step: 1)
        #expect(Self.settings.map { count(rig, $0) } == before.map { $0 + 1 })
    }

    /// The settings group comes due on its timer, again and again, while its reads wait behind a read the pump
    /// leaves unanswered: one copy of each waits, none reaches the pump while the wire is held, and each goes
    /// once the unanswered read is given up on.
    @Test func aGroupDueAgainWhileItsReadsWaitQueuesNoSecondCopy() async {
        var configuration = PumpSession.Configuration()
        configuration.settingsInterval = 15
        let rig = Rig(model: .mobi, configuration: configuration)
        await rig.startHeld()
        await rig.run(for: 60, step: 5)
        let before = Self.settings.map { count(rig, $0) }
        rig.pump.nextAnswers[MessageKey(CurrentBatteryV2Request.self)] = [.silent]
        rig.transport.qualifyingEvents(.battery)
        await rig.settle()
        #expect(!rig.pump.arrivals(of: CurrentBatteryV2Request.self).isEmpty)
        for _ in 0..<10 where await rig.session.queuedCargos(Self.settings[0]).isEmpty {
            await rig.run(for: 5, step: 5)
        }
        let firstQueued = await rig.session.settingsLastScheduled
        // Still inside the unanswered read's 60 s deadline.
        await rig.run(for: 30, step: 5)
        let last = await rig.session.settingsLastScheduled
        #expect((last ?? 0) > (firstQueued ?? .infinity), "the group came due again while its reads waited")
        for key in Self.settings { #expect(await rig.session.queuedCargos(key).count == 1) }
        #expect(Self.settings.map { count(rig, $0) } == before)
        await rig.run(for: 30, step: 5)
        for (key, sent) in zip(Self.settings, before) { #expect(count(rig, key) > sent) }
    }

    /// A Mobi on connecting, with the first settings read slow to answer, so the rest of the settings and the
    /// three processor reads wait behind it.
    private func rigWithRoutineReadsWaiting(_ configure: @escaping (ScriptedPump) -> Void = { _ in }) async -> Rig {
        let rig = Rig(
            model: .mobi,
            configure: {
                $0.nextAnswers[MessageKey(BasalLimitSettingsRequest.self)] = [.late(seconds: 10)]
                configure($0)
            })
        await rig.start()
        for _ in 0..<120 where rig.pump.arrivals(of: BasalLimitSettingsRequest.self).isEmpty {
            await rig.run(for: 0.5)
        }
        #expect(!rig.pump.arrivals(of: BasalLimitSettingsRequest.self).isEmpty)
        #expect(await rig.session.queuedCargos(Self.software) == [[0], [1], [2]])
        return rig
    }

    /// The reads that wait behind the slow one.
    static let waiting = [
        MessageKey(GlobalMaxBolusSettingsRequest.self), MessageKey(ControlIQInfoV2Request.self),
        MessageKey(CGMHardwareInfoRequest.self), software
    ]

    /// A cancel goes right after the request already on the wire, ahead of every routine read waiting, the three
    /// processor reads included; they each go once after it.
    @Test func aCancelGoesAheadOfTheWaitingRoutineReads() async throws {
        let rig = await rigWithRoutineReadsWaiting { $0.startBolus(id: 10650, milliunits: 5000) }
        let before = rig.pump.arrivals.count
        let session = rig.session
        let cancel = Task { await session.cancelBolus() }
        var waited = 0.0
        while rig.pump.arrivals(of: CancelBolusRequest.self).isEmpty, waited < 120 {
            await rig.run(for: 0.5)
            waited += 0.5
        }
        // The slow read's 10 s, then the cancel.
        #expect(waited <= 10.5, "the cancel went \(waited) s after it was asked for")
        #expect(await rig.value(of: cancel) == .cancelled)
        let sent = keys(rig.pump.arrivals[before...])
        let cancelAt = try #require(sent.firstIndex(of: MessageKey(CancelBolusRequest.self)))
        for routine in Self.waiting { #expect(!sent[..<cancelAt].contains(routine)) }
        await rig.run(for: 30, step: 1)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).map(\.cargo) == [[0], [1], [2]])
    }

    /// A bolus's own steps go ahead of the routine reads waiting too, the three processor reads included.
    @Test func aDosesStepsGoAheadOfTheWaitingRoutineReads() async throws {
        let rig = await rigWithRoutineReadsWaiting()
        let before = rig.pump.arrivals.count
        let session = rig.session
        let delivery = Task { await session.deliver(composed(1.0)) }
        var waited = 0.0
        while rig.pump.arrivals(of: BolusPermissionRequest.self).isEmpty, waited < 120 {
            await rig.run(for: 0.5)
            waited += 0.5
        }
        #expect(waited <= 10.5, "the bolus permission went \(waited) s after the dose was confirmed")
        #expect(await rig.value(of: delivery) == .started(key, .delivering))
        let sent = keys(rig.pump.arrivals[before...])
        let initiateAt = try #require(sent.firstIndex(of: MessageKey(InitiateBolusRequest.self)))
        for routine in Self.waiting { #expect(!sent[..<initiateAt].contains(routine)) }
        await rig.run(for: 30, step: 1)
        #expect(rig.pump.arrivals(of: CommonSoftwareInfoRequest.self).map(\.cargo) == [[0], [1], [2]])
    }
}
