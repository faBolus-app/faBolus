import Alerts
import Foundation
import faBolusCore

// MARK: - A pump with no screen: its fixed pairing code and the recall check

extension AppModel {
    /// The dashboard shows the pump's own state in a card: a paired pump whose display is the phone. Asked of
    /// the controls, not of `hasOwnScreen`, which is false too for a pump not identified yet: a paired t:slim
    /// right after launch, before its model is read back, mustn't flash the card.
    public var showsPumpStateCard: Bool { pairing != nil && display.capabilities.controls == .phoneIsDisplay }

    /// The pairing code the user saved for a pump whose code doesn't change, to fill in when pairing again.
    public var savedPairingCode: String? { environment.pairingSecrets.savedCode }

    /// Saves the pump's fixed pairing code on this phone, or removes it with `nil`. Only offered where the
    /// capabilities say the code is fixed (`hasReusablePairingCode`).
    public func savePairingCode(_ code: String?) {
        do { try environment.pairingSecrets.saveCode(code) } catch {
            appLog.error("pairing code not saved: \(String(describing: error), privacy: .public)")
        }
    }

    /// The paired pump is on the FDA's recall list for its model and the user hasn't yet chosen to go on with
    /// it: shown as a warning until they do. The serial is the one the pairing trusts, so the check runs as
    /// soon as the first connection reports it.
    public var recallWarning: RecallWarning? {
        guard let pairing, let serial = pairing.trustedSerial,
            RecalledPumps.isRecalled(serial: serial, capabilities: pairing.model.capabilities),
            recallAcknowledgedSerial != serial
        else { return nil }
        return RecallWarning(model: pairing.model, serial: serial)
    }

    /// The user read the recall warning and goes on with the pump (by design: warn, and let them).
    public func acknowledgeRecall() {
        guard let serial = pairing?.trustedSerial else { return }
        recallAcknowledgedSerial = serial
    }

    private static let recallAcknowledgedKey = "recallAcknowledgedSerial"

    /// Observed through `recallAcknowledgement`, which the views read.
    var recallAcknowledgedSerial: UInt32? {
        get {
            _ = recallAcknowledgement
            return (environment.settingsDefaults.object(forKey: Self.recallAcknowledgedKey) as? Int).map {
                UInt32(truncatingIfNeeded: $0)
            }
        }
        set {
            environment.settingsDefaults.set(newValue.map { Int($0) }, forKey: Self.recallAcknowledgedKey)
            recallAcknowledgement += 1
        }
    }
}

// MARK: - A malfunction on a pump with no screen

extension AppModel {
    /// The malfunction to show full screen: a real malfunction (the pump's twins are already left out) on a
    /// pump whose display is the phone, until the user closes its message. It comes back on the next launch
    /// while the pump still reports it: a malfunction stops the pump for good. A pump with its own screen
    /// shows its malfunction there, and the app keeps it in the Alerts tab.
    public var malfunctionScreen: PumpAlert? {
        guard display.capabilities.controls == .phoneIsDisplay else { return nil }
        // One the pump has taken the acknowledgement of stays closed; the screen shows only while the malfunction is
        // unacknowledged.
        return (display.alerts?.value ?? []).first {
            $0.isMalfunction && !closedMalfunctionScreens.contains(Self.malfunctionScreenKey($0))
                && malfunctionAcknowledgements[Self.malfunctionScreenKey($0)] != .cleared
        }
    }

    /// The user closed the malfunction's message: its alarm stops repeating and sounding, it stays in the Alerts tab
    /// while the pump reports it, and the pump is sent its acknowledgement. The message closes whatever the pump
    /// answers; the Alerts tab shows how the acknowledgement went and offers it again until the pump has taken it.
    public func closeMalfunctionScreen(_ alert: PumpAlert) async {
        closedMalfunctionScreens.insert(Self.malfunctionScreenKey(alert))
        await alerts.acknowledge(AlertEngine.pumpAlertIdentifier(alert))
        await acknowledgeMalfunction(alert)
    }

    /// Sends the pump the acknowledgement of `alert`, a malfunction on a pump that takes one
    /// (`PumpSession.acknowledgeMalfunction`). It counts as acknowledged only once the pump's read of its
    /// unacknowledged malfunctions no longer has it.
    @discardableResult
    public func acknowledgeMalfunction(_ alert: PumpAlert) async -> DismissOutcome {
        guard alert.isMalfunction,
            AccessPolicy.evaluate(.acknowledgeMalfunction, surface: .phoneUI, context: access).allowed
        else { return .unsupported }
        let outcome = await session.acknowledgeMalfunction(alert)
        malfunctionAcknowledgements[Self.malfunctionScreenKey(alert)] = outcome
        return outcome
    }

