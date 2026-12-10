import Foundation
import PumpScript
import TandemMessages
import Testing
import faBolusCore

@testable import PumpSession

/// Display-only details t:connect's dashboard shows: the home screen's status and bolus icons, the time left
/// of insulin action, and the CGM session's times. The icons' bytes are pumpX2's and their meaning in each pump
/// state is unconfirmed.
@Suite struct PumpDetailsReadingTests {
    private var state = PumpState()
    private var alerts = PumpAlertLists()
    private var basal = PumpBasalParts()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private mutating func apply(_ message: any TandemMessages.Message, anchor: PumpClockAnchor? = nil) {
        _ = PumpReadings.apply(
            message, to: &state, alerts: &alerts, basal: &basal, context: .init(receivedAt: now, anchor: anchor))
    }

    private func mirror(status0: UInt8 = 200, status1: UInt8 = 200, bolus: UInt8 = 200) -> HomeScreenMirrorResponse {
        HomeScreenMirrorResponse(cargo: [4, 255, status0, status1, bolus, 0, 0, 0, 1])
    }

    @Test mutating func theBolusAndStatusIconsAreRead() {
        apply(mirror(status0: 4, status1: 1, bolus: 1))
        #expect(
            state.statusIcons?.value
                == PumpStatusIcons(bolus: .autoBolus, transmitter: .outOfRange, calibrationDue: true))
        apply(mirror(status0: 1, status1: 0, bolus: 0))
        #expect(state.statusIcons?.value == PumpStatusIcons(bolus: .bolus, transmitter: .inRange))
        // Hidden, a lock or an unknown id shows nothing.
        for bolus: UInt8 in [2, 3, 200, 9] {
            apply(mirror(status0: 200, status1: 200, bolus: bolus))
            #expect(state.statusIcons?.value == PumpStatusIcons())
        }
    }

    private func iob(type: UInt8, secondsLeft: UInt32) -> ControlIQIOBResponse {
        ControlIQIOBResponse(cargo: le32(1500) + le32(secondsLeft) + le32(3000) + le32(1500) + [type])
    }

    /// Only the Mudaliar model's time left is the pump's, as t:connect shows it.
    @Test mutating func theTimeLeftOfInsulinIsReadForTheMudaliarModelOnly() {
        apply(iob(type: 0, secondsLeft: 5400))
        #expect(state.insulinActionTimeLeft?.value == 5400)
        apply(iob(type: 1, secondsLeft: 5400))
        #expect(state.insulinActionTimeLeft == nil)
        #expect(state.insulinOnBoard?.value == 1.5)
    }

    /// Session state 2 is SESSION_ACTIVE (pumpX2's and t:connect's numbering); 1 is start pending.
    private func cgmStatus(state: UInt8 = 2, calibratedAt: UInt32, startedAt: UInt32) -> CGMStatusResponse {
        CGMStatusResponse(cargo: [state] + le32(calibratedAt) + le32(startedAt) + [0])
    }

    @Test mutating func theSessionTimesArePlacedByThePumpClock() {
        let anchor = PumpClockAnchor(pumpTime: 500_000_000, phoneTime: now)
        apply(cgmStatus(calibratedAt: 500_000_000 - 3600, startedAt: 500_000_000 - 86400), anchor: anchor)
        #expect(
            state.cgmSessionTimes?.value
                == PumpCGMSessionTimes(
                    sensorStarted: now.addingTimeInterval(-86400), lastCalibration: now.addingTimeInterval(-3600)))
        // 0 is unset.
        apply(cgmStatus(calibratedAt: 0, startedAt: 500_000_000 - 86400), anchor: anchor)
        #expect(state.cgmSessionTimes?.value.lastCalibration == nil)
        // Without an anchor neither time can be placed.
        apply(cgmStatus(calibratedAt: 500_000_000 - 3600, startedAt: 500_000_000 - 86400))
        #expect(state.cgmSessionTimes?.value == PumpCGMSessionTimes(sensorStarted: nil, lastCalibration: nil))
        #expect(state.cgmSessionActive?.value == true)
        apply(cgmStatus(state: 1, calibratedAt: 0, startedAt: 500_000_000 - 86400))
        #expect(state.cgmSessionActive?.value == false)
    }
}

/// Through the session, from what the test pump reports.
@MainActor
@Suite struct PumpDetailsSessionTests {
    @Test func theIconsAndTheTimeLeftComeFromTheirReplies() async {
        let rig = Rig(configure: { $0.unsupportedReads = [] })
        rig.pump.bolusIcon = 1
        rig.pump.statusIcon1 = 1
        rig.pump.insulinTimeLeftSeconds = 5400
        rig.pump.cgmSensorStartedAt = rig.pump.wallClockAtStart - 86400
        await rig.startHeld()
        let state = await rig.session.state
        #expect(state.statusIcons?.value == PumpStatusIcons(bolus: .autoBolus, calibrationDue: true))
        #expect(state.insulinActionTimeLeft?.value == 5400)
        let started = state.cgmSessionTimes?.value.sensorStarted
        let read = state.cgmSessionTimes?.receivedAt
        if let started, let read {
            #expect(abs(read.timeIntervalSince(started) - 86400) < 120)
        } else {
            Issue.record("the sensor start wasn't placed")
        }
        #expect(state.cgmSessionTimes?.value.lastCalibration == nil)
    }
}

