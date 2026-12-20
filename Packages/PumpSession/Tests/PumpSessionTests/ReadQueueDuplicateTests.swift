import Foundation
import PumpScript
import TandemLink
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore


extension PumpSession {
    /// The cargo of each request with this key waiting in the send queue, in the order queued.
    fileprivate func queuedCargos(_ key: MessageKey) -> [[UInt8]] {
        queue.filter { MessageKey($0.message) == key }.map { $0.message.cargo }
    }

    /// When the settings group was last scheduled this connection, in seconds of uptime.
    fileprivate var settingsLastScheduled: Double? { lastScheduled[.settings]?.seconds }
}

/// The routine reads' send queue: a read already waiting isn't queued again, and reads of one opcode that ask
/// for different things are different reads. Requests go one at a time, so each copy of a read in the queue is
/// one more turn on the wire ahead of everything behind it.
@MainActor
@Suite struct ReadQueueDuplicateTests {
    /// A Mobi's settings reads that keep one form (its CGM status goes as B or C).
    static let settings = [
        MessageKey(BasalLimitSettingsRequest.self), MessageKey(GlobalMaxBolusSettingsRequest.self),
        MessageKey(ControlIQInfoV2Request.self)
    ]

    private func keys(_ arrivals: some Collection<ScriptedPump.Arrival>) -> [MessageKey] {
        arrivals.map { MessageKey(characteristic: $0.characteristic, opCode: $0.opCode) }
    }

    private func count(_ rig: Rig, _ key: MessageKey) -> Int { keys(rig.pump.arrivals).filter { $0 == key }.count }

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
}