    /// The acknowledgement of `alert` to the pump is still to be sent or taken: the Alerts tab offers it.
    public func malfunctionNeedsAcknowledging(_ alert: PumpAlert) -> Bool {
        alert.isMalfunction && display.capabilities.acknowledgesAlertsOnDismiss
            && malfunctionAcknowledgements[Self.malfunctionScreenKey(alert)] != .cleared
    }

    /// A malfunction the pump no longer reports takes its acknowledgement's result with it, so one raised again
    /// on the same bit (or on another pump) is acknowledged afresh.
    func forgetGoneMalfunctionAcknowledgements() {
        guard !malfunctionAcknowledgements.isEmpty else { return }
        let showing = Set((pump.alerts?.value ?? []).filter(\.isMalfunction).map(Self.malfunctionScreenKey))
        malfunctionAcknowledgements = malfunctionAcknowledgements.filter { showing.contains($0.key) }
    }

    /// How the acknowledgement of `alert` last went, for its Alerts row.
    public func malfunctionAcknowledgement(_ alert: PumpAlert) -> DismissOutcome? {
        malfunctionAcknowledgements[Self.malfunctionScreenKey(alert)]
    }

    private static func malfunctionScreenKey(_ alert: PumpAlert) -> String { AlertEngine.pumpAlertIdentifier(alert) }
}

// MARK: - The pump's clock

extension AppModel {
    /// The alert switches settings shows: the pump-clock notice only for a pump whose clock follows the phone's.
    public var switchableAlertCategories: [NotificationBroker.Category] {
        let followsClock = display.capabilities.managementActions.contains(.setClock)
        return AlertPolicy.switchableCategories.filter { $0 != .pumpClock || followsClock }
    }

    /// What the settings allow the session to write on its own: the pump's clock, which the phone's read-only
    /// switch stops.
    func shareAccessWithSession() async {
        await session.updateAccess(settings.access(capabilities: display.capabilities))
    }
}

// MARK: - The pump's Dexcom sensor

/// How a Dexcom write from the phone went.
public struct DexcomResult: Sendable, Equatable {
    public let succeeded: Bool
    /// A title when it shows as a modal rather than a one-line message.
    public let title: String?
    public let message: String
    /// The pump's answer didn't come: neither done nor refused, until its sensor status is read again.
    public var unconfirmed = false
}

