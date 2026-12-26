import Foundation
import Testing
import faBolusCore

@testable import NightscoutUpload

/// The pump box's own lines, the CGM box and the phone's battery.
@Suite struct StatusTests {
    private func observed<T>(_ value: T, _ age: TimeInterval = 0) -> Observed<T> {
        Observed(value, measuredAt: t0.addingTimeInterval(-age), receivedAt: t0.addingTimeInterval(-age))
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: UploadItem.encoder.encode(value)) as? [String: Any])
    }

    private func pump(_ change: (inout PumpState) -> Void = { _ in }) -> PumpState {
        var state = PumpState()
        state.battery = observed(PumpBattery(percent: 65, isCharging: true), 60)
        state.controlIQ = observed(ControlIQStatus(isEnabled: true, activity: .sleep), 600)
        state.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: false), 30)
        state.cgmSessionRunning = observed(true, 600)
        state.profile = observed(profile(), 86_400)
        change(&state)
        return state
    }

    private func profile(_ name: String = "Weekday", basal: Double? = 0.8) -> InsulinDeliveryProfile {
        InsulinDeliveryProfile(
            profileID: 1, name: name, insulinDurationMinutes: 300, carbEntryEnabled: true,
            segments: [
                .init(
                    startMinute: 0, basalUnitsPerHour: basal, carbRatio: 9, targetMgdl: 110, insulinSensitivity: 45)
            ], wallClockOffset: 0)
    }

    private let details = NightscoutSensor.Details(
        started: t0.addingTimeInterval(-3 * 86_400), lastCalibration: t0.addingTimeInterval(-7200),
        timeLeft: "< 5 hr", transmitterBattery: "OK", transmitterID: "8ABC12")

    private func sensor(_ state: PumpState) -> NightscoutSensor? {
        NightscoutSensor(state, details: details, freshness: .standard, now: t0)
    }

    private func lines(_ status: NightscoutStatus?) throws -> [String: AnyHashable]? {
        let pump = try object(#require(status))["pump"] as? [String: Any]
        return pump?["extended"] as? [String: AnyHashable]
    }

    // MARK: The pump's box

    @Test func thePumpBoxGetsItsLines() throws {
        let state = pump()
        let all = NightscoutStatus(
            state, sendsMode: true, sensor: sensor(state), freshness: .standard, now: t0)
        #expect(
            try lines(all) == [
                "ActiveProfile": "Weekday", "Charging": "Yes", "Control-IQ": "On", "Mode": "Sleep",
                "Sensor time left": "under 5 hr",
                "Transmitter battery": "OK"
            ])
        // The settings reads are minutes older than the rest, and don't make the status older.
        #expect(all?.at == t0.addingTimeInterval(-60))
    }

    @Test func aLineOfASwitchThatIsOffStaysOut() throws {
        #expect(
            try lines(NightscoutStatus(pump(), freshness: .standard, now: t0))
                == ["ActiveProfile": "Weekday", "Charging": "Yes", "Control-IQ": "On"])
    }

    /// Nightguard skips a status with lines but no profile, and then shows 0 U left.
    @Test func withoutTheProfilesNameThereAreNoLines() throws {
        let state = pump {
            $0.profile = nil
            $0.reservoirUnits = observed(142, 60)
        }
        let status = NightscoutStatus(state, sendsMode: true, sensor: sensor(state), freshness: .standard, now: t0)
        #expect(try lines(status) == nil)
        #expect((try object(#require(status))["pump"] as? [String: Any])?["reservoir"] as? Double == 142)
    }

    @Test(arguments: [("", "Pump"), ("<b>Sick", "‹b>Sick")])
    func aProfilesNameIsSafeInTheSitesPage(_ name: String, _ sent: String) throws {
        let status = NightscoutStatus(
            pump { $0.profile = observed(profile(name)) }, freshness: .standard, now: t0)
        #expect(try lines(status)?["ActiveProfile"] == sent as AnyHashable)
    }

    // MARK: A temp rate

    private func tempLines(
        _ percent: Int, left: TimeInterval? = 44.5 * 60, basal: Double? = 0.8,
        _ change: (inout PumpState) -> Void = { _ in }
    ) throws -> [String: Double] {
        let state = pump {
            $0.profile = observed(profile(basal: basal))
            $0.tempRate = observed(
                PumpTempRate(percent: percent, endsAt: left.map { t0.addingTimeInterval($0) }), 60)
            change(&$0)
        }
        let all = try #require(try lines(NightscoutStatus(state, freshness: .standard, now: t0)))
        return ["BaseBasalRate", "TempBasalAbsoluteRate", "TempBasalRemaining"].reduce(into: [:]) {
            $0[$1] = all[$1] as? Double
        }
    }

    @Test func aTempRateGoesAsItWasSet() throws {
        #expect(
            try tempLines(150) == ["BaseBasalRate": 0.8, "TempBasalAbsoluteRate": 1.2, "TempBasalRemaining": 45])
        #expect(try tempLines(0)["TempBasalAbsoluteRate"] == 0)
    }

    @Test func aTempRateNotKnownWholeStaysOut() throws {
        #expect(try tempLines(150, left: nil).isEmpty && tempLines(150, left: -1).isEmpty)
        #expect(try tempLines(150, basal: nil).isEmpty && tempLines(150, basal: 0).isEmpty)
        #expect(try tempLines(150) { $0.basalDeliveryState = observed(.suspended) }.isEmpty)
        #expect(try tempLines(150) { $0.tempRate = observed(nil) }.isEmpty)
        #expect(
            try tempLines(150) {
                $0.tempRate = observed(
                    PumpTempRate(percent: 150, endsAt: t0.addingTimeInterval(600)),
                    FreshnessThresholds.standard.pumpStatusStaleAfter + 1)
            }.isEmpty)
    }

    @Test func aLineThePumpHasNotSaidLatelyStaysOut() throws {
        let state = pump {
            $0.battery = observed(PumpBattery(percent: 65, isCharging: nil), 60)
            $0.controlIQ = observed(
                ControlIQStatus(isEnabled: false, activity: .exercise),
                FreshnessThresholds.standard.settingsStatusStaleAfter + 1)
        }
        #expect(
            try lines(NightscoutStatus(state, sendsMode: true, freshness: .standard, now: t0))
                == ["ActiveProfile": "Weekday"])
        // Lines alone are no pump status.
        let old = pump { $0.battery = nil }
        #expect(NightscoutStatus(old, sendsMode: true, freshness: .standard, now: t0) == nil)
    }

    // MARK: The CGM's box

    @Test func theSensorGoesInTheFieldsTheSiteReads() throws {
        let status = NightscoutStatus(nil, sensor: sensor(pump()), freshness: .standard, now: t0)
        let sent = try object(#require(status))
        #expect(sent["pump"] == nil && sent["uploader"] == nil && sent["isCharging"] == nil)
        let box = try #require(sent["xdripjs"] as? [String: Any])
        let at = Int(t0.timeIntervalSince1970 * 1000)
        #expect(box["timestamp"] as? Int == at - 30_000 && box["sessionStart"] as? Int == at - 3 * 86_400_000)
        #expect(box["lastCalibrationDate"] as? Int == at - 7_200_000)
        #expect(box["state"] as? Int == 6 && box["stateString"] as? String == "OK")
        #expect(box["txId"] as? String == "8ABC12" && box["txStatusString"] as? String == "OK")
        // The pump gives no number for these.
        #expect(box["voltagea"] == nil && box["rssi"] == nil && box["mode"] == nil)
    }

    @Test(
        arguments: [
            (.low, 6), (.high, 6), (.warmingUp, 2), (.calibrate, 7), (.sensorFailed, 11), (.noReading, 0),
            (.unknown(40), 0)
        ] as [(PumpCGMState, Int)]) func eachStateHasItsNumber(_ state: PumpCGMState, _ code: Int)
    {
        #expect(
            sensor(pump { $0.cgmDisplay = observed(PumpCGMDisplay(state: state, checkBG: false)) })?.code == code)
    }

    @Test func anEndedSessionIsStoppedWhateverTheScreenShows() {
        let stopped = sensor(pump { $0.cgmSessionRunning = observed(false, 60) })
        #expect(stopped?.code == 1 && stopped?.at == t0.addingTimeInterval(-60))
    }

    /// The session is read less often than the screen.
    @Test func aWarmUpSinceTheSessionWasReadIsANewSensor() {
        func shown(_ age: TimeInterval, _ state: PumpCGMState = .warmingUp) -> Int? {
            sensor(
                pump {
                    $0.cgmSessionRunning = observed(false, 300)
                    $0.cgmDisplay = observed(PumpCGMDisplay(state: state, checkBG: false), age)
                })?.code
        }
        #expect(shown(60) == 2 && shown(400) == 1 && shown(60, .noError) == 1)
    }

    @Test func anOldStateIsNotSent() {
        #expect(
            sensor(pump { $0.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: false), 3600) }) == nil)
        #expect(sensor(PumpState()) == nil)
    }

    // MARK: The phone

    @Test func thePhonesBatteryGoesWhileThePumpIsAway() throws {
        let phone = try #require(PhoneBattery(level: 0.42, isCharging: true))
        let away = pump { $0.battery = observed(PumpBattery(percent: 65, isCharging: nil), 3600) }
        let status = try #require(NightscoutStatus(away, phone: phone, freshness: .standard, now: t0))
        let sent = try object(status)
        #expect(status.at == t0 && sent["pump"] == nil && sent["isCharging"] as? Bool == true)
        #expect((sent["uploader"] as? [String: Any])?["battery"] as? Int == 42)
        #expect(NightscoutStatus(nil, freshness: .standard, now: t0) == nil)
    }

    /// The pump's last values can still be recent when it has just gone out of reach.
    @Test func thePhonesBatteryIsFromNowWhateverThePumpsAge() throws {
        let phone = PhoneBattery(level: 0.12, isCharging: false)
        let gone = pump { $0.battery = observed(PumpBattery(percent: 65, isCharging: nil), 600) }
        let status = try #require(NightscoutStatus(gone, phone: phone, freshness: .standard, now: t0))
        let sent = try object(status)
        let clock = (sent["pump"] as? [String: Any])?["clock"] as? String
        #expect(status.at == t0 && sent["created_at"] as? String == NightscoutTime.text(t0))
        #expect(clock == NightscoutTime.text(t0.addingTimeInterval(-600)))
        var ledger = SentLedger(site: "https://site.example")
        ledger.statusAt = t0.addingTimeInterval(-300)
        #expect(ledger.isDue(statusFrom: status.at, now: t0))
    }

    /// Nightscout takes 0 for no battery, and iOS says -1 when it can't tell.
    @Test func anEmptyBatteryIsStillShownAndAnUnknownOneIsNot() {
        #expect(PhoneBattery(level: 0, isCharging: false)?.percent == 1)
        #expect(PhoneBattery(level: 1, isCharging: false)?.percent == 100)
        #expect(
            PhoneBattery(level: -1, isCharging: false) == nil && PhoneBattery(level: .nan, isCharging: false) == nil)
    }

    // MARK: Switches

    @Test func theTransmitterIDGoesOffWithTheSensor() {
        var choices = UploadChoices()
        for choice in [UploadChoices.Choice.sensor, .transmitterID, .phone] { choices.turnOn(choice, from: t0) }
        #expect(choices.earliest == nil)
        choices.turnOff(.sensor)
        #expect(!choices.isOn(.transmitterID) && choices.isOn(.phone))
    }
}
