import Foundation
import PumpScript
import TandemMessages
import Testing

@testable import PumpSession
@testable import faBolusCore

/// A pump with no screen of its own is acknowledged on Dismiss: every kind it can be sent for is offered,
/// with no trial, and a dismissed alert counts as cleared only once the pump's next read of its kind no
/// longer lists it. UserInteraction goes on each move to the foreground (and on a remote's deliberate action),
/// and only the phone's acknowledges an Auto-Off alert. A t:slim keeps all of it as before.
@MainActor
@Suite struct MobiAlertAcknowledgementTests {
    /// Alert 5 is Auto-Off; 7 is the power-source alert.
    static let autoOff: UInt64 = 1 << 5
    static let powerSource: UInt64 = 1 << 7

    func heldRig(_ model: TestPump = .mobi, configure: @escaping @MainActor (ScriptedPump) -> Void = { _ in }) async
        -> Rig
    {
        let rig = Rig(
            model: model,
            configure: {
                if model == .tslim { $0.unsupportedReads = [] }
                configure($0)
            })
        await rig.startHeld()
        return rig
    }

    func dismiss(_ rig: Rig, _ alert: PumpAlert) async -> DismissOutcome? {
        let session = rig.session
        let task = Task { await session.dismiss(alert) }
        await rig.run(for: 3)
        return await rig.value(of: task)
    }

    func alerts(_ rig: Rig) async -> [PumpAlert] { await rig.session.state.alerts?.value ?? [] }

    func statusReads(_ rig: Rig, _ kind: PumpAlertKind) -> Int {
        switch kind {
        case .reminder: rig.pump.arrivals(of: ReminderStatusRequest.self).count
        case .alert: rig.pump.arrivals(of: AlertStatusRequest.self).count
        case .alarm: rig.pump.arrivals(of: AlarmStatusRequest.self).count
        case .cgmAlert: rig.pump.arrivals(of: CGMAlertStatusRequest.self).count
        }
    }

    // MARK: - Acknowledge on Dismiss