extension AppModel {
    /// The pump's Dexcom sensor is managed from the phone: a pump with no screen of its own. Never a t:slim, whose
    /// sensor is managed on the pump.
    public var managesPumpCGM: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.cgmSession)
    }

    /// The sensor type the pump reports, read recently enough to choose a flow from; nil when it hasn't been.
    public var pumpCGMSensor: PumpCGMSession.Sensor? {
        pump.cgmSession?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)?.sensor
    }

    /// Whether the pump reports a sensor session running, read recently enough to act on; nil when it hasn't been, or
    /// the state isn't a known one, which counts as neither. A pending start counts as running: Stop is offered, and
    /// Start and the transmitter ID are held.
    public var pumpCGMSession: Bool? {
        pump.cgmSessionRunning?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
    }

    /// The pump reports a sensor session running, in a recent read.
    public var pumpCGMSessionRunning: Bool { pumpCGMSession == true }

    /// A Dexcom write may be offered: connected, no bolus going (the session refuses one then, and it would wait
    /// behind the bolus), no other Dexcom write under way, and the pump's sensor status read again since one
    /// whose answer didn't come.
    var dexcomWriteMayGo: Bool {
        managesPumpCGM && pump.link == .connected && !bolusGoingForManagement && !dexcomWriteUnderWay
            && dexcomOutcomeRead
    }

    /// A bolus is going, from any surface, an extended bolus's later part included, which blocks no bolus all now.
    var bolusGoingForManagement: Bool {
        if bolusBlock == .bolusInProgress || extendedBolusRunning { return true }
        if case .inProgress? = display.bolusState?.value { return true }
        return latestOutcome?.outcome.isInFlight == true
    }

    /// The sensor status has been read since the last Dexcom write whose answer didn't come.
    var dexcomOutcomeRead: Bool {
        guard let after = dexcomUnconfirmedAt else { return true }
        return (pump.cgmSessionActive?.receivedAt ?? .distantPast) > after
    }

    /// The G6 transmitter ID may be changed: no session running in a recent read.
    public var canSetG6TransmitterID: Bool { dexcomWriteMayGo && pumpCGMSession == false }

    /// Start Sensor is offered: no session running in a recent read, and for a G6 a transmitter set.
    public var canStartPumpCGMSession: Bool {
        guard dexcomWriteMayGo, pumpCGMSession == false else { return false }
        switch pumpCGMSensor {
        case .g6: return DexcomSensorEntry.transmitterIsSet(pump.cgmHardwareInfo?.value)
        case .g7: return true
        default: return false
        }
    }

    /// Stop Sensor is offered: a session running in a recent read.
    public var canStopPumpCGMSession: Bool { dexcomWriteMayGo && pumpCGMSessionRunning }

    private var mayManageCGM: Bool {
        AccessPolicy.evaluate(.manageCGMSession, surface: .phoneUI, context: access).allowed
    }

    /// Runs one Dexcom write and says how it went: done, refused, or not known yet when the pump's answer didn't
    /// come, which keeps the buttons off until the sensor status has been read again.
    func dexcomWrite(
        done: String, refused: (title: String?, message: String), _ write: () async -> PumpWriteOutcome
    ) async -> DexcomResult {
        guard mayManageCGM, !dexcomWriteUnderWay else { return notSentResult() }
        dexcomWriteUnderWay = true
        let outcome = await write()
        dexcomWriteUnderWay = false
        switch outcome {
        case .accepted: return DexcomResult(succeeded: true, title: nil, message: done)
        case .refused: return DexcomResult(succeeded: false, title: refused.title, message: refused.message)
        case .unconfirmed:
            dexcomUnconfirmedAt = now
            return DexcomResult(
                succeeded: false, title: DexcomCopy.unconfirmedTitle, message: DexcomCopy.unconfirmed,
                unconfirmed: true)
        case .notSent: return notSentResult()
        }
    }

    /// A write sent only with no session running, while one runs.
    private var sessionRunningResult: DexcomResult {
        DexcomResult(succeeded: false, title: nil, message: DexcomCopy.sessionRunning)
    }

    /// Why nothing was sent, as far as the app can tell.
    private func notSentResult() -> DexcomResult {
        func result(_ message: String) -> DexcomResult { DexcomResult(succeeded: false, title: nil, message: message) }
        if pump.link != .connected { return result(DexcomCopy.notConnected) }
        if bolusGoingForManagement { return result(DexcomCopy.notWhileBolus) }
        if pumpCGMSession == nil { return result(DexcomCopy.statusNotRead) }
        return result(DexcomCopy.notSent)
    }

    /// Sets the G6 transmitter ID, entered twice. Only an ID entered the same both times, and of a valid form, is
    /// sent.
    public func setG6TransmitterID(_ id: String, verify: String) async -> DexcomResult {
        guard id.uppercased() == verify.uppercased() else {
            return DexcomResult(succeeded: false, title: nil, message: DexcomCopy.transmitterMismatch)
        }
        guard !pumpCGMSessionRunning else { return sessionRunningResult }
        guard canSetG6TransmitterID else { return notSentResult() }
        return await dexcomWrite(done: DexcomCopy.transmitterSaved, refused: (nil, DexcomCopy.transmitterNotSaved)) {
            await session.setG6TransmitterID(id)
        }
    }

    /// Starts a G6 session with its sensor code, or none (blank).
    public func startG6Session(code: String) async -> DexcomResult {
        guard let sensorCode = DexcomSensorEntry.sensorCode(code) else {
            return DexcomResult(succeeded: false, title: nil, message: DexcomCopy.sensorCodeInvalid)
        }
        guard !pumpCGMSessionRunning else { return sessionRunningResult }
        guard canStartPumpCGMSession else { return notSentResult() }
        return await dexcomWrite(
            done: DexcomCopy.started, refused: (DexcomCopy.unableToStartTitle, DexcomCopy.startRefused)
        ) { await session.startG6Session(sensorCode: sensorCode) }
    }

    /// Pairs a G7 with its code, entered twice.
    public func joinG7(code: String, verify: String) async -> DexcomResult {
        guard code == verify, DexcomSensorEntry.isG7PairingCode(code) else {
            return DexcomResult(succeeded: false, title: nil, message: DexcomCopy.g7Invalid)
        }
        guard !pumpCGMSessionRunning else { return sessionRunningResult }
        guard canStartPumpCGMSession else { return notSentResult() }
        return await dexcomWrite(
            done: DexcomCopy.g7Paired, refused: (DexcomCopy.g7NotStartedTitle, DexcomCopy.g7NotStarted)
        ) { await session.joinG7(pairingCode: code) }
    }

    /// Stops the sensor session, after two questions.
    public func stopPumpCGMSession() async -> DexcomResult {
        guard canStopPumpCGMSession else { return notSentResult() }
        return await dexcomWrite(done: DexcomCopy.stopped, refused: (nil, DexcomCopy.notStopped)) {
            await session.stopCGMSession()
        }
    }
}