/// The reads t:connect makes that the bedtime check and the Details rows use: CGM status B, the pump's
/// settings and its Control-IQ Sleep schedules, at pumpX2's offsets.
@Suite struct PumpSettingsReadingTests {
    private var state = PumpState()
    private var alerts = PumpAlertLists()
    private var basal = PumpBasalParts()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private mutating func apply(_ message: any TandemMessages.Message, anchor: PumpClockAnchor? = nil) {
        _ = PumpReadings.apply(
            message, to: &state, alerts: &alerts, basal: &basal, context: .init(receivedAt: now, anchor: anchor))
    }

    private func statusB(
        state: UInt8 = 2, type: UInt8, left: UInt32, grace: Bool = false, battery: UInt8 = 3
    ) -> CgmStatusV2Response {
        CgmStatusV2Response(
            cargo: [state] + le32(0) + le32(500_000_000 - 86400) + [battery] + le32(864_000) + le32(left)
                + [type, grace ? 1 : 0])
    }

    @Test mutating func cgmStatusBCarriesTheSessionAsFormADoes() {
        let anchor = PumpClockAnchor(pumpTime: 500_000_000, phoneTime: now)
        apply(statusB(type: 3, left: 2 * 86400), anchor: anchor)
        #expect(state.cgmSessionActive?.value == true)
        #expect(state.cgmSessionTimes?.value.sensorStarted == now.addingTimeInterval(-86400))
        let session = state.cgmSession?.value
        #expect(session?.sensor == .g7 && session?.secondsRemaining == 2 * 86400 && session?.durationSeconds == 864_000)
        #expect(session?.transmitterBattery == .ok)
        // A G7 outside its grace period: the time left less the grace period, as t:connect shows it.
        #expect(state.cgmSessionEnd == now.addingTimeInterval(2 * 86400 - 12 * 3600))
        apply(statusB(type: 3, left: 3600, grace: true), anchor: anchor)
        #expect(state.cgmSessionEnd == now.addingTimeInterval(3600))
        // t:connect shows no time left for a G6.
        apply(statusB(type: 1, left: 3600), anchor: anchor)
        #expect(state.cgmSessionEnd == nil && state.cgmSession?.value.sensor == .g6)
        // State 1 is a session still starting, not a running one.
        apply(statusB(state: 1, type: 3, left: 10 * 86400), anchor: anchor)
        #expect(state.cgmSessionActive?.value == false)
    }

    @Test mutating func aShortReplyChangesNoSession() {
        apply(CgmStatusV2Response(cargo: [1, 0, 0]))
        #expect(state.cgmSession == nil && state.cgmSessionActive == nil)
    }

    @Test mutating func thePumpSettingsAreRead() {
        apply(PumpSettingsResponse(cargo: [25, 3, 1] + le16(12) + [0, 0, 0, 0]))
        #expect(
            state.pumpSettings?.value
                == PumpUserSettings(lowInsulinThresholdUnits: 25, autoOffEnabled: true, autoOffHours: 12))
        // A level of 0 is no setting, and a short reply nothing.
        apply(PumpSettingsResponse(cargo: [0, 3, 0] + le16(12) + [0, 0, 0, 0]))
        #expect(state.pumpSettings?.value.lowInsulinThresholdUnits == 25)
        apply(PumpSettingsResponse(cargo: [30]))
        #expect(state.pumpSettings?.value.lowInsulinThresholdUnits == 25)
    }

    @Test mutating func theSleepSchedulesAreRead() {
        let one: [UInt8] = [1, 0b001_1111] + le16(22 * 60 + 30) + le16(6 * 60 + 45)
        apply(ControlIQSleepScheduleResponse(cargo: one + [UInt8](repeating: 0, count: 18)))
        let schedules = state.sleepSchedules?.value ?? []
        #expect(schedules.count == 4)
        #expect(
            schedules.first
                == ControlIQSleepSchedule(enabled: true, days: 0b001_1111, startMinutes: 1350, endMinutes: 405))
        #expect(schedules.dropFirst().allSatisfy { !$0.enabled })
        // Weekdays only: a Friday (2026-12-11) starts it, a Saturday doesn't.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let friday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 22))!
        #expect(schedules[0].starts(on: friday, calendar: calendar))
        #expect(!schedules[0].starts(on: friday.addingTimeInterval(86400), calendar: calendar))
    }
}

/// When they are read: t:connect reads form B in place of A at API 3.2 or later; the settings and the
/// schedules come after the settings group.
@MainActor
@Suite struct PumpSettingsSessionTests {
    @Test func formBReplacesFormAFromAPI3_2() async {
        let rig = Rig(configure: {
            $0.apiVersion = (major: 4, minor: 0)
            $0.cgmSensorType = 3
            $0.cgmSessionSecondsLeft = 86400
        })
        await rig.startHeld()
        let state = await rig.session.state
        #expect(state.cgmSession?.value.sensor == .g7)
        #expect(state.pumpSettings?.value.lowInsulinThresholdUnits == 20)
        #expect(state.sleepSchedules?.value.first?.startMinutes == 22 * 60)
        #expect(rig.pump.arrivals(of: CGMStatusRequest.self).isEmpty)
        #expect(!rig.pump.arrivals(of: CgmStatusV2Request.self).isEmpty)
    }

    @Test func formAStaysBelowAPI3_2() async {
        let rig = Rig()
        await rig.startHeld()
        let state = await rig.session.state
        #expect(state.cgmSession == nil && state.cgmSessionActive?.value == true)
        #expect(state.pumpSettings != nil)
    }
}