    /// Each kind a Mobi takes, a reminder, an alert, an alarm and a CGM alert, is offered for a clear at once,
    /// and a dismiss sends its acknowledgement, reads the kind again and is cleared once that read has it gone.
    @Test func everyKindOnAMobiIsAcknowledgedAndClearedByTheReadThatFollows() async throws {
        let rig = await heldRig {
            $0.reminderBitmap = 1 << 2
            $0.alertBitmap = Self.powerSource
            $0.alarmBitmap = 1 << 3
            $0.cgmAlertBitmap = 1 << 4
        }
        let showing = await alerts(rig).filter { !$0.isMalfunction }
        #expect(Set(showing.map(\.kind)) == Set(PumpAlertKind.allCases))
        #expect(showing.allSatisfy { $0.remoteClear == .available }, "no trial on a pump with no screen")
        for alert in showing {
            let reads = statusReads(rig, alert.kind)
            #expect(await dismiss(rig, alert) == .cleared, "\(alert.kind)")
            #expect(statusReads(rig, alert.kind) > reads, "\(alert.kind) read again")
        }
        let sent = rig.pump.arrivals(of: DismissNotificationRequest.self).map { Array($0.cargo.prefix(5)) }
        #expect(
            Set(sent) == [[2, 0, 0, 0, 0], [7, 0, 0, 0, 1], [3, 0, 0, 0, 2], [4, 0, 0, 0, 3]])
        #expect(await alerts(rig).filter { !$0.isMalfunction }.isEmpty)
        #expect(await rig.session.remoteClearTrialResult == nil, "nothing is recorded as a trial")
    }

    /// The pump takes the acknowledgement but its read still lists the alert (it kept it, or its condition
    /// raised it again): not cleared, still offered, and nothing recorded against the pump.
    @Test func anAlertStillListedAfterTheAcknowledgementIsNotCleared() async throws {
        let rig = await heldRig {
            $0.alertBitmap = Self.powerSource
            $0.dismissLeavesAlert = true
        }
        let alert = try #require(await alerts(rig).first { $0.id == 7 })
        #expect(await dismiss(rig, alert) == .notCleared)
        let after = try #require(await alerts(rig).first { $0.id == 7 })
        #expect(after.remoteClear == .available)
        #expect(await rig.session.remoteClearTrialResult == nil)
        // A second try goes to the pump again.
        #expect(await dismiss(rig, after) == .notCleared)
        #expect(rig.pump.arrivals(of: DismissNotificationRequest.self).count == 2)
    }

    /// A malfunction can't be acknowledged with the write faBolus has (it names no malfunction kind), so
    /// nothing is sent for it on a Mobi either.
    @Test func aMalfunctionOnAMobiIsNeverSentADismiss() async throws {
        let rig = await heldRig { $0.malfunctionBitmap = 1 << 9 }
        let malfunction = try #require(await alerts(rig).first { $0.isMalfunction })
        #expect(malfunction.remoteClear == .unavailable)
        #expect(await dismiss(rig, malfunction) == .unsupported)
        #expect(rig.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
    }

    /// A t:slim's clears are decided as before: a trial where its class is unknown, with the pump's word
    /// taken and no read of the kind before the trial's own.
    @Test func aTslimKeepsItsTrial() async throws {
        let rig = await heldRig(.tslim) { $0.alertBitmap = Self.powerSource }
        let alert = try #require(await alerts(rig).first)
        #expect(alert.remoteClear == .tryable)
        #expect(await dismiss(rig, alert) == .cleared)
        #expect(await rig.session.remoteClearTrialResult == .clears)
        #expect(!PumpCapabilities.tslimX2.acknowledgesAlertsOnDismiss)
    }

    // MARK: - UserInteraction and Auto-Off

    func interactions(_ rig: Rig) -> Int { rig.pump.arrivals(of: UserInteractionRequest.self).count }

    func foreground(_ rig: Rig) async {
        await rig.session.setAppActive(false)
        await rig.session.setAppActive(true)
        await rig.run(for: 3)
    }

    /// Each move to the foreground with a Mobi connected sends one; staying in the foreground sends no more,
    /// and nor does coming back within a minute (Notification Center, Control Center, the app switcher).
    @Test func aMobiGetsUserInteractionOnEachMoveToTheForeground() async {
        let rig = await heldRig()
        let before = interactions(rig)
        await foreground(rig)
        #expect(interactions(rig) == before + 1)
        await rig.session.setAppActive(true)
        await rig.run(for: 3)
        #expect(interactions(rig) == before + 1, "already in the foreground")
        await foreground(rig)
        #expect(interactions(rig) == before + 1, "back within the minute")
        await rig.run(for: PumpSession.foregroundAlertReadGap, step: 5)
        await foreground(rig)
        #expect(interactions(rig) == before + 2)
    }

    /// A t:slim keeps t:connect's rule: the foreground sends nothing.
    @Test func aTslimGetsNoUserInteractionOnTheForeground() async {
        let rig = await heldRig(.tslim) { $0.apiVersion = (major: 4, minor: 0) }
        await foreground(rig)
        #expect(interactions(rig) == 0)
    }

    /// The pump took it: an Auto-Off alert showing is acknowledged, and goes once the pump's read says so.
    @Test func theForegroundsUserInteractionAcknowledgesAutoOff() async {
        let rig = await heldRig { $0.alertBitmap = Self.autoOff | Self.powerSource }
        await foreground(rig)
        let sent = rig.pump.arrivals(of: DismissNotificationRequest.self).map { Array($0.cargo.prefix(5)) }
        #expect(sent == [[5, 0, 0, 0, 1]], "Auto-Off only, never another alert")
        #expect(await alerts(rig).map(\.id) == [7])
    }

    /// A remote's deliberate action sends one, at most once a minute, and never acknowledges Auto-Off: the
    /// watch clears that alert only when the user dismisses it there.
    @Test func aRemoteActionSendsUserInteractionButLeavesAutoOff() async {
        let rig = await heldRig { $0.alertBitmap = Self.autoOff }
        let before = interactions(rig)
        await rig.session.remoteUserInteraction()
        #expect(interactions(rig) == before + 1)
        await rig.session.remoteUserInteraction()
        #expect(interactions(rig) == before + 1, "within the minute")
        await rig.run(for: PumpSession.remoteInteractionGap + 1, step: 5)
        await rig.session.remoteUserInteraction()
        #expect(interactions(rig) == before + 2)
        #expect(rig.pump.arrivals(of: DismissNotificationRequest.self).isEmpty)
        #expect(await alerts(rig).map(\.id) == [5])
    }

    /// Neither goes to a t:slim, whatever its version, nor while the pump isn't connected.
    @Test func noUserInteractionForATslimsRemoteOrWithNoLink() async {
        let tslim = await heldRig(.tslim) { $0.apiVersion = (major: 4, minor: 0) }
        await tslim.session.remoteUserInteraction()
        #expect(interactions(tslim) == 0)

        let rig = Rig(model: .mobi, paired: false)
        await rig.start()
        await rig.session.setAppActive(true)
        await rig.session.remoteUserInteraction()
        #expect(interactions(rig) == 0)
        await rig.stop()
    }
}