// MARK: - Stopping and resuming insulin, and the cartridge

extension AppModel {
    /// Insulin is stopped and resumed from the phone: a pump with no screen of its own. Never a t:slim.
    public var managesInsulin: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.suspendResume)
    }

    /// The cartridge is changed and filled from the phone: a pump with no screen of its own. Never a t:slim.
    public var managesCartridge: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.cartridgeChange)
    }

    /// Whether the pump reports insulin stopped by the user, from a read recent enough to act on (the pump status
    /// freshness); nil when there is none, which counts as neither.
    public var insulinState: Bool? {
        pump.basalDeliveryState?.valueIfFresh(within: freshness.pumpStatusStaleAfter, now: now)?.isSuspended
    }

    /// The pump reports insulin stopped, in a recent read.
    public var insulinStopped: Bool { insulinState == true }

    /// The same, from what every screen shows: what holds a bolus until insulin is resumed, on any pump.
    public var insulinIsStopped: Bool {
        display.reportsInsulinStopped(within: freshness.pumpStatusStaleAfter, now: now)
    }

    /// Whether insulin is stopped, asked of the pump now; nil when it doesn't answer.
    public func readInsulinStopped() async -> Bool? { await session.readInsulinStopped() }

    /// Where the pump is in a cartridge procedure, asked of it now; nil when it doesn't answer.
    public func readLoadProcedure() async -> LoadProcedure? { await session.readLoadProcedure() }

    /// Runs one write that restarts insulin or loads, with its buttons off wherever they are shown until it ends.
    private func therapyWrite<T>(_ write: () async -> T) async -> T? {
        guard !therapyWriteUnderWay else { return nil }
        therapyWriteUnderWay = true
        defer { therapyWriteUnderWay = false }
        return await write()
    }

    /// Stops all insulin delivery: a safety stop, never blocked by read-only, nor by another stop, restart or
    /// cartridge step waiting for its answer (the session sends only one stop at a time). An answer that didn't
    /// come is said as such, never as stopped or not.
    public func stopInsulin() async -> String {
        guard AccessPolicy.evaluate(.suspendInsulin, surface: .phoneUI, context: access).allowed else {
            return PumpTherapyCopy.notStopped
        }
        switch await session.suspendInsulin() {
        case .accepted: return PumpTherapyCopy.stopped
        case .unconfirmed: return PumpTherapyCopy.unconfirmed
        case .refused, .notSent: return PumpTherapyCopy.notStopped
        }
    }

    /// Resumes insulin, refused first without a cartridge or with its tubing unfilled, saying which. `afterCartridge` uses the
    /// cartridge flow's words, which add the BG check.
    public func resumeInsulin(afterCartridge: Bool = false) async -> (refusal: ResumeRefusal?, message: String) {
        guard AccessPolicy.evaluate(.resumeInsulin, surface: .phoneUI, context: access).allowed else {
            return (nil, PumpTherapyCopy.notResumed)
        }
        switch await therapyWrite({ await session.resumeInsulin() }) {
        case .refused(let refusal)?: return (refusal, refusal.message)
        case .sent(.accepted)?: return (nil, afterCartridge ? PumpTherapyCopy.resumedTestBG : PumpTherapyCopy.resumed)
        case .sent(.unconfirmed)?: return (nil, PumpTherapyCopy.unconfirmed)
        case .sent?, nil: return (nil, PumpTherapyCopy.notResumed)
        }
    }

    /// Therapy is delivering, read fresh: a cartridge step asks to stop it first.
    public func deliveringTherapy() async -> Bool? { await session.deliveringTherapy() }

    /// One step of the cartridge procedure, through the policy, one at a time. The pump's reports from here on
    /// are collected afresh in `cartridgeProgress`. An answer that didn't come is `.unconfirmed`: the step may
    /// have been done, so it is never offered again as if it failed.
    public func cartridgeStep(_ step: CartridgeStep) async -> PumpWriteOutcome {
        guard AccessPolicy.evaluate(.cartridgeAndFill, surface: .phoneUI, context: access).allowed else {
            cartridgeStepProblem = access.phoneReadOnly ? .viewOnly : .notConnected
            return .notSent
        }
        let outcome = await therapyWrite { () async -> PumpWriteOutcome in
            cartridgeProgress = []
            switch step {
            case .startChange: return await session.startCartridgeChange()
            case .load: return await session.loadCartridge()
            case .startFillTubing: return await session.startFillTubing()
            case .finishFillTubing: return await session.finishFillTubing()
            case .fillCannula(let units): return await session.fillCannula(units: units)
            }
        }
        guard let outcome else {
            cartridgeStepProblem = .busy
            return .notSent
        }
        cartridgeStepProblem = await session.cartridgeStepProblem
        return outcome
    }

    /// The fill alert the pump shows now, answered with a modal: the prime limit first.
    public var fillAlert: PumpAlert? {
        guard managesCartridge else { return nil }
        let showing = (display.alerts?.value ?? []).filter { FillAlert($0) != nil }
        return showing.first { FillAlert($0) == .primeLimit } ?? showing.first
    }

    /// The modal's OK: acknowledges the alert, an ordinary dismissal. True once the pump no longer shows it.
    public func acknowledgeFillAlert(_ alert: PumpAlert) async -> Bool { await dismiss(alert) == .cleared }
}

/// A step of the cartridge procedure the app sends.
public enum CartridgeStep: Sendable, Hashable {
    case startChange, load, startFillTubing, finishFillTubing
    case fillCannula(units: Double)
}

// MARK: - Find My Pump

extension AppModel {
    /// The Find My Pump button shows: a pump the app manages that way, which is every Mobi. Never on a t:slim.
    public var offersFindMyPump: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.findMyPump)
    }

    /// How long the button stays locked after the pump takes a press.
    static let findMyPumpLock: Double = 10

    /// Makes the pump beep and vibrate (`PumpSession.findMyPump`). Once the pump has taken it the button locks for 10
    /// s; a refusal or no answer shows the error and leaves it unlocked.
    public func findMyPump() async {
        guard !findMyPumpLocked, !findMyPumpSending else { return }
        guard AccessPolicy.evaluate(.findMyPump, surface: .phoneUI, context: access).allowed else {
            findMyPumpResult = .notSent
            return
        }
        findMyPumpSending = true
        findMyPumpResult = nil
        let outcome = await session.findMyPump()
        findMyPumpSending = false
        findMyPumpResult = outcome
        guard outcome == .accepted else { return }
        findMyPumpLocked = true
        let wait = environment.wait
        Task { [weak self] in
            await wait(Self.findMyPumpLock)
            self?.findMyPumpLocked = false
            // The pump has stopped by now: "beeping" mustn't outlast it. An error stays until the next press.
            if self?.findMyPumpResult == .accepted { self?.findMyPumpResult = nil }
        }
    }
}

/// What Find My Pump's button says after a press.
public enum FindMyPumpCopy {
    public static let title = "Beep the pump"
    /// The button while it is locked.
    public static let playing = "Beeping…"
    public static let description = "Makes the pump beep and vibrate so you can find it."
    public static let sent = "The pump is beeping and vibrating."
    public static let failed = "The pump didn't beep. Try again."

    /// The line under the button after a press, or nil before one.
    public static func message(_ outcome: PumpWriteOutcome?) -> String? {
        outcome.map { $0 == .accepted ? sent : $0 == .unconfirmed ? unanswered : failed }
    }

    /// The pump's answer didn't come: it may have beeped.
    public static let unanswered = "The pump didn't answer, so it may or may not have beeped."
}

/// A paired pump the FDA recalled.
public struct RecallWarning: Sendable, Hashable {
    public let model: PumpModel
    public let serial: UInt32

    public var title: String { "This \(model.displayName) is on an FDA recall" }

    public var message: String {
        "Pump serial \(serial) is on the FDA's Class 1 recall list for the Tandem \(model.displayName). Contact Tandem "
            + "Diabetes Care (\(PumpMalfunctionCopy.supportPhone)) about replacing it. You can keep using faBolus "
            + "with it meanwhile."
    }

    public var url: URL { RecalledPumps.recallURL }
}
