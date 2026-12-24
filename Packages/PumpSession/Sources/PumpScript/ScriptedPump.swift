import Foundation
import TandemAuth
import TandemBLE
import TandemLink
import TandemMessages

/// A t:slim X2 or a Mobi (`Profile`) and its radio, as CoreBluetooth would report them, for running the
/// real session and link with no pump. A t:slim pairs with the legacy 16-character code, or with J-PAKE on a
/// 6-digit code (`jpakeCode`); a Mobi with J-PAKE only. It answers the handshake, the status reads the
/// session makes, the signed bolus writes and the history log, and keeps a bolus engine: a granted
/// permission, an initiated bolus that waits `pendingSeconds` and then delivers at
/// `deliveryMilliunitsPerSecond` of clock time, cancel, a stop on the pump, release, and the history
/// records a t:slim writes for each step. Every reply is framed and signed as the pump's would be,
/// so the link's checks run on it unchanged.
///
/// Faults are set per request (`answers`): a captured reply in place of the scripted one, an op-77 with
/// or without a drop, silence, a drop before or after the pump acts on the request, or a damaged reply (a
/// bad CRC or signature, another request's txId, or the reply twice). With `raisesNotices` the pump also
/// sends a qualifying-events notice for each of its own changes.
///
/// The Mobi profile plays what real Mobis are on record doing: its name and PumpVersion model number, the
/// pairing-step byte, J-PAKE only on a fixed code with the link dropped at key confirmation on a wrong one,
/// API 3.8, the 15 s `requesting` phase and its delivery rates, a cancel during `requesting` that leaves no
/// record of the bolus, a second BolusPermission refused while a bolus starts, LastBolusStatus C in the
/// captured layout, the charging byte with its history records, and notices lost while the link is down.
/// What no record shows is a knob with a stated default (`repliesVerify`, `otherAppReplies`, bit 19,
/// `unsupportedReads`, `pairingBeforeReady`), never taken as how a Mobi behaves.
@MainActor
public final class ScriptedPump {
    public nonisolated static let peripheralID = UUID(uuidString: "00000000-0000-0000-0000-00000000C0DE")!
    /// The legacy pairing code. The signing key is its bytes.
    public nonisolated static let code = "ABCDEFGHIJKLMNOP"
    /// The Mobi's pairing code. A Mobi's code is fixed (printed by its cartridge area), so a pairing again
    /// takes the same one.
    public nonisolated static let mobiCode = "246810"

    /// Which pump the script plays, at which API version.
    public enum Profile: Sendable, Hashable {
        /// A t:slim X2: API 2.5 unless given, as P1.
        case tslimX2(api: ApiVersion = .v2_5)
        /// A Mobi: API 3.8 unless given, firmware 7.9.0.1 and 7.9.0.2 as captured, inside Tandem's window.
        case mobi(api: ApiVersion = ApiVersion(major: 3, minor: 8))

        public var api: ApiVersion {
            switch self {
            case .tslimX2(let api), .mobi(let api): return api
            }
        }

        public var isMobi: Bool {
            if case .mobi = self { return true }
            return false
        }
    }

    public let profile: Profile
    public var isMobi: Bool { profile.isMobi }

    public var name: String
    public var serialNumber: UInt32 = 1693
    /// The ARM and MSP software versions PumpVersion reports: with the serial, the unit a support record
    /// is kept for.
    public var softwareVersion: UInt32 = 7
    /// PumpVersion's part number (bytes 20-23). No Mobi's is on record: a value for the information screen only.
    public var partNumber: UInt32 = 1_001_234
    /// A Mobi's per-processor software read (op 142): the version it answers for each processor type, in the
    /// layout pumpX2 decodes from captured Mobi replies. A type not listed answers with no version. Placeholders:
    /// what a Mobi reports for each isn't used for anything but the information screen.
    public var processorSoftware: [Int: String] = [0: "1.0.0-arm", 1: "1.0.0-ble", 2: "1.0.0-msp"]
    public var apiVersion: (major: Int, minor: Int)
    /// PumpVersion's model number (byte 44): 1000354 for a t:slim X2 and 1004000 for a Mobi, as pumpX2
    /// captured each. Nil reports 0, a number no model has.
    public var modelNumber: UInt32?
    /// The Device Information Service's model number string. A t:slim's is its model number; a Mobi's isn't
    /// on record, so it reports none.
    public var deviceInformationModelNumber: String?
    public var inRange = true
    public var poweredOn = true
    public var linked = false
    /// The pump rejects the pairing code.
    public var rejectsPairing = false
    /// A 6-digit pump, as P2 is: it pairs with J-PAKE on this code. Nil for a legacy pump.
    public var jpakeCode: String?
    /// The secret the pump keeps from its last J-PAKE pairing. A reconnect (rounds 3 and 4 only) must
    /// confirm with it, and any other is refused.
    public var jpakeSecret: [UInt8]?

    /// The pump's wall clock (seconds since 2008, local) at clock time 0, as TimeSinceReset's
    /// `currentTime` reports it and history records are stamped.
    public var wallClockAtStart: UInt32 = 512_442_842
    /// Seconds since the pump booted, at clock time 0 (TimeSinceReset's `pumpTimeSinceReset`).
    public var uptimeAtStart: UInt32 = 1_905_413

    // MARK: Readings

    public var insulinOnBoardMilliunits: UInt32 = 500
    public var reservoirUnits = 150 { didSet { if reservoirUnits != oldValue { notice(.remainingInsulin) } } }
    public var batteryPercent = 80 { didSet { if batteryPercent != oldValue { notice(.battery) } } }
    /// CurrentBattery's charging byte. A Mobi also logs ChargingStarted or ChargingStopped as it toggles, as
    /// its history logs show; which notice it raises, if any, isn't on record, so none is sent.
    public var charging = false {
        didSet {
            guard isMobi, charging != oldValue else { return }
            appendHistory(
                typeId: charging ? ChargingStartedHistoryLog.typeId : ChargingStoppedHistoryLog.typeId, body: [])
        }
    }
    public var carbRatioMilli: UInt32 = 10_000
    public var correctionFactor = 40
    /// The insulin delivery profiles, slot 0 the active one. Each segment's fields all set unless `unset` says.
    public var profiles: [ScriptedProfile] = [ScriptedProfile()]
    public var targetMgdl = 110
    public var maxBolusMilliunits = 25_000
    /// The IOB the calculator reply itself reports (op-115).
    public var calculatorInsulinOnBoardMilliunits: UInt32 = 500
    /// The CGM reading and how long before now it was measured, or nil for none.
    public var glucose: (mgdl: Int, ageSeconds: Double)? = (120, 60) {
        didSet {
            if glucose?.mgdl != oldValue?.mgdl || glucose?.ageSeconds != oldValue?.ageSeconds { notice(.cgmChange) }
        }
    }
    /// The home-screen trend icon id (4 is flat, 0 no arrow, 8-13 a Libre's Check BG).
    public var trendIcon = 4
    /// The home-screen CGM alert icon id: 255 is no error, the only one that shows the reading. Which icon a
    /// t:slim shows in which sensor state is unconfirmed.
    public var cgmAlertIcon = 255
    /// The CGM reading's status: 1 valid, 2 LOW, 3 HIGH. What number a t:slim sends with LOW or HIGH is
    /// unconfirmed.
    public var egvStatus: UInt8 = 1
    /// The calculator snapshot lets the CGM reading fill in a correction (byte 37). Which pump states clear
    /// it is unconfirmed.
    public var glucoseAutoFillAllowed = true
    /// The calculator snapshot's carb entry (byte 13): carbs on for the active profile. The byte is t:connect's
    /// parser's; what a t:slim reports in the carb ratio with carbs off is unconfirmed (this one keeps its
    /// ratio).
    public var carbEntryEnabled = true
    /// The calculator snapshot's insulin bolused in the last hour (byte 20).
    public var bolusedLastHourMilliunits: UInt32 = 0
    /// The calculator snapshot's too-many-boluses flags: the hourly limit (byte 24) and IOB (byte 25).
    /// What sets them on a t:slim is unconfirmed.
    public var tooManyBolusesHourlyLimit = false
    public var tooManyBolusesIOB = false
    public var cgmHardwareInfo = "8KX21P"
    public var basalMilliunitsPerHour: UInt32 = 800
    /// The home-screen basal icon id (byte 5): 0 basal, 2 temp rate, 3 zero temp rate, 4 suspended. The ids
    /// are pumpX2's; which a t:slim shows when is unconfirmed.
    public var basalIcon = 0
    /// The home-screen status icons (bytes 2 and 3) and bolus icon (byte 4), with pumpX2's ids: status 0 is 0,
    /// 1 transmitter, 4 transmitter out of range; status 1 is 0, 1 blood drop; bolus is 0 bolus, 1 auto-bolus,
    /// 200 hidden. Which a t:slim shows when is unconfirmed.
    /// InsulinStatus's low-insulin level (byte 3), units, and the home screen's "+" (mirror byte 7).
    public var insulinLowThreshold = 20
    public var insulinPlusIcon = false
    /// InsulinStatus's fill status (byte 2): 0 normal, 1 plus, 2 low, 3 empty, as Tandem's Mobi app reads it.
    /// What a Mobi sends at each level isn't on record.
    public var cartridgeFillStatus: UInt8 = 0
    /// CurrentBasalStatus's modified bits (byte 8): suspended by the user (bit 0), from `suspended`; a temp
    /// rate (bit 1), from `tempRatePercent`; the algorithm (bit 2), from `algorithmAdjusting`. The bits are
    /// Tandem's Mobi app's; which a pump sets when isn't on record.
    public var suspended = false
    public var algorithmAdjusting = false
    /// When the running temp rate ends, seconds from its start, for TempRateStatus (byte 12).
    public var tempRateDurationSeconds: UInt32 = 30 * 60
    /// The secondary feature set's dynamic CGM warm-up bit (PumpFeaturesV2 index 6, bit 9), which turns a
    /// Mobi's CGM status read to form C.
    public var dynamicCGMWarmUp = false
    /// The Dexcom feature set's bits (PumpFeaturesV2 index 4): G6 0x02 and G7 0x04, as pumpX2 names them. What a
    /// Mobi reports there isn't on record; both by default.
    public var dexcomFeatures: UInt32 = 0x06
    /// The control feature set's bits (PumpFeaturesV2 index 2). Bit 30 marks Tandem's test-firmware request; a
    /// production Mobi presumably leaves it clear, so none by default.
    public var controlFeatures: UInt32 = 0
    /// The pump's max bolus setting (GlobalMaxBolusSettings), milliunits.
    public var maxBolusSettingMilliunits = 25_000
    /// The pump's basal limit (BasalLimitSettings), milliunits an hour.
    public var basalLimitMilliunits: UInt32 = 3000
    /// HighestAAM's id and fault id, for a malfunction's code. Not on record from a Mobi.
    public var highestAam: (id: UInt32, fault: UInt32) = (0, 0)
    /// HighestAAM's byte 8, the kind of the highest (Tandem's Mobi app's AAMType: 4 a malfunction).
    public var highestAamKind: UInt8 = 4
    /// A Mobi's unacknowledged malfunctions (ActiveAamBits for kind 4, its first eight bytes): each new
    /// malfunction bit is set here until its acknowledgement (DismissNotification kind 4) clears it. Not on
    /// record from a Mobi.
    public var unacknowledgedMalfunctions: UInt64 = 0
    /// Answers a malfunction acknowledgement with this status, leaving the malfunction unacknowledged when it
    /// isn't 0.
    public var malfunctionAcknowledgementStatus: UInt8 = 0
    /// The Mobi's snooze settings (op 116): on, and its minutes. Not on record from a Mobi.
    public var snooze: (enabled: Bool, minutes: Int) = (false, 10)
    public var statusIcon0 = 200
    public var statusIcon1 = 200
    public var bolusIcon = 200
    /// The IOB reply's model (byte 16: 0 Mudaliar, 1 Swan) and time left of insulin action (byte 4).
    public var iobType = 0
    public var insulinTimeLeftSeconds: UInt32 = 0
    /// CGM status B's grace period time left (byte 14, with the grace flag at 19), or nil for no grace period.
    public var graceSecondsLeft: UInt32?
    /// CGM status B's sensor type (byte 18: 1 G6, 2 Libre 2, 3 G7), session time left and length (seconds)
    /// and transmitter battery (byte 9: 3 OK).
    public var cgmSensorType = 1
    public var cgmSessionSecondsLeft: UInt32 = 0
    public var cgmSessionSeconds: UInt32 = 0
    public var cgmTransmitterBattery = 3
    /// PumpSettings: the low-insulin alert level (units), and Auto-Off (on, and its hours).
    public var lowInsulinAlertUnits = 20
    public var autoOffEnabled = false
    public var autoOffHours = 12
    /// The four Control-IQ Sleep schedules: on, days (Monday bit 0), start and end in minutes after midnight.
    public var sleepSchedules: [(enabled: Bool, days: Int, start: Int, end: Int)] = [
        (true, 0x7F, 22 * 60, 7 * 60), (false, 0, 0, 0), (false, 0, 0, 0), (false, 0, 0, 0)
    ]
    /// The CGM status replies' session state (byte 0: 0 stopped, 1 start pending, 2 active, 3 stop pending).
    public var cgmSessionState: UInt8 = 2
    /// The CGM status reply's sensor start and last calibration, pump time, 0 for unset.
    public var cgmSensorStartedAt: UInt32 = 0
    public var cgmLastCalibrationAt: UInt32 = 0
    /// The running temp rate's percent as TempRate reports it, or nil for none.
    public var tempRatePercent: Int?
    public var controlIQEnabled = false
    /// ControlIQInfoV2's weight (u16 at 1) in its unit (byte 3: 1 pounds, 2 kilograms, 0 not set) and total daily
    /// insulin (byte 4, whole units); 0 is not set.
    public var controlIQWeight = 0
    public var controlIQWeightUnit: UInt8 = 1
    public var controlIQTotalDailyInsulin = 0
    /// ControlIQInfoV2's user mode (byte 5, pumpX2's offset): 0 normal, 1 sleep, 2 exercise.
    public var controlIQUserMode = 0 { didSet { if controlIQUserMode != oldValue { notice(.controlIQInfo) } } }
    public var alertBitmap: UInt64 = 0 { didSet { if alertBitmap != oldValue { notice(.alert) } } }
    public var alarmBitmap: UInt64 = 0 { didSet { if alarmBitmap != oldValue { notice(.alarm) } } }
    public var cgmAlertBitmap: UInt64 = 0 { didSet { if cgmAlertBitmap != oldValue { notice(.cgmAlert) } } }
    public var reminderBitmap: UInt64 = 0 { didSet { if reminderBitmap != oldValue { notice(.reminder) } } }
    public var malfunctionBitmap: UInt64 = 0 {
        didSet {
            guard malfunctionBitmap != oldValue else { return }
            let raised = malfunctionBitmap & ~oldValue
            unacknowledgedMalfunctions = (unacknowledgedMalfunctions | raised) & malfunctionBitmap
            notice(.malfunction)
        }
    }
    /// A cartridge is in: without one the pump refuses bolus permission.
    public var cartridgeLoaded = true
    /// Answers a DismissNotification with status 0 but leaves the alert showing, as some firmware may.
    public var dismissLeavesAlert = false
    /// Times a Mobi was asked to play its sound (Find My Pump), and the status it answers. Not on record from a
    /// Mobi.
    public var soundsPlayed = 0
    /// The alarms', alerts' and CGM alerts' sounds each time it was.
    public var soundsWhenPlayed: [(alarms: Int, alerts: Int, cgm: Int)] = []
    public var playSoundStatus: UInt8 = 0
    /// A Mobi was told to forget the phone (DisconnectPump). Only a status-0 reply is on record.
    public var toldToUnpair = false
    /// The clock times a Mobi was set to (ChangeTimeDate), and the status it answers. Each one taken moves its
    /// clock and adds a Time Changed record (type 13, its body a guess: the time before, then after).
    public var clockSetTo: [UInt32] = []
    public var changeTimeDateStatus: UInt8 = 0
    /// A Mobi's Dexcom writes: each status it answers, the codes it took, and a G7 join's pairing status
    /// (byte 1: 0 succeeded, 3 an invalid code, by Tandem's Mobi app's numbering). Not on record beyond status 0.
    public var cgmWriteStatus: UInt8 = 0
    /// A Mobi's cartridge procedure: the change completed (PumpStatus bit 4) and the tubing filled (with a
    /// cartridge in, bit 15), the status its suspend, resume and cartridge writes answer, and the fills it took.
    /// Each step's control-stream messages follow it a second later (`holdPumpButton` sends the tubing's).
    public var cartridgeChangeCompleted = true
    public var tubingFilled = true
    /// While a tubing fill is under way, LoadStatus's prime-tubing status (byte 2: 2 entered, 4 paused by
    /// PrimeTubingSuspend); nil with no fill.
    public var fillTubingStatus: UInt8?
    /// What PrimeTubingSuspend answers.
    public var primeTubingSuspendStatus: UInt8 = 0
    public var therapyWriteStatus: UInt8 = 0
    public var cannulaFills: [Int] = []
    /// The user holds the pump button down (true) or lets it go during a tubing fill: the pump reports it.
    public func holdPumpButton(_ held: Bool) {
        transport?.controlStream(FillTubingStateStreamResponse(cargo: [held ? 1 : 0]))
    }
    public var g6SensorCodes: [Int] = []
    public var g7PairingCodes: [Int] = []
    public var g7PairingStatus: UInt8 = 0
    /// The G7 pairing code the pump holds, in its CGM info read (op 196, bytes 64-79), or nil for none; a G7
    /// paired here stores its code. Answered only on a Mobi. What a Mobi holds there, and when it clears it, isn't
    /// on record.
    public var storedG7PairingCode: String?
    /// A Mobi's sensor type writes: SetSensorType's acknowledgement (byte 1, by Tandem's Mobi app's numbering: 1 a
    /// session running, 2 an invalid type, 3 a malfunction, 4 no support package, 5 the wrong screen state), and
    /// each type taken (1 G6, 3 G7). The status is `cgmWriteStatus`. Not on record from a Mobi.
    public var sensorTypeAcknowledgement: UInt8 = 0
    public var sensorTypesSet: [Int] = []
    /// SetSensorType answers with an empty reply, and takes nothing.
    public var sensorTypeEmptyReply = false
    /// Every BG entry sent (RemoteBgEntry's 11 bytes: BG, calibrate flag, entry type, source, pump time, bolus).
    public var bgEntries: [[UInt8]] = []
    /// A Mobi's calibrations (a BG entry with its calibrate flag on): the status it answers, and each fingerstick it
    /// took (mg/dL), each moving the CGM status's last calibration to now. A real Mobi's history log has one from
    /// Tandem's app; its reply isn't on record.
    public var calibrationStatus: UInt8 = 0
    public var calibrations: [Int] = []
    /// CGM status C's warm-up time left (bytes 22-23), seconds.
    public var cgmWarmUpSecondsLeft = 0
    /// A Mobi's temp rate writes: the status SetTempRate and StopTempRate answer, SetTempRate's result (byte 3:
    /// 1 bad values, 2 can't now, 3 one already running), and each temp rate taken as (minutes, percent).
    public var tempRateWriteStatus: UInt8 = 0
    public var tempRateResult: UInt8 = 0
    /// SetTempRate's reply leaves out the result byte (taken all the same).
    public var tempRateReplyShort = false
    public var tempRatesSet: [(minutes: Int, percent: Int)] = []
    public var tempRatesStopped = 0
    /// A Mobi's Control-IQ activity writes: the status SetModes answers, and each mode command it took (1 sleep on,
    /// 2 sleep off, 3 exercise on, 4 exercise off). A taken start ends the other activity, as Tandem's Mobi app
    /// expects (unverified on a pump); a taken stop of an activity that isn't on changes nothing.
    public var setModesStatus: UInt8 = 0
    public var modesSet: [Int] = []
    /// A Mobi's sleep schedule writes: the status SetSleepSchedule answers, and each one it took as (slot, the
    /// change mask). A taken write applies every field it carries, the mask aside (what the pump does with a
    /// clear bit is unknown).
    public var sleepScheduleWriteStatus: UInt8 = 0
    public var sleepSchedulesSet: [(slot: Int, mask: Int)] = []
    /// A Mobi's profile writes: the status each one answers, the status type (byte 1) the IDP writes add to it
    /// (2 done, 1 a value out of range, 0 an invalid operation, as Tandem's Mobi app names them), and the opcode
    /// of each one taken. A write is taken only when both say so; activating answers the status alone.
    public var profileWriteStatus: UInt8 = 0
    public var profileWriteStatusType: UInt8 = 2
    public var profileWritesTaken: [UInt8] = []
    var takesProfileWrite: Bool { profileWriteStatus == 0 && profileWriteStatusType == 2 }
    var profileWriteReply: [UInt8] { [profileWriteStatus, profileWriteStatusType] }
    /// The pump's nine reminders as its Reminders reply (op 89) gives them, in its order: low glucose, high
    /// glucose, site change, the four meal-bolus reminders, after bolus, additional bolus. Then the low and high
    /// glucose levels (mg/dL) and the site change's days. Not on record from a Mobi.
    public var reminders: [(enabled: Bool, frequency: UInt32, start: Int, end: Int, days: Int)] = Array(
        repeating: (enabled: false, frequency: 0, start: 0, end: 0, days: 0), count: 9)
    public var lowGlucoseReminderMgdl = 80
    public var highGlucoseReminderMgdl = 200
    public var siteChangeDays = 3
    /// The status a Mobi's alert and reminder writes answer (low insulin, Auto-Off, the glucose, meal-bolus and
    /// site change reminders, and the three CGM alerts), and the masks each took, in order. A refused write changes
    /// nothing. None of these writes is on record from a Mobi.
    public var alertWriteStatus: UInt8 = 0
    public var alertWriteMasks: [Int] = []
    /// What Auto-Off answers in place of `alertWriteStatus`, when set.
    public var autoOffWriteStatus: UInt8?
    /// The pump's CGM alerts as its settings replies give them (ops 91, 93 and 95): high and low glucose (on, the
    /// level in mg/dL, the repeat in minutes, 0 for never), rise and fall (on, mg/dL a minute), and out of range
    /// (on, minutes). The values Tandem's Mobi app falls back to; not on record from a Mobi.
    public var cgmHighAlert: (enabled: Bool, mgdl: Int, repeatMinutes: Int) = (true, 200, 0)
    public var cgmLowAlert: (enabled: Bool, mgdl: Int, repeatMinutes: Int) = (true, 80, 0)
    public var cgmRiseAlert: (enabled: Bool, rate: Int) = (false, 3)
    public var cgmFallAlert: (enabled: Bool, rate: Int) = (false, 3)
    public var cgmOutOfRangeAlert: (enabled: Bool, minutes: Int) = (true, 20)
    /// A Mobi's delivery limit writes: the status SetMaxBasalLimit and SetMaxBolusLimit each answer, and each limit
    /// taken, milliunits. A max bolus taken moves the calculator's max bolus too (`maxBolusMilliunits`), taken here
    /// to be the same setting. Neither write checks the limit against the profiles: whether a Mobi does isn't on
    /// record.
    public var basalLimitWriteStatus: UInt8 = 0
    public var maxBolusLimitWriteStatus: UInt8 = 0
    public var basalLimitsSet: [Int] = []
    public var maxBolusLimitsSet: [Int] = []
    /// A Mobi's Control-IQ settings write: the status ChangeControlIQSettings answers, the reasons for refusing its
    /// reply names (bytes 1 and 2), and the cargo of each one taken. A write is taken with status 0, whatever bits
    /// go beside it; it applies only the settings its mask names, and turning Control-IQ off ends Sleep or Exercise.
    public var controlIQSettingsWriteStatus: UInt8 = 0
    public var controlIQSettingsRefusal: UInt16 = 0
    public var controlIQSettingsTaken: [[UInt8]] = []
    /// The write is answered with no bytes at all, and nothing is taken.
    public var controlIQSettingsEmptyReply = false
    /// A Mobi's quick bolus (PumpGlobals bytes 0 to 5): on, the step type (0 units, 1 grams), the units step in
    /// milliunits and the carbs step in milligrams. Not on record from a Mobi beyond its offsets.
    public var quickBolusEnabled = false
    public var quickBolusType: UInt8 = 0
    public var quickBolusUnitsStep = 500
    public var quickBolusCarbsStep = 2000
    /// The status SetQuickBolusSettings answers, and the cargo of each one taken. A write is taken only with status
    /// 0, and applies only the settings its mask names (1 on, 2 type, 4 units step, 8 carbs step).
    public var quickBolusWriteStatus: UInt8 = 0
    public var quickBolusTaken: [[UInt8]] = []
    /// The write is answered with no bytes at all, and nothing is taken.
    public var quickBolusEmptyReply = false
    /// The pump's sounds as its PumpGlobals reply (op 87) gives them, bytes 7-13, each 0 loudest beep to 3 vibrate,
    /// and its CGM alerts' sound (CGMHardwareInfo byte 16: 0 vibrate, 1 soft, 2 normal, 3 repeating lows). Not on
    /// record from a Mobi.
    public var sounds:
        (
            button: Int, quickBolus: Int, bolus: Int, reminders: Int, alerts: Int, alarms: Int,
            fillTubing: Int
        ) = (0, 0, 0, 0, 0, 0, 0)
    public var cgmSound = 2
    /// What the snooze and sounds writes answer in place of `alertWriteStatus`, when set.
    public var snoozeWriteStatus: UInt8?
    public var soundsWriteStatus: UInt8?
    /// A Mobi's developer-menu writes (FactoryResetB, ActivateShelfMode): the cargo each reply carries (a status
    /// byte, as Tandem's Mobi app reads it, 0 taking it; pumpX2's layout has none, and an empty reply takes it too),
    /// and what it took: each reset's serial, and the shelf mode starts. None is on record from a Mobi.
    public var developerWriteReply: [UInt8] = [0]
    public var factoryResets: [UInt32] = []
    public var shelfModeStarts = 0
    /// A Mobi's test-firmware request (TipsControlGenericTest): the status it answers (1 an unknown test, 2 an
    /// unknown command, by Tandem's Mobi app's numbering), and each one's six parameters taken.
    public var testRequestStatus: UInt8 = 0
    public var testRequests: [[UInt32]] = []

    // MARK: Faults

    public enum Answer: Sendable {
        /// The scripted reply.
        case normal
        /// This cargo in place of the scripted reply (a captured frame's cargo).
        case cargo([UInt8])
        /// An op-77 with this error code, then a link drop about 90 ms later when `drops`.
        case error(code: UInt8, drops: Bool)
        /// No reply at all.
        case silent
        /// The pump acts on the request and its reply is lost.
        case actedWithoutReply
        /// The link drops once the request arrives: after the pump acted on it when `acted`, before
        /// when not.
        case drop(acted: Bool)
        /// These qualifying events, then the scripted reply: a notice that reaches the phone while the
        /// request is in flight.
        case notice(QualifyingEvent)
        /// The pump acts, and its reply arrives with its CRC broken.
        case badCRC
        /// The pump acts, and its signed reply carries a signature made with another key. Only for a
        /// request whose reply is signed.
        case badSignature
        /// The pump acts, and its reply carries a txId no request uses: the request's with its top bit
        /// flipped, so it can't be matched to another request in flight.
        case wrongTxId
        /// The pump acts once, and its reply arrives twice.
        case duplicate
        /// The pump acts now, and its reply arrives this many seconds later. How long a t:slim takes to
        /// answer any request is unconfirmed.
        case late(seconds: Double)
        /// The pump doesn't act, and this reply comes in place of its own: a fake answer, as the Debug menu
        /// fakes a sensor-type reply.
        case reply(any ResponseMessage)
    }
    /// Answers by request, overriding the scripted one each time it arrives.
    public var answers: [MessageKey: Answer] = [:]

    /// The Debug menu's fake answers, as Tandem's developer menu fakes them: a sensor-type change answered with this
    /// acknowledgement (byte 1, its status 0) in place of the pump's own, or nil for the pump's own.
    public func fakeSensorTypeAcknowledgement(_ acknowledgement: Int?) {
        answers[MessageKey(SetSensorTypeRequest.self)] = acknowledgement.map {
            .reply(SetSensorTypeResponse(cargo: [0, UInt8(truncatingIfNeeded: $0)]))
        }
    }

    /// The Debug menu's fake G7 join that times out: the pump never answers one.
    public func fakeG7JoinTimeout(_ on: Bool) {
        answers[MessageKey(SetDexcomG7PairingCodeRequest.self)] = on ? .silent : nil
    }
    /// Answers for the next arrival only, consumed in order.
    public var nextAnswers: [MessageKey: [Answer]] = [:]
    /// Reads this pump doesn't support, answered as P1 does: op-77 with cargo `00 00`, then a drop.
    public var unsupportedReads: Set<MessageKey> = [
        MessageKey(LoadStatusRequest.self), MessageKey(CurrentEgvGuiDataV2Request.self)
    ]
    /// Stop answering anything.
    public var silent = false

    // MARK: Mobi knobs

    /// The pairing step a Mobi advertises in its manufacturer data's last byte: on the charging pad (0x11),
    /// then ready for the code once its button is double-pressed (0x12).
    public enum PairingStep: UInt8, Sendable {
        case onChargingPad = 0x11
        case readyForCode = 0x12
    }
    public var pairingStep: PairingStep = .readyForCode {
        didSet { if pairingStep != oldValue { transport?.advertise() } }
    }
    /// The bytes before the pairing step, in Tandem's layout: company 0x059D, format 0, then the
    /// authentication method. Only the last byte is on record from a Mobi, so the method byte is a placeholder.
    public var manufacturerDataPrefix: [UInt8] = [0x9D, 0x05, 0x00, 0x01]
    /// The manufacturer data a Mobi advertises with each sighting during a scan (nil for a t:slim).
    public var manufacturerData: [UInt8]? { isMobi ? manufacturerDataPrefix + [pairingStep.rawValue] : nil }
    /// How a Mobi not yet ready for its code answers a first J-PAKE round. Not on record; silence, the
    /// worst case for the pairing's timeout, unless a test says otherwise.
    public var pairingBeforeReady: Answer = .silent
    /// Signed replies verify under the session key. No one has verified a Mobi's reply signature, so this
    /// is a knob: true by default; false signs every signed reply (op-77s included) with another key, which
    /// the link takes on a Mobi as an unverified reply.
    public var repliesVerify = true

    /// Another app's reply to its own request on the same characteristic: iOS sends every subscribed app's
    /// replies to each, and two apps' txIds can meet. Signed with that app's key, so on CONTROL it can't
    /// verify under this session's; on CURRENT_STATUS nothing tells it apart.
    public enum OtherAppReply: Sendable {
        /// Arrives before the pump's reply to this request, with this cargo (nil: the pump's reply's).
        case before(cargo: [UInt8]? = nil)
        /// Arrives after it.
        case after(cargo: [UInt8]? = nil)
    }
    /// Another app's reply with each arrival of a request, by request. How often this happens on a real
    /// Mobi isn't on record; none by default.
    public var otherAppReplies: [MessageKey: OtherAppReply] = [:]
    /// The key another app's replies are signed with.
    public nonisolated static let otherAppKey = [UInt8](repeating: 0x5A, count: 32)

    /// Bit 19 (`pumpCommunicationsSuspended`) is set: `suspendCommunications()` raises it in a notice and
    /// `resumeCommunications()` sends the notice without it. What sets it on a Mobi and for how long isn't
    /// on record.
    public internal(set) var communicationsSuspended = false
    /// How the pump answers a request that reaches it while bit 19 is set (one already written when it was
    /// raised). Not on record; the scripted reply unless a test says otherwise.
    public var answerWhileSuspended: Answer = .normal

    /// Reads Tandem's Mobi app never sends, which a Mobi's read plan mustn't send either: TempRate (op 43), and
    /// the first forms of the CGM status and the last bolus, where the Mobi app asks only B or C. (It does read
    /// the home-screen mirror, which a Mobi answers here as a t:slim does.) How a Mobi answers one isn't on
    /// record (nor is any Mobi op-77); the Mobi profile answers them as P1 does (op-77, then a drop) by
    /// default, so a suite fails if the read plan sends one. Take them out of `unsupportedReads` to answer them
    /// as written.
    public nonisolated static let readsNotOnRecordForMobi: Set<MessageKey> = [
        MessageKey(TempRateRequest.self), MessageKey(CGMStatusRequest.self), MessageKey(LastBolusStatusV2Request.self)
    ]

    // MARK: Notices

    /// Send a qualifying-events notice for each of the pump's own changes: an alert, alarm, reminder,
    /// CGM-alert or malfunction bitmap set or cleared (its own bit), a bolus accepted, starting to deliver
    /// or ending (bolus change), a new reading (CGM change), the battery (battery) and the reservoir
    /// (remaining insulin). Off by default: which bit a t:slim raises for which change is unconfirmed, and
    /// a pump that raises none is the worst case. The session's timed reads cover it for status, not for
    /// alerts, which, as in Tandem's apps, are read only on connecting, a notice, a dismiss and a bolus. A change made while
    /// answering a request (a cancel, a dismiss) sends its notice before that reply; that order is
    /// unconfirmed too. A bolus's start and end are timed at its acceptance, at the rate then.
    public var raisesNotices = false
    /// The notices sent because of `raisesNotices`, in order.
    public private(set) var noticesSent: [QualifyingEvent] = []
    /// The notices a Mobi raised while the link was down, which it never sends later.
    public private(set) var noticesMissed: [QualifyingEvent] = []
    /// Keep each notice's bits set until the phone clears them (writes the qualifying-events
    /// characteristic), and send no notice for a bit that is still set. Off by default: whether a t:slim
    /// holds its bits until cleared is unconfirmed, though t:connect's clear after authenticating and after
    /// every notice suggests it might (guess #30).
    public var holdsNoticesUntilCleared = false
    /// The bits set and not yet cleared, kept across connections. Set it to start with bits left over from
    /// an earlier connection.
    public var heldNotices: QualifyingEvent = []
    /// How many times the phone has cleared the qualifying events (written zero to the characteristic).
    public internal(set) var noticeClears = 0

    func notice(_ events: QualifyingEvent) {
        guard raisesNotices, let transport else { return }
        // A Mobi never replays a notice raised during a drop: a third-party driver showed a bolus "running"
        // for two hours until it added a timed read.
        if isMobi, !linked {
            noticesMissed.append(events)
            return
        }
        noticesSent.append(events)
        transport.qualifyingEvents(events)
    }

    /// Raises bit 19 in a notice, whatever `raisesNotices` says.
    public func suspendCommunications() {
        communicationsSuspended = true
        transport?.sendNotice(.pumpCommunicationsSuspended)
    }

    /// Clears bit 19: a notice without it, carrying `events`. An empty bitmap is no notice at all (the link
    /// ignores one), and which bits a Mobi sends as it clears isn't on record, so the heartbeat stands in.
    public func resumeCommunications(with events: QualifyingEvent = .heartbeat) {
        precondition(!events.isEmpty && !events.contains(.pumpCommunicationsSuspended))
        communicationsSuspended = false
        transport?.sendNotice(events)
    }

    // MARK: Bolus engine

    public struct Bolus: Sendable, Equatable {
        public let id: Int
        public let requestedMilliunits: UInt32
        /// When the pump accepted it, or when it started on the pump.
        public let startedAt: LinkTime
        /// When insulin starts to flow: after the pending phase for a remote bolus.
        public let deliversFrom: LinkTime
        /// Set when something ends it before it delivers everything.
        public var stop: Stop?
        /// How it ended, once it has.
        public var ended: Stop?
        /// CurrentBolusStatus's source byte: 8 for a remote bolus, as in the capture of bolus 3; 0 for one
        /// started on the pump, unconfirmed.
        public let source: UInt8
        /// Whether the records for the start of delivery are written.
        public var deliveryRecorded = false
        public let carbs: Int
        public let bg: Int
        public let typeBitmask: Int
        public let foodMilliunits: UInt32
        public let correctionMilliunits: UInt32
        public let iobMilliunits: UInt32
    }

    /// When a bolus ends, or is to end, and the completion status the pump records for it.
    public struct Stop: Sendable, Equatable {
        public let at: LinkTime
        public let completionStatus: Int
    }

    /// The completion status in a bolus's completed record. `delivered` and `cancelled` are what a t:slim
    /// at API 4.0 records (P3): `cancelled` for a cancel from the phone or the pump's screen alike. The
    /// others are unconfirmed (docs/UNVERIFIED-GUESSES.md #19), so a test that depends on them tests a guess.
    public enum CompletionStatus {
        public static let delivered = 3
        public static let cancelled = 0
        public static let alarm = 1
        public static let malfunction = 2
    }

    public var nextBolusId = 10650
    /// 1 U per 40 s, the rate of the one recorded t:slim bolus (bolus 3: activated at pump time
    /// 0x1A8E638A, completed 40 s later). A Mobi's is 1 U per 28.75 s below 10 U, measured by a third-party
    /// Mobi driver across three days of pump logs. A test that doesn't time delivery can raise it.
    public var deliveryMilliunitsPerSecond: Double
    /// A Mobi delivers a bolus of 10 U or more faster, the whole bolus at 1 U per 11.2 s (the same logs). Nil
    /// for a t:slim, whose one recorded bolus was 1 U.
    public var largeBolusMilliunitsPerSecond: Double?

    /// The rate a bolus of `milliunits` delivers at.
    public func deliveryRate(milliunits: UInt32) -> Double {
        if let large = largeBolusMilliunitsPerSecond, milliunits >= 10_000 { return large }
        return deliveryMilliunitsPerSecond
    }
    /// How long an accepted remote bolus stays pending (CurrentBolusStatus 2) before it delivers: 15 s in
    /// the capture of bolus 3, between its initiate records and its activated record.
    public var pendingSeconds: Double = 15
    /// The pump drops a pending bolus instead of delivering it: nothing goes in, and its status read
    /// stops naming it. Unconfirmed: no record shows how a t:slim does this.
    public var dropsPendingBolus = false

    /// How long a remote bolus of `milliunits` takes from acceptance to its end: the pending phase, then
    /// delivery at the current rate.
    public func deliverySeconds(milliunits: UInt32) -> Double {
        pendingSeconds + Double(milliunits) / deliveryRate(milliunits: milliunits)
    }
    public internal(set) var grantedPermission: Int? {
        didSet { grantedPermissionAt = grantedPermission.map { _ in clock.now } }
    }
    /// When the permission held now was granted.
    public private(set) var grantedPermissionAt: LinkTime?
    /// How long a granted permission a Mobi holds keeps refusing another (status 1). On record only for a
    /// second request a second after the first; how long a Mobi holds a permission no bolus or release
    /// follows isn't, so after this a new request is granted and replaces it. Nil refuses until it's used or
    /// released.
    public var heldPermissionRefusesFor: Double? = 60
    public internal(set) var activeBolus: Bolus?
    public private(set) var completed: [Bolus] = []
    /// Permissions released without a bolus.
    public internal(set) var released: [Int] = []
    /// Boluses a Mobi dropped on a cancel during `requesting`: it keeps no record of them.
    public internal(set) var cancelledWhileRequesting: [Bolus] = []

    /// An extended bolus's later part. Tandem's Mobi app has delivered and cancelled one on record, but how
    /// the pump runs it isn't: here it starts when the now part's full time is up (with no now part, after
    /// the pending phase), delivers evenly over its duration, is reported by ExtendedBolusStatus as status 1
    /// from acceptance to its end, and a cancel naming the bolus stops both parts. All of it is a guess
    /// (docs/UNVERIFIED-GUESSES.md), so a test that depends on it tests a guess.
    public struct ExtendedPart: Sendable, Equatable {
        public let id: Int
        public let requestedMilliunits: UInt32
        public let durationSeconds: UInt32
        public let acceptedAt: LinkTime
        public let startsAt: LinkTime
        public var stop: Stop?
        public var ended: Stop?
        public var endsAt: LinkTime { startsAt + Double(durationSeconds) }
    }
    public internal(set) var activeExtended: ExtendedPart?
    public private(set) var completedExtended: [ExtendedPart] = []

    /// The units of `part` delivered by `time` (now), evenly over its duration.
    public func deliveredMilliunits(_ part: ExtendedPart, at time: LinkTime? = nil) -> UInt32 {
        let t = min(time ?? clock.now, part.stop?.at ?? .infinity, part.endsAt)
        guard t > part.startsAt, part.durationSeconds > 0 else { return 0 }
        if t >= part.endsAt { return part.requestedMilliunits }
        let share = (t - part.startsAt) / Double(part.durationSeconds)
        return min(part.requestedMilliunits, UInt32((Double(part.requestedMilliunits) * share).rounded(.down)))
    }

    /// Ends the later part once its time is up or it was stopped.
    func settleExtended() {
        guard var part = activeExtended else { return }
        let end = min(part.stop?.at ?? part.endsAt, part.endsAt)
        guard clock.now >= end else { return }
        part.ended = Stop(
            at: end,
            completionStatus: end < part.endsAt
                ? (part.stop?.completionStatus ?? CompletionStatus.cancelled) : CompletionStatus.delivered)
        activeExtended = nil
        completedExtended.append(part)
        notice(.bolusChange)
    }

    /// Accepts an extended bolus's later part, with its now part (if any) already accepted.
    func acceptExtended(id: Int, milliunits: UInt32, seconds: UInt32, nowMilliunits: UInt32) {
        let starts =
            activeBolus.map { $0.deliversFrom + Double(nowMilliunits) / deliveryRate(milliunits: nowMilliunits) }
            ?? clock.now + pendingSeconds
        activeExtended = ExtendedPart(
            id: id, requestedMilliunits: milliunits, durationSeconds: seconds, acceptedAt: clock.now, startsAt: starts)
        if raisesNotices {
            let end = starts + Double(seconds)
            _ = clock.schedule(after: end - clock.now) { [weak self] in self?.settleExtended() }
        }
        notice(.bolusChange)
    }

    // MARK: History

    public var firstSequence: UInt32 = 1000
    public private(set) var historyRecords: [[UInt8]] = []
    /// Records per stream frame: t:connect's capture never shows more than 3.
    public var recordsPerFrame = 3
    /// The most records one history request is answered with: past it the stream ends, as a page cut short
    /// does, without its oldest records. Nil answers every record asked for.
    public var historyRecordsPerRequest: Int?

    // MARK: What arrived

    public struct Arrival: Sendable, Equatable {
        public let characteristic: Characteristic
        public let opCode: UInt8
        public let txId: UInt8
        public let cargo: [UInt8]
        /// The signed trailer's pump time, for a signed request.
        public let signedTime: UInt32?
    }
    public internal(set) var arrivals: [Arrival] = []

    weak var transport: ScriptedTransport?
    let clock: ScriptClock

    public init(clock: ScriptClock, profile: Profile = .tslimX2()) {
        self.clock = clock
        self.profile = profile
        apiVersion = (profile.api.major, profile.api.minor)
        switch profile {
        case .tslimX2:
            name = "tslim X2 ***693"
            modelNumber = 1_000_354
            deviceInformationModelNumber = "1000354"
            deliveryMilliunitsPerSecond = 25
        case .mobi:
            name = "Tandem Mobi 693"
            modelNumber = 1_004_000
            jpakeCode = Self.mobiCode
            // P1's unsupported reads are a t:slim's; a Mobi's answers to them aren't on record. Strict about
            // what Tandem's Mobi app never sends, so a read plan that sends one draws a drop in the suites.
            unsupportedReads = Self.readsNotOnRecordForMobi
            deliveryMilliunitsPerSecond = 1000 / 28.745858684009523
            largeBolusMilliunitsPerSecond = 1000 / 11.200233479381131
        }
    }

    public var wallClock: UInt32 { wallClockAtStart &+ UInt32(clock.now) }
    public var uptime: UInt32 { uptimeAtStart &+ UInt32(clock.now) }

    public func arrivals(of type: (some Message).Type) -> [Arrival] {
        let key = MessageKey(type)
        return arrivals.filter { $0.characteristic == key.characteristic && $0.opCode == key.opCode }
    }

    // MARK: History records

    /// Appends a 26-byte history record of `typeId` stamped now (or `at`), with `body` at bytes 10...25,
    /// after the records the bolus engine has due by now, so sequence numbers follow pump time.
    @discardableResult
    public func appendHistory(typeId: Int, at pumpTime: UInt32? = nil, body: [UInt8]) -> UInt32 {
        settleBolus()
        return append(typeId: typeId, at: pumpTime, body: body)
    }

    @discardableResult
    private func append(typeId: Int, at pumpTime: UInt32? = nil, body: [UInt8]) -> UInt32 {
        let seq = lastSequence.map { $0 &+ 1 } ?? firstSequence
        historyRecords.append(Self.record(typeId: typeId, pumpTime: pumpTime ?? wallClock, sequence: seq, body: body))
        return seq
    }

    /// Raw records, kept with their own sequence numbers (records taken from a capture).
    public func loadHistory(_ records: [[UInt8]]) {
        precondition(records.allSatisfy { $0.count == 26 })
        historyRecords += records
        historyRecords.sort { readU32($0, 6) < readU32($1, 6) }
    }

    /// The oldest and newest sequence numbers held.
    public var firstHeldSequence: UInt32? { historyRecords.map { readU32($0, 6) }.min() }
    public var lastSequence: UInt32? { historyRecords.map { readU32($0, 6) }.max() }

    public static func record(typeId: Int, pumpTime: UInt32, sequence: UInt32, body: [UInt8]) -> [UInt8] {
        var r = le16(typeId) + le32(pumpTime) + le32(sequence) + body
        r += [UInt8](repeating: 0, count: max(0, 26 - r.count))
        return Array(r.prefix(26))
    }

    public static func bolusCompletedBody(
        bolusId: Int, completionStatus: Int, iob: Float, delivered: Float, requested: Float
    ) -> [UInt8] {
        le16(completionStatus) + le16(bolusId) + float(iob) + float(delivered) + float(requested)
    }

    /// A bolus started on the pump itself, as if from its own screen or before an app relaunch. It delivers
    /// at once, with no pending phase and no initiate or requested records.
    public func startBolus(id: Int, milliunits: UInt32) {
        activeBolus = Bolus(
            id: id, requestedMilliunits: milliunits, startedAt: clock.now, deliversFrom: clock.now, source: 0,
            carbs: 0, bg: 0, typeBitmask: 8, foodMilliunits: 0, correctionMilliunits: 0, iobMilliunits: 0)
        notice(.bolusChange)
        scheduleBolusSteps()
        settleBolus()
    }

    /// An extended bolus whose later part already runs, as before an app relaunch: from now, for `seconds`, with
    /// its now part over. Like `acceptExtended`, how a Mobi runs one is a guess (docs/UNVERIFIED-GUESSES.md).
    public func startExtended(id: Int, milliunits: UInt32, seconds: UInt32) {
        activeExtended = ExtendedPart(
            id: id, requestedMilliunits: milliunits, durationSeconds: seconds, acceptedAt: clock.now,
            startsAt: clock.now)
        if raisesNotices {
            _ = clock.schedule(after: Double(seconds)) { [weak self] in self?.settleExtended() }
        }
        notice(.bolusChange)
    }

    /// Ends the active bolus now, as an alarm, a malfunction or a stop on the pump's own screen does, with
    /// that completion status (see `CompletionStatus`), and raises `alarmBit` in the alarm bitmap.
    public func stopBolus(completionStatus: Int, alarmBit: Int? = nil) {
        if let alarmBit { alarmBitmap |= 1 << UInt64(alarmBit) }
        settleBolus()
        guard var bolus = activeBolus else { return }
        bolus.stop = Stop(at: clock.now, completionStatus: completionStatus)
        activeBolus = bolus
        settleBolus()
    }

    /// Stops every bolus running, an extended bolus's later part too, as a suspend is taken here to do: Tandem's
    /// Mobi app sends one without checking for a bolus, and its alarm after a long one says every delivery has
    /// stopped. What a real Mobi does to a running bolus on a suspend is a guess (docs/UNVERIFIED-GUESSES.md).
    func stopDeliveries() {
        if var part = activeExtended {
            part.stop = Stop(at: clock.now, completionStatus: CompletionStatus.cancelled)
            activeExtended = part
            settleExtended()
        }
        stopBolus(completionStatus: CompletionStatus.cancelled)
    }

    // MARK: Bolus progress

    /// Accepts a remote bolus: it goes pending, and the pump writes its initiate and requested records.
    func acceptBolus(_ bolus: Bolus) {
        activeBolus = bolus
        append(typeId: IobSnapshotPreBolusHistoryLog.typeId, body: iobSnapshotBody(bolus))
        for (typeId, body) in Self.requestRecords(bolus, at: wallClock) { append(typeId: typeId, body: body) }
        if dropsPendingBolus {
            activeBolus?.stop = Stop(at: bolus.deliversFrom, completionStatus: CompletionStatus.cancelled)
        }
        notice(.bolusChange)
        scheduleBolusSteps()
    }

    /// With `raisesNotices`, settles the active bolus when it starts to deliver and when it's due to end,
    /// so its notices go out then rather than on the next request.
    private func scheduleBolusSteps() {
        guard raisesNotices, let bolus = activeBolus else { return }
        let fullEnd =
            bolus.deliversFrom + Double(bolus.requestedMilliunits) / deliveryRate(milliunits: bolus.requestedMilliunits)
        for due in [bolus.deliversFrom, fullEnd] where due > clock.now {
            _ = clock.schedule(after: due - clock.now) { [weak self] in self?.settleBolus() }
        }
    }

    /// Writes what has happened to the active bolus by now: the start of delivery, then its end, when it
    /// moves to `completed`.
    func settleBolus() {
        guard var bolus = activeBolus else { return }
        let fullEnd =
            bolus.deliversFrom + Double(bolus.requestedMilliunits) / deliveryRate(milliunits: bolus.requestedMilliunits)
        let end = min(bolus.stop?.at ?? fullEnd, fullEnd)
        if !bolus.deliveryRecorded, clock.now >= bolus.deliversFrom, end > bolus.deliversFrom {
            bolus.deliveryRecorded = true
            activeBolus = bolus
            let at = wallClockAtStart &+ UInt32(bolus.deliversFrom)
            append(typeId: BolusActivatedHistoryLog.typeId, at: at, body: Self.activatedBody(bolus))
            append(typeId: BolusDeliveryHistoryLog.typeId, at: at, body: Self.deliveryBody(bolus, delivered: nil))
            notice(.bolusChange)
        }
        guard clock.now >= end else { return }
        let status =
            end < fullEnd
            ? (bolus.stop?.completionStatus ?? CompletionStatus.cancelled) : CompletionStatus.delivered
        bolus.ended = Stop(at: end, completionStatus: status)
        activeBolus = nil
        completed.append(bolus)
        let delivered = deliveredMilliunits(bolus, at: end)
        let at = wallClockAtStart &+ UInt32(end)
        if bolus.deliveryRecorded {
            append(typeId: BolusDeliveryHistoryLog.typeId, at: at, body: Self.deliveryBody(bolus, delivered: delivered))
            append(typeId: IobSnapshotPostBolusHistoryLog.typeId, at: at, body: iobSnapshotBody(bolus))
        }
        append(
            typeId: BolusCompletedHistoryLog.typeId, at: at,
            body: Self.bolusCompletedBody(
                bolusId: bolus.id, completionStatus: status, iob: Float(insulinOnBoardMilliunits) / 1000,
                delivered: Float(delivered) / 1000, requested: Float(bolus.requestedMilliunits) / 1000))
        notice(.bolusChange)
    }

    public func deliveredMilliunits(_ bolus: Bolus, at time: LinkTime? = nil) -> UInt32 {
        let t = min(time ?? clock.now, bolus.stop?.at ?? .infinity)
        let rate = deliveryRate(milliunits: bolus.requestedMilliunits)
        // Past its full time the whole bolus went in: rate × time can fall a hair short of the amount at a
        // rate that isn't a whole number of milliunits a second (a Mobi's).
        if t >= bolus.deliversFrom + Double(bolus.requestedMilliunits) / rate { return bolus.requestedMilliunits }
        let delivered = max(0, t - bolus.deliversFrom) * rate
        return min(bolus.requestedMilliunits, UInt32(delivered.rounded(.down)))
    }

    // MARK: Bolus records

    // The records a t:slim writes for a remote bolus, in the layout and order of the capture of bolus 3
    // (Captures.swift): at the request the pre-bolus IOB snapshot (206), requested (64, 65, 66), a
    // permission change (295) and the initiate records (292, 293, 343, 298); when delivery starts,
    // activated (55) and delivery (280); at the end a second 280, the post-bolus IOB snapshot (207) and
    // completed (20). The bolus ID, amounts, carbs, BG and times follow the request; a constant byte is the
    // capture's value and its meaning is unconfirmed, as is every field that bolus left at 0.

    static func requestRecords(_ b: Bolus, at requestTime: UInt32) -> [(Int, [UInt8])] {
        let iob = Float(b.iobMilliunits) / 1000
        return [
            (
                BolusRequestedMsg1HistoryLog.typeId,
                le16(b.id) + [3, b.correctionMilliunits > 0 ? 1 : 0] + le16(b.carbs) + le16(b.bg) + float(iob)
                    + le32(0)
            ),
            (
                BolusRequestedMsg2HistoryLog.typeId,
                le16(b.id) + [4, 100] + le16(0) + le16(0) + le16(0) + le16(0) + [1, 0, 1, 0]
            ),
            (
                BolusRequestedMsg3HistoryLog.typeId,
                le16(b.id) + le16(0) + float(Float(b.foodMilliunits) / 1000)
                    + float(Float(b.correctionMilliunits) / 1000) + float(Float(b.requestedMilliunits) / 1000)
            ),
            (BolusPermissionChangeHistoryLog.typeId, le16(b.id) + [0, 1, 1]),
            (
                InitiateBolusRequestMsg1HistoryLog.typeId,
                le32(requestTime) + [0, UInt8(b.typeBitmask & 0xFF)] + le16(b.id) + le32(b.requestedMilliunits)
                    + le32(b.foodMilliunits)
            ),
            (
                InitiateBolusRequestMsg2HistoryLog.typeId,
                [0, 0] + le16(b.id) + le32(b.correctionMilliunits) + le32(0) + le16(b.carbs) + le16(b.bg)
            ),
            (
                InitiateBolusRequestMsg3HistoryLog.typeId,
                [0, 0] + le16(b.id) + le32(b.iobMilliunits) + le32(0) + le32(0)
            ),
            (InitiateBolusResponseHistoryLog.typeId, le16(b.id))
        ]
    }

    func iobSnapshotBody(_ b: Bolus) -> [UInt8] {
        let iob = Float(insulinOnBoardMilliunits) / 1000
        return le16(b.id) + [2, 1] + float(iob) + float(iob) + float(iob)
    }

    static func activatedBody(_ b: Bolus) -> [UInt8] {
        le16(b.id) + [1, 0] + float(Float(b.iobMilliunits) / 1000) + float(Float(b.requestedMilliunits) / 1000)
    }

    /// A delivery record: started (status 1) or, with `delivered`, ended (status 0).
    static func deliveryBody(_ b: Bolus, delivered: UInt32?) -> [UInt8] {
        le16(b.id) + [delivered == nil ? 1 : 0, 5, b.source, UInt8(b.id & 0xFF)] + le16(Int(b.requestedMilliunits))
            + le16(0) + le16(Int(b.correctionMilliunits)) + le16(0) + le16(Int(delivered ?? 0))
    }
}

/// The scripted pump's radio: performs the link's commands and reports what Bluetooth did.
@MainActor
public final class ScriptedTransport: LinkTransport {
    public var report: ((LinkInput) -> Void)?
    public let pump: ScriptedPump
    public let clock: ScriptClock
    public private(set) var commands: [TransportCommand] = []
    private var pendingConnect = false
    /// The pump's one link is this radio's. Another, a watch's, may have it instead.
    private var isLinked: Bool
    /// A delayed connect's start: it doesn't complete before then, pump in range or not.
    private var connectNotBefore: Double?
    private var startDelayTimer: (any LinkClockToken)?
    private var ended = false
    private var reassembly: [Characteristic: PacketReassembler] = [:]
    /// The signing key: the legacy code's bytes, or the key the connection's J-PAKE handshake derived.
    private var key: [UInt8] { sessionKey ?? Array(ScriptedPump.code.utf8) }
    /// The key signed replies carry: the signing key, or another when `repliesVerify` is off.
    private var replyKey: [UInt8] { pump.repliesVerify ? key : key.reversed() }
    private var sessionKey: [UInt8]?
    private var jpake: JpakeExchange?
    /// The J-PAKE request being answered ends in a drop instead of its reply (a Mobi's failed confirmation).
    private var dropsAfterThisRequest = false

    public init(pump: ScriptedPump) {
        self.pump = pump
        self.clock = pump.clock
        isLinked = pump.linked
        pump.transport = self
    }

    /// What CoreBluetooth reports right after the central is created.
    public func start(restoring: Bool = false) {
        if restoring {
            report?(
                .restored([
                    RestoredPeripheral(
                        peripheralID: ScriptedPump.peripheralID, isConnected: pump.linked, name: pump.name)
                ]))
        }
        report?(.power(pump.poweredOn ? .poweredOn : .poweredOff))
    }

    public func perform(_ command: TransportCommand) {
        guard !ended else { return }
        commands.append(command)
        switch command {
        case .scan:
            scanning = true
            advertise()
        case .stopScan:
            scanning = false
        case .connect(let id) where id == ScriptedPump.peripheralID:
            pendingConnect = true
            clearStartDelay()
            completeConnectIfPossible()
        case .delayedConnect(let id, let startDelay) where id == ScriptedPump.peripheralID:
            // The system holds the delay; this clock stands in for it.
            pendingConnect = true
            clearStartDelay()
            connectNotBefore = clock.now + Double(startDelay)
            startDelayTimer = clock.schedule(after: Double(startDelay)) { [weak self] in
                self?.completeConnectIfPossible()
            }
        case .cancelPendingConnect(let id) where id == ScriptedPump.peripheralID:
            pendingConnect = false
            clearStartDelay()
        case .cancelConnection:
            pendingConnect = false
            clearStartDelay()
            if isLinked {
                endLink()
                report?(.disconnected(peripheralID: ScriptedPump.peripheralID, nil))
            }
        case .discover(let id) where id == ScriptedPump.peripheralID:
            report?(.characteristicsDiscovered(Set(Characteristic.allCases)))
        case .subscribe(let c):
            report?(.subscription(c, isNotifying: true, failed: false))
        case .readDeviceInformation:
            report?(.deviceInformation(modelNumber: pump.deviceInformationModelNumber))
        case .write(let c, let packets):
            receive(c, packets)
        default:
            break
        }
    }

    /// The link is gone: the connection's J-PAKE session key and any handshake in progress go with it.
    private func endLink() {
        guard isLinked else { return }
        isLinked = false
        pump.linked = false
        sessionKey = nil
        jpake = nil
        // A Mobi never replays a notice after a drop, so no bit it raised outlives the link.
        if pump.isMobi { pump.heldNotices = [] }
    }

    private func clearStartDelay() {
        startDelayTimer?.cancel()
        startDelayTimer = nil
        connectNotBefore = nil
    }

    private func completeConnectIfPossible() {
        guard pendingConnect, pump.inRange, pump.poweredOn, !pump.linked else { return }
        if let start = connectNotBefore, clock.now < start { return }
        pendingConnect = false
        clearStartDelay()
        pump.linked = true
        isLinked = true
        pump.transport = self
        scanning = false
        report?(.connected(peripheralID: ScriptedPump.peripheralID, name: pump.name))
    }

    /// Whether the link has asked for a scan since the last connection; a pump advertises to it meanwhile.
    private var scanning = false

    /// One sighting of the pump, with its manufacturer data, while a scan runs.
    func advertise() {
        guard scanning, pump.inRange, pump.poweredOn, !pump.linked else { return }
        report?(
            .discovered(
                peripheralID: ScriptedPump.peripheralID, name: pump.name, rssi: -60,
                manufacturerData: pump.manufacturerData))
    }

    // MARK: Events a test injects

    public func pumpWalksAway() {
        pump.inRange = false
        drop(code: 6)
    }

    public func pumpComesBack() {
        pump.inRange = true
        completeConnectIfPossible()
    }

    public func bluetooth(on: Bool) {
        pump.poweredOn = on
        if !on {
            pendingConnect = false
            endLink()
            report?(.power(.poweredOff))
        } else {
            report?(.power(.poweredOn))
        }
    }

    public func drop(code: Int = 7) {
        guard !ended, isLinked else { return }
        endLink()
        report?(
            .disconnected(peripheralID: ScriptedPump.peripheralID, BluetoothError(domain: "CBErrorDomain", code: code)))
    }

    /// The app's process ended (a crash, or iOS killing it): this radio is gone. The pump's link to it
    /// drops, nothing more reaches the pump through it, and nothing more is reported, so a relaunch's new
    /// transport is the pump's only one.
    public func processEnded() {
        ended = true
        report = nil
        pendingConnect = false
        endLink()
    }

    /// Sends the qualifying-events bitmap, as the pump does when something changes. With
    /// `holdsNoticesUntilCleared`, a bit still set from an earlier notice sends nothing, and a notice
    /// carries every bit set.
    public func qualifyingEvents(_ events: QualifyingEvent) {
        guard pump.holdsNoticesUntilCleared else {
            return report?(.notified(.qualifyingEvents, le32(events.rawValue))) ?? ()
        }
        guard !pump.heldNotices.isSuperset(of: events) else { return }
        pump.heldNotices.formUnion(events)
        report?(.notified(.qualifyingEvents, le32(pump.heldNotices.rawValue)))
    }

    /// Sends a notice carrying exactly `events`, whatever the pump's notice settings say (bit 19).
    func sendNotice(_ events: QualifyingEvent) {
        guard pump.linked else { return }
        report?(.notified(.qualifyingEvents, le32(events.rawValue)))
    }

    /// Another app's reply on the same characteristic, signed with that app's key, as iOS delivers it to
    /// every subscribed app. Unsolicited: `txId` is whatever the other app used.
    public func otherAppReply(_ message: any ResponseMessage, txId: UInt8) {
        send(message, txId: txId, key: ScriptedPump.otherAppKey)
    }

    /// The other app's reply `otherAppReplies` sets for this request, if it goes on this side of the pump's.
    private func otherAppReply(before: Bool, to reply: any ResponseMessage, key: MessageKey, txId: UInt8) {
        switch pump.otherAppReplies[key] {
        case .before(let cargo) where before, .after(let cargo) where !before:
            otherAppReply(type(of: reply).init(cargo: cargo ?? reply.cargo), txId: txId)
        default:
            break
        }
    }

    // MARK: Requests

    private func receive(_ characteristic: Characteristic, _ packets: [[UInt8]]) {
        guard isLinked else { return report?(.writeFailed(characteristic, txId: packets.first?[1])) ?? () }
        guard characteristic != .qualifyingEvents else {
            // t:connect writes zero to clear; anything else isn't counted as a clear.
            let bytes = packets.joined()
            guard !bytes.isEmpty, bytes.allSatisfy({ $0 == 0 }) else { return }
            pump.noticeClears += 1
            pump.heldNotices = []
            return
        }
        var reassembler = reassembly[characteristic] ?? PacketReassembler()
        var frame: [UInt8]?
        for packet in packets { frame = reassembler.ingest(packet) ?? frame }
        reassembly[characteristic] = reassembler
        guard let frame, frame.count >= 5 else { return }
        let opCode = frame[0]
        let txId = frame[1]
        let length = Int(frame[2])
        guard frame.count >= 3 + length + 2 else { return }
        var cargo = Array(frame[3..<(3 + length)])
        var signedTime: UInt32?
        if characteristic == .control, cargo.count >= 24 {
            signedTime = readU32(cargo, cargo.count - 24)
            cargo.removeLast(24)
        }
        pump.arrivals.append(
            ScriptedPump.Arrival(
                characteristic: characteristic, opCode: opCode, txId: txId, cargo: cargo, signedTime: signedTime))
        guard !pump.silent else { return }
        let key = MessageKey(characteristic: characteristic, opCode: opCode)
        let answer: ScriptedPump.Answer
        if var queued = pump.nextAnswers[key], !queued.isEmpty {
            answer = queued.removeFirst()
            pump.nextAnswers[key] = queued
        } else if let fixed = pump.answers[key] {
            answer = fixed
        } else if pump.unsupportedReads.contains(key) {
            answer = .error(code: 0, drops: true)
        } else if pump.communicationsSuspended {
            answer = pump.answerWhileSuspended
        } else if pump.isMobi, pump.pairingStep != .readyForCode, characteristic == .authorization,
            opCode == Jpake1aRequest.props.opCode
        {
            answer = pump.pairingBeforeReady
        } else {
            answer = .normal
        }
        if case .notice(let events) = answer { qualifyingEvents(events) }
        if characteristic == .authorization, Self.jpakeOpCodes.contains(opCode) {
            return answerJpake(opCode, cargo, txId: txId, answer: answer)
        }
        switch answer {
        case .silent:
            return
        case .actedWithoutReply:
            _ = respond(characteristic, opCode, cargo)
        case .drop(let acted):
            if acted { _ = respond(characteristic, opCode, cargo) }
            drop()
        case .error(let code, let drops):
            sendError(characteristic, request: opCode, code: code, txId: txId)
            if drops { _ = clock.schedule(after: 0.09) { [weak self] in self?.drop() } }
        case .cargo(let captured):
            guard let reply = respond(characteristic, opCode, cargo) else { return }
            otherAppReply(before: true, to: reply, key: key, txId: txId)
            send(type(of: reply).init(cargo: captured), txId: txId)
            otherAppReply(before: false, to: reply, key: key, txId: txId)
        case .reply(let fake):
            send(fake, txId: txId)
        case .late(let seconds):
            guard let reply = respond(characteristic, opCode, cargo) else { return }
            otherAppReply(before: true, to: reply, key: key, txId: txId)
            _ = clock.schedule(after: seconds) { [weak self] in
                self?.send(reply, txId: txId)
                self?.otherAppReply(before: false, to: reply, key: key, txId: txId)
            }
        case .normal, .notice, .badCRC, .badSignature, .wrongTxId, .duplicate:
            // A request the pump doesn't know gets BAD_OPCODE, as a real pump's does.
            guard let reply = respond(characteristic, opCode, cargo) else {
                return sendError(characteristic, request: opCode, code: 6, txId: txId)
            }
            otherAppReply(before: true, to: reply, key: key, txId: txId)
            send(reply, txId: txId, fault: answer)
            otherAppReply(before: false, to: reply, key: key, txId: txId)
            if characteristic == .currentStatus, opCode == HistoryLogRequest.props.opCode {
                streamHistory(start: readU32(cargo, 0), count: Int(cargo[4]))
            }
        }
    }

    /// What the pump does with a request, and the reply it makes. Nil when it has no reply for it.
    private func respond(_ c: Characteristic, _ opCode: UInt8, _ cargo: [UInt8]) -> (any ResponseMessage)? {
        pump.settleBolus()
        pump.settleExtended()
        switch (c, opCode) {
        // A 6-digit pump doesn't answer the legacy pairing (unconfirmed: it may answer differently).
        case (.authorization, _) where pump.jpakeCode != nil:
            return nil
        case (.authorization, CentralChallengeRequest.props.opCode):
            return CentralChallengeResponse(
                cargo: [0, 0] + [UInt8](repeating: 7, count: 20) + [UInt8](repeating: 9, count: 8))
        case (.authorization, PumpChallengeRequest.props.opCode):
            return PumpChallengeResponse(cargo: [0, 0, pump.rejectsPairing ? 0 : 1])
        case (.currentStatus, ApiVersionRequest.props.opCode):
            return ApiVersionResponse(cargo: le16(pump.apiVersion.major) + le16(pump.apiVersion.minor))
        case (.currentStatus, PumpVersionRequest.props.opCode):
            var v = [UInt8](repeating: 0, count: 48)
            v.replaceSubrange(0..<4, with: le32(pump.softwareVersion))
            v.replaceSubrange(4..<8, with: le32(pump.softwareVersion))
            v.replaceSubrange(16..<20, with: le32(pump.serialNumber))
            v.replaceSubrange(20..<24, with: le32(pump.partNumber))
            v.replaceSubrange(44..<48, with: le32(pump.modelNumber ?? 0))
            return PumpVersionResponse(cargo: v)
        case (.currentStatus, CommonSoftwareInfoRequest.props.opCode) where pump.isMobi:
            // The processor type asked for (byte 0), then its version (bytes 1-17); the part and bootloader fields
            // are left zero.
            let mcu = cargo.first ?? 0
            var v = [UInt8](repeating: 0, count: PumpSoftwareInfoResponse.size)
            v[0] = mcu
            let version = Array((pump.processorSoftware[Int(mcu)] ?? "").utf8.prefix(17))
            v.replaceSubrange(1..<(1 + version.count), with: version)
            return CommonSoftwareInfoResponse(cargo: v)
        case (.currentStatus, TimeSinceResetRequest.props.opCode):
            return TimeSinceResetResponse(cargo: le32(pump.wallClock) + le32(pump.uptime))
        case (.currentStatus, ControlIQIOBRequest.props.opCode):
            var v = [UInt8](repeating: 0, count: 17)
            v.replaceSubrange(0..<4, with: le32(pump.insulinOnBoardMilliunits))
            v.replaceSubrange(4..<8, with: le32(pump.insulinTimeLeftSeconds))
            v.replaceSubrange(12..<16, with: le32(pump.insulinOnBoardMilliunits))
            v[16] = UInt8(pump.iobType)
            return ControlIQIOBResponse(cargo: v)
        case (.currentStatus, BolusCalcDataSnapshotRequest.props.opCode):
            var v = [UInt8](repeating: 0, count: 46)
            // The calculator's reading (bytes 1-2), its time by the pump clock (26) and since boot (30), and its
            // status (34): the current CGM reading, as the pump would have it.
            if let g = pump.glucose {
                v.replaceSubrange(1..<3, with: le16(g.mgdl))
                v.replaceSubrange(26..<30, with: le32(UInt32(max(0, Double(pump.wallClock) - g.ageSeconds))))
                v.replaceSubrange(30..<34, with: le32(UInt32(max(0, Double(pump.uptime) - g.ageSeconds))))
                v[34] = pump.egvStatus
            }
            v.replaceSubrange(3..<7, with: le32(pump.calculatorInsulinOnBoardMilliunits))
            v.replaceSubrange(7..<9, with: le16(pump.reservoirUnits))
            v.replaceSubrange(9..<11, with: le16(pump.targetMgdl))
            v.replaceSubrange(11..<13, with: le16(pump.correctionFactor))
            v[13] = pump.carbEntryEnabled ? 1 : 0
            v.replaceSubrange(14..<18, with: le32(pump.carbRatioMilli))
            v.replaceSubrange(18..<20, with: le16(pump.maxBolusMilliunits))
            v.replaceSubrange(20..<24, with: le32(pump.bolusedLastHourMilliunits))
            v[24] = pump.tooManyBolusesHourlyLimit ? 1 : 0
            v[25] = pump.tooManyBolusesIOB ? 1 : 0
            v[37] = pump.glucoseAutoFillAllowed ? 1 : 0
            return BolusCalcDataSnapshotResponse(cargo: v)
        case (.currentStatus, InsulinStatusRequest.props.opCode):
            return InsulinStatusResponse(
                cargo: le16(pump.reservoirUnits) + [pump.cartridgeFillStatus, UInt8(pump.insulinLowThreshold)])
        case (.currentStatus, CurrentBatteryV2Request.props.opCode):
            var v = [UInt8](repeating: 0, count: 11)
            v[0] = UInt8(pump.batteryPercent)
            v[1] = UInt8(pump.batteryPercent)
            v[2] = pump.charging ? 1 : 0
            return CurrentBatteryV2Response(cargo: v)
        case (.currentStatus, CurrentEGVGuiDataRequest.props.opCode):
            guard let g = pump.glucose else { return CurrentEGVGuiDataResponse(cargo: [UInt8](repeating: 0, count: 8)) }
            let at = UInt32(max(0, Double(pump.wallClock) - g.ageSeconds))
            return CurrentEGVGuiDataResponse(cargo: le32(at) + le16(g.mgdl) + [pump.egvStatus, 0])
        case (.currentStatus, HomeScreenMirrorRequest.props.opCode):
            var v = [UInt8](repeating: 0, count: 9)
            v[0] = UInt8(pump.trendIcon)
            v[1] = UInt8(pump.cgmAlertIcon)
            v[2] = UInt8(pump.statusIcon0)
            v[3] = UInt8(pump.statusIcon1)
            v[4] = UInt8(pump.bolusIcon)
            v[5] = UInt8(pump.basalIcon)
            v[7] = pump.insulinPlusIcon ? 1 : 0
            return HomeScreenMirrorResponse(cargo: v)
        case (.currentStatus, CurrentBasalStatusRequest.props.opCode):
            let bits: UInt8 =
                (pump.suspended ? 1 : 0) | (pump.tempRatePercent != nil ? 2 : 0) | (pump.algorithmAdjusting ? 4 : 0)
            let current = pump.suspended ? 0 : pump.basalMilliunitsPerHour
            return CurrentBasalStatusResponse(cargo: le32(pump.basalMilliunitsPerHour) + le32(current) + [bits])
        case (.currentStatus, TempRateStatusRequest.props.opCode):
            // jwoglom's layout: active, the temp rate's id, its percent at 3, its start by the pump clock, the
            // time since reset and its duration.
            let percent = pump.tempRatePercent
            let start = percent == nil ? 0 : pump.wallClock &- 60
            return TempRateStatusResponse(
                cargo: [percent == nil ? 0 : 1] + le16(percent == nil ? 0 : 7) + [UInt8(percent ?? 0)] + le32(start)
                    + le32(percent == nil ? 0 : pump.uptime &- 60)
                    + le32(percent == nil ? 0 : pump.tempRateDurationSeconds))
        case (.currentStatus, CGMStatusCRequest.props.opCode):
            // Form B's bytes, its grace period too, then the warm-up's length (none here) and time left.
            var v = [pump.cgmSessionState] + le32(pump.cgmLastCalibrationAt) + le32(pump.cgmSensorStartedAt)
            v += [UInt8(truncatingIfNeeded: pump.cgmTransmitterBattery)] + le32(pump.cgmSessionSeconds)
            v += le32(pump.graceSecondsLeft ?? pump.cgmSessionSecondsLeft)
            v += [UInt8(truncatingIfNeeded: pump.cgmSensorType), pump.graceSecondsLeft == nil ? 0 : 1]
            return CGMStatusCResponse(cargo: v + le16(0) + le16(pump.cgmWarmUpSecondsLeft))
        case (.currentStatus, PumpFeaturesV2Request.props.opCode):
            // The secondary set (index 6) carries the warm-up bit, the Dexcom set (index 4) the sensors and the
            // control set (index 2) the test request's bit; any other set answers with no bits.
            let index = cargo.first ?? 2
            let bits: UInt32 =
                switch index {
                case 6: pump.dynamicCGMWarmUp ? 0x200 : 0
                case 4: pump.dexcomFeatures
                case 2: pump.controlFeatures
                default: 0
                }
            return PumpFeaturesV2Response(cargo: [0, index] + le32(bits))
        case (.currentStatus, GlobalMaxBolusSettingsRequest.props.opCode):
            return GlobalMaxBolusSettingsResponse(cargo: le16(pump.maxBolusSettingMilliunits) + le16(25_000))
        case (.currentStatus, PumpStatusRequest.props.opCode) where pump.isMobi:
            // Tandem's Mobi app's bits: delivering therapy (0), bolus allowed (3), delivering basal (5) and a bolus
            // (6), cartridge installed (14), ready for therapy (15). Which a Mobi sets when isn't on record beyond
            // the captures with 14 and 15 set.
            let delivering = !pump.suspended
            var bits: UInt32 = 0
            if delivering { bits |= 1 | (1 << 5) }
            if pump.activeBolus != nil { bits |= 1 << 6 }
            if pump.cartridgeLoaded && delivering && pump.activeBolus == nil { bits |= 1 << 3 }
            if pump.cartridgeChangeCompleted { bits |= 1 << 4 }
            if pump.cartridgeLoaded { bits |= 1 << 14 }
            // Ready for therapy: a cartridge in and its tubing filled, delivering or stopped by the user (taken to
            // mean what Tandem's Mobi app reads it as when it refuses a resume).
            if pump.cartridgeLoaded && pump.tubingFilled { bits |= 1 << 15 }
            return PumpStatusResponse(cargo: le32(bits))
        case (.currentStatus, PumpGlobalsRequest.props.opCode) where pump.isMobi:
            // Byte 6 (the quick bolus status) isn't scripted; bytes 7 to 13 are the seven sounds.
            var v = [UInt8](repeating: 0, count: 14)
            v[0] = pump.quickBolusEnabled ? 1 : 0
            v.replaceSubrange(1...2, with: le16(pump.quickBolusUnitsStep))
            v.replaceSubrange(3...4, with: le16(pump.quickBolusCarbsStep))
            v[5] = pump.quickBolusType
            let s = pump.sounds
            let sounds = [s.button, s.quickBolus, s.bolus, s.reminders, s.alerts, s.alarms, s.fillTubing]
            v.replaceSubrange(7...13, with: sounds.map { UInt8(truncatingIfNeeded: $0) })
            return PumpGlobalsResponse(cargo: v)
        case (.currentStatus, SnoozeSettingsRequest.props.opCode) where pump.isMobi:
            // Op 116 on a Mobi is its snooze settings: on, then minutes. Not on record from a Mobi.
            return SnoozeSettingsResponse(cargo: [pump.snooze.enabled ? 1 : 0, UInt8(pump.snooze.minutes)])
        case (.currentStatus, HighestAamRequest.props.opCode):
            return HighestAamResponse(
                cargo: le32(pump.highestAam.id) + le32(pump.highestAam.fault) + [pump.highestAamKind, 0, 0])
        case (.currentStatus, ActiveAamBitsRequest.props.opCode) where pump.isMobi:
            // Only the malfunction kind is scripted: unacknowledged, then active, then the kind asked about.
            guard cargo.first == ActiveAamBitsRequest.AAMType.malfunction.rawValue else { return nil }
            return ActiveAamBitsResponse(
                cargo: le64(pump.unacknowledgedMalfunctions) + le64(pump.malfunctionBitmap) + [cargo[0]])
        case (.currentStatus, TempRateRequest.props.opCode):
            let percent = pump.tempRatePercent
            return TempRateResponse(
                cargo: [percent == nil ? 0 : 1, UInt8(percent ?? 0)] + le32(percent == nil ? 0 : pump.wallClock)
                    + le32(percent == nil ? 0 : 30 * 60))
        case (.currentStatus, BasalLimitSettingsRequest.props.opCode):
            return BasalLimitSettingsResponse(cargo: le32(pump.basalLimitMilliunits) + le32(3000))
        case (.currentStatus, ControlIQInfoV2Request.props.opCode):
            var v = [UInt8](repeating: 0, count: 19)
            v[0] = pump.controlIQEnabled ? 1 : 0
            v.replaceSubrange(1...2, with: le16(pump.controlIQWeight))
            v[3] = pump.controlIQWeight == 0 ? 0 : pump.controlIQWeightUnit
            v[4] = UInt8(truncatingIfNeeded: pump.controlIQTotalDailyInsulin)
            v[5] = UInt8(truncatingIfNeeded: pump.controlIQUserMode)
            return ControlIQInfoV2Response(cargo: v)
        case (.currentStatus, CGMHardwareInfoRequest.props.opCode):
            var v = Array(pump.cgmHardwareInfo.utf8.prefix(16))
            v += [UInt8](repeating: 0, count: 17 - v.count)
            // Byte 16 is the CGM alerts' sound on a Mobi.
            if pump.isMobi { v[16] = UInt8(truncatingIfNeeded: pump.cgmSound) }
            return CGMHardwareInfoResponse(cargo: v)
        case (.currentStatus, GetG6TransmitterHardwareInfoRequest.props.opCode) where pump.isMobi:
            // Six 16-byte strings; only the pairing code (the fifth) is filled.
            var v = [UInt8](repeating: 0, count: 96)
            let code = Array((pump.storedG7PairingCode ?? "").utf8.prefix(16))
            v.replaceSubrange(64..<(64 + code.count), with: code)
            return GetG6TransmitterHardwareInfoResponse(cargo: v)
        case (.currentStatus, CGMStatusRequest.props.opCode):
            return CGMStatusResponse(
                cargo: [pump.cgmSessionState] + le32(pump.cgmLastCalibrationAt) + le32(pump.cgmSensorStartedAt) + [0])
        case (.currentStatus, LoadStatusRequest.props.opCode):
            if let fill = pump.fillTubingStatus {
                return LoadStatusResponse(cargo: [1, UInt8(LoadStatusResponse.primeTubingLoadState), fill])
            }
            return LoadStatusResponse(cargo: [0, pump.cartridgeLoaded ? 6 : 0, 0])
        case (.currentStatus, AlertStatusRequest.props.opCode):
            return AlertStatusResponse(cargo: le64(pump.alertBitmap))
        case (.currentStatus, AlarmStatusRequest.props.opCode):
            return AlarmStatusResponse(cargo: le64(pump.alarmBitmap))
        case (.currentStatus, CgmStatusV2Request.props.opCode):
            // CGM status B: form A's bytes, the session's length and time left, the sensor type, and a grace
            // period with its time left when one is set.
            var v = [pump.cgmSessionState] + le32(pump.cgmLastCalibrationAt) + le32(pump.cgmSensorStartedAt)
            v += [UInt8(truncatingIfNeeded: pump.cgmTransmitterBattery)] + le32(pump.cgmSessionSeconds)
            v += le32(pump.graceSecondsLeft ?? pump.cgmSessionSecondsLeft)
            v += [UInt8(truncatingIfNeeded: pump.cgmSensorType), pump.graceSecondsLeft == nil ? 0 : 1]
            return CgmStatusV2Response(cargo: v)
        case (.currentStatus, PumpSettingsRequest.props.opCode):
            return PumpSettingsResponse(
                cargo: [UInt8(truncatingIfNeeded: pump.lowInsulinAlertUnits), 3, pump.autoOffEnabled ? 1 : 0]
                    + le16(pump.autoOffHours) + [0, 0, 0, 0])
        case (.currentStatus, RemindersRequest.props.opCode):
            // Each reminder: frequency, start, end, days, on, and a validity byte.
            var v: [UInt8] = []
            for r in pump.reminders.prefix(9) {
                v += le32(r.frequency) + le16(r.start) + le16(r.end)
                v += [UInt8(truncatingIfNeeded: r.days), r.enabled ? 1 : 0, 0]
            }
            v += le16(pump.lowGlucoseReminderMgdl) + le16(pump.highGlucoseReminderMgdl)
            v += [UInt8(truncatingIfNeeded: pump.siteChangeDays), 0]
            return RemindersResponse(cargo: v)
        case (.currentStatus, CGMGlucoseAlertSettingsRequest.props.opCode):
            // High, then low: the level, on, the repeat, and a default-flags byte.
            let high = pump.cgmHighAlert
            let low = pump.cgmLowAlert
            var v: [UInt8] = le16(high.mgdl) + [high.enabled ? 1 : 0] + le16(high.repeatMinutes) + [0]
            v += le16(low.mgdl) + [low.enabled ? 1 : 0] + le16(low.repeatMinutes) + [0]
            return CGMGlucoseAlertSettingsResponse(cargo: v)
        case (.currentStatus, CGMRateAlertSettingsRequest.props.opCode):
            let rise = pump.cgmRiseAlert
            let fall = pump.cgmFallAlert
            let v: [UInt8] = [
                UInt8(truncatingIfNeeded: rise.rate), rise.enabled ? 1 : 0, 0, UInt8(truncatingIfNeeded: fall.rate),
                fall.enabled ? 1 : 0, 0
            ]
            return CGMRateAlertSettingsResponse(cargo: v)
        case (.currentStatus, CGMOORAlertSettingsRequest.props.opCode):
            let alert = pump.cgmOutOfRangeAlert
            return CGMOORAlertSettingsResponse(
                cargo: [UInt8(truncatingIfNeeded: alert.minutes), alert.enabled ? 1 : 0, 0])
        case (.currentStatus, ControlIQSleepScheduleRequest.props.opCode):
            return ControlIQSleepScheduleResponse(
                cargo: pump.sleepSchedules.prefix(4).flatMap {
                    [$0.enabled ? 1 : 0, UInt8(truncatingIfNeeded: $0.days)] + le16($0.start) + le16($0.end)
                })
        case (.currentStatus, CGMAlertStatusRequest.props.opCode):
            return CGMAlertStatusResponse(cargo: le64(pump.cgmAlertBitmap))
        case (.currentStatus, ReminderStatusRequest.props.opCode):
            return ReminderStatusResponse(cargo: le64(pump.reminderBitmap))
        case (.currentStatus, MalfunctionStatusRequest.props.opCode):
            return MalfunctionBitmaskStatusResponse(cargo: le64(pump.malfunctionBitmap))
        case (.currentStatus, CurrentBolusStatusRequest.props.opCode):
            // The capture of bolus 3's layout: status 2 while pending, then 1, the request's time and then the
            // delivery start's at 5, the request at 9, source 8 and the type bits at 13 and 14.
            var v = [UInt8](repeating: 0, count: 15)
            if let b = pump.activeBolus {
                let pending = clock.now < b.deliversFrom
                v[0] = pending ? 2 : 1
                v.replaceSubrange(1..<3, with: le16(b.id))
                v.replaceSubrange(
                    5..<9, with: le32(pump.wallClockAtStart &+ UInt32(pending ? b.startedAt : b.deliversFrom)))
                v.replaceSubrange(9..<13, with: le32(b.requestedMilliunits))
                v[13] = b.source
                v[14] = UInt8(b.typeBitmask & 0xFF)
            }
            return CurrentBolusStatusResponse(cargo: v)
        case (.currentStatus, LastBolusStatusV2Request.props.opCode):
            // The capture of bolus 3's layout: the time it ended at 5, the completion status at 13, the
            // source and type bits at 14 and 15.
            var v = [UInt8](repeating: 0, count: 24)
            if let b = pump.completed.last, let ended = b.ended {
                v[0] = 1
                v.replaceSubrange(1..<3, with: le16(b.id))
                v.replaceSubrange(5..<9, with: le32(pump.wallClockAtStart &+ UInt32(ended.at)))
                v.replaceSubrange(9..<13, with: le32(pump.deliveredMilliunits(b)))
                v[13] = UInt8(ended.completionStatus & 0xFF)
                v[14] = b.source
                v[15] = UInt8(b.typeBitmask & 0xFF)
                v.replaceSubrange(20..<24, with: le32(b.requestedMilliunits))
            }
            return LastBolusStatusV2Response(cargo: v)
        case (.currentStatus, LastBolusStatusV3Request.props.opCode):
            // The standard bolus's half of form C: finished (4) once the last bolus ended, else no record (0).
            var v = [UInt8](repeating: 0, count: 53)
            if let b = pump.completed.last, let ended = b.ended {
                v[0] = 1
                v[1] = 4
                v.replaceSubrange(2..<4, with: le16(b.id))
                v.replaceSubrange(6..<10, with: le32(pump.wallClockAtStart &+ UInt32(ended.at)))
                v.replaceSubrange(10..<14, with: le32(pump.deliveredMilliunits(b)))
                // End reason: completed (3), an alarm (1) or a malfunction (2), else stopped by the user (0).
                v[14] =
                    switch ended.completionStatus {
                    case ScriptedPump.CompletionStatus.delivered: 3
                    case ScriptedPump.CompletionStatus.alarm: 1
                    case ScriptedPump.CompletionStatus.malfunction: 2
                    default: 0
                    }
                v[15] = b.source
                v.replaceSubrange(17..<21, with: le32(b.requestedMilliunits))
                if pump.isMobi {
                    // The rest of the layout captured from a Mobi: the bolus's type bits, its end in seconds
                    // since the pump's reset, and an extended half with no bolus (its reset time all ones).
                    v[16] = UInt8(b.typeBitmask & 0xFF)
                    v.replaceSubrange(21..<25, with: le32(pump.uptimeAtStart &+ UInt32(ended.at)))
                    v.replaceSubrange(45..<49, with: le32(.max))
                }
            }
            if pump.isMobi, let x = pump.completedExtended.last, let ended = x.ended {
                // The extended half, laid out as the standard one (pumpX2's field order), finished (4): not on
                // record from a Mobi.
                v[0] |= 4
                v[25] = 4
                v.replaceSubrange(26..<28, with: le16(x.id))
                v.replaceSubrange(30..<34, with: le32(pump.wallClockAtStart &+ UInt32(ended.at)))
                v.replaceSubrange(34..<38, with: le32(pump.deliveredMilliunits(x)))
                v[38] = ended.completionStatus == ScriptedPump.CompletionStatus.delivered ? 3 : 0
                v[39] = 8
                v[40] = 4
                v.replaceSubrange(41..<45, with: le32(x.requestedMilliunits))
                v.replaceSubrange(45..<49, with: le32(pump.uptimeAtStart &+ UInt32(ended.at)))
                v.replaceSubrange(49..<53, with: le32(x.durationSeconds))
            }
            return LastBolusStatusV3Response(cargo: v)
        case (.currentStatus, ExtendedBolusStatusRequest.props.opCode):
            // pumpX2's layout: status, the bolus ID, its time, the later part and its duration, the source.
            var v = [UInt8](repeating: 0, count: 18)
            if let x = pump.activeExtended {
                v[0] = 1
                v.replaceSubrange(1..<3, with: le16(x.id))
                v.replaceSubrange(5..<9, with: le32(pump.wallClockAtStart &+ UInt32(x.acceptedAt)))
                v.replaceSubrange(9..<13, with: le32(x.requestedMilliunits))
                v.replaceSubrange(13..<17, with: le32(x.durationSeconds))
                v[17] = 8
            }
            return ExtendedBolusStatusResponse(cargo: v)
        case (.currentStatus, HistoryLogStatusRequest.props.opCode):
            let count = UInt32(pump.historyRecords.count)
            return HistoryLogStatusResponse(
                cargo: le32(count) + le32(pump.firstHeldSequence ?? 0) + le32(pump.lastSequence ?? 0))
        case (.currentStatus, HistoryLogRequest.props.opCode):
            return HistoryLogResponse(cargo: [0, 1])

        case (.control, BolusPermissionRequest.props.opCode):
            // A Mobi refuses a second permission while a bolus starts (status 1), as a third-party driver
            // found when its pump's refusal was the only thing that stopped two boluses a second apart.
            let starting =
                pump.isMobi
                && pump.grantedPermissionAt.map { at in
                    pump.heldPermissionRefusesFor.map { clock.now - at < $0 } ?? true
                } == true
            guard pump.cartridgeLoaded, pump.activeBolus == nil, !starting else {
                return BolusPermissionResponse(cargo: [1, 0, 0, 0, 0, 1])
            }
            let id = pump.nextBolusId
            pump.nextBolusId += 1
            pump.grantedPermission = id
            return BolusPermissionResponse(cargo: [0] + le16(id) + [0, 0, 0])
        case (.control, BolusPermissionReleaseRequest.props.opCode):
            let id = readU16(cargo, 0)
            guard pump.grantedPermission == id else { return BolusPermissionReleaseResponse(cargo: [1]) }
            pump.grantedPermission = nil
            pump.released.append(id)
            return BolusPermissionReleaseResponse(cargo: [0])
        case (.control, UserInteractionRequest.props.opCode):
            return UserInteractionResponse(cargo: [0])
        case (.control, RemoteBgEntryRequest.props.opCode):
            pump.bgEntries.append(Array(cargo.prefix(RemoteBgEntryRequest.props.size)))
            guard cargo.count >= 3, cargo[2] != 0 else { return RemoteBgEntryResponse(cargo: [0]) }
            guard pump.calibrationStatus == 0 else { return RemoteBgEntryResponse(cargo: [pump.calibrationStatus]) }
            pump.calibrations.append(readU16(cargo, 0))
            pump.cgmLastCalibrationAt = pump.wallClock
            return RemoteBgEntryResponse(cargo: [0])
        case (.control, RemoteCarbEntryRequest.props.opCode):
            return RemoteCarbEntryResponse(cargo: [0])
        case (.control, InitiateBolusRequest.props.opCode):
            let total = readU32(cargo, 0)
            let id = readU16(cargo, 4)
            let extended = readU32(cargo, 25)
            guard pump.grantedPermission == id, pump.activeBolus == nil, extended == 0 || pump.activeExtended == nil
            else {
                return InitiateBolusResponse(cargo: [1] + le16(id) + [0, 0, 1])
            }
            pump.grantedPermission = nil
            if total > 0 {
                pump.acceptBolus(
                    ScriptedPump.Bolus(
                        id: id, requestedMilliunits: total, startedAt: clock.now,
                        deliversFrom: clock.now + pump.pendingSeconds, source: 8, carbs: readU16(cargo, 17),
                        bg: readU16(cargo, 19), typeBitmask: Int(cargo[8]), foodMilliunits: readU32(cargo, 9),
                        correctionMilliunits: readU32(cargo, 13), iobMilliunits: readU32(cargo, 21)))
            }
            if extended > 0 {
                pump.acceptExtended(id: id, milliunits: extended, seconds: readU32(cargo, 29), nowMilliunits: total)
            }
            return InitiateBolusResponse(cargo: [0] + le16(id) + [0, 0, 0])
        case (.control, CancelBolusRequest.props.opCode):
            let id = readU16(cargo, 0)
            if var x = pump.activeExtended, x.id == id {
                x.stop = ScriptedPump.Stop(at: clock.now, completionStatus: ScriptedPump.CompletionStatus.cancelled)
                pump.activeExtended = x
                if var b = pump.activeBolus, b.id == id {
                    b.stop = x.stop
                    pump.activeBolus = b
                    pump.settleBolus()
                }
                pump.settleExtended()
                return CancelBolusResponse(cargo: [0] + le16(id) + [0, 0])
            }
            guard var b = pump.activeBolus, b.id == id else {
                return CancelBolusResponse(cargo: [1] + le16(id) + [2, 0])
            }
            if pump.isMobi, clock.now < b.deliversFrom {
                // A Mobi takes a cancel while it still answers `requesting` and then keeps nothing of that
                // bolus: no completed record, and LastBolusStatus goes on naming the bolus before it. The
                // request records it wrote on accepting the bolus stay; whether a Mobi keeps them isn't on
                // record.
                pump.activeBolus = nil
                pump.cancelledWhileRequesting.append(b)
                pump.notice(.bolusChange)
                return CancelBolusResponse(cargo: [0] + le16(id) + [0, 0])
            }
            b.stop = ScriptedPump.Stop(
                at: clock.now, completionStatus: ScriptedPump.CompletionStatus.cancelled)
            pump.activeBolus = b
            pump.settleBolus()
            return CancelBolusResponse(cargo: [0] + le16(id) + [0, 0])
        case (.control, FindMyPumpRequest.props.opCode) where pump.isMobi:
            if pump.playSoundStatus == 0 {
                pump.soundsPlayed += 1
                pump.soundsWhenPlayed.append((pump.sounds.alarms, pump.sounds.alerts, pump.cgmSound))
            }
            return FindMyPumpResponse(cargo: [pump.playSoundStatus])
        case (.control, ChangeTimeDateRequest.props.opCode) where pump.isMobi:
            let status = pump.changeTimeDateStatus
            guard status == 0, cargo.count >= 4 else { return ChangeTimeDateResponse(cargo: [status]) }
            let before = pump.wallClock
            let to = readU32(cargo, 0)
            pump.clockSetTo.append(to)
            pump.wallClockAtStart = to &- UInt32(clock.now)
            pump.appendHistory(typeId: 13, body: le32(before) + le32(to) + le32(0) + [0, 0, 0, 0])
            pump.notice(.timeChange)
            return ChangeTimeDateResponse(cargo: [0])
        case (.control, SetG6TransmitterIdRequest.props.opCode) where pump.isMobi:
            if pump.cgmWriteStatus == 0 {
                pump.cgmHardwareInfo = String(decoding: cargo.prefix(6), as: UTF8.self)
                pump.cgmSensorType = 1
            }
            return SetG6TransmitterIdResponse(cargo: [pump.cgmWriteStatus])
        case (.control, StartDexcomG6SensorSessionRequest.props.opCode) where pump.isMobi:
            if pump.cgmWriteStatus == 0 {
                pump.g6SensorCodes.append(Int(cargo[0]) | Int(cargo[1]) << 8)
                pump.cgmSessionState = 1
                pump.notice(.cgmChange)
            }
            return StartDexcomG6SensorSessionResponse(cargo: [pump.cgmWriteStatus])
        case (.control, StopDexcomCGMSensorSessionRequest.props.opCode) where pump.isMobi:
            if pump.cgmWriteStatus == 0 {
                pump.cgmSessionState = 0
                pump.notice(.cgmChange)
            }
            return StopDexcomCGMSensorSessionResponse(cargo: [pump.cgmWriteStatus])
        case (.control, SetDexcomG7PairingCodeRequest.props.opCode) where pump.isMobi:
            if pump.cgmWriteStatus == 0, pump.g7PairingStatus == 0 {
                let code = Int(cargo[0]) | Int(cargo[1]) << 8
                pump.g7PairingCodes.append(code)
                let digits = String(code)
                pump.storedG7PairingCode = String(repeating: "0", count: max(0, 4 - digits.count)) + digits
                pump.cgmSensorType = 3
                pump.cgmSessionState = 1
                pump.notice(.cgmChange)
            }
            return SetDexcomG7PairingCodeResponse(cargo: [pump.cgmWriteStatus, pump.g7PairingStatus])
        case (.control, SetSensorTypeRequest.props.opCode) where pump.isMobi:
            if pump.sensorTypeEmptyReply { return SetSensorTypeResponse(cargo: []) }
            // A session starting or running is refused as Tandem's Mobi app numbers it, unless another answer is
            // scripted.
            var acknowledgement = pump.sensorTypeAcknowledgement
            if acknowledgement == 0, [1, 2].contains(pump.cgmSessionState) { acknowledgement = 1 }
            if pump.cgmWriteStatus == 0, acknowledgement == 0, let type = cargo.first {
                pump.sensorTypesSet.append(Int(type))
                pump.cgmSensorType = Int(type)
                pump.notice(.cgmChange)
            }
            return SetSensorTypeResponse(cargo: [pump.cgmWriteStatus, acknowledgement])
        case (.control, SuspendPumpingRequest.props.opCode) where pump.isMobi:
            if pump.therapyWriteStatus == 0 {
                pump.suspended = true
                pump.stopDeliveries()
            }
            return SuspendPumpingResponse(cargo: [pump.therapyWriteStatus])
        case (.control, ResumePumpingRequest.props.opCode) where pump.isMobi:
            if pump.therapyWriteStatus == 0 { pump.suspended = false }
            return ResumePumpingResponse(cargo: [pump.therapyWriteStatus])
        case (.control, EnterChangeCartridgeModeRequest.props.opCode) where pump.isMobi:
            guard pump.therapyWriteStatus == 0 else { return EnterChangeCartridgeModeResponse(cargo: [1]) }
            pump.fillTubingStatus = nil
            pump.cartridgeChangeCompleted = false
            pump.cartridgeLoaded = false
            pump.tubingFilled = false
            laterStream(EnterChangeCartridgeModeStateStreamResponse(cargo: [2]))
            return EnterChangeCartridgeModeResponse(cargo: [0])
        case (.control, ExitChangeCartridgeModeRequest.props.opCode) where pump.isMobi:
            guard pump.therapyWriteStatus == 0 else { return ExitChangeCartridgeModeResponse(cargo: [1]) }
            pump.cartridgeLoaded = true
            pump.cartridgeChangeCompleted = true
            laterStream(DetectingCartridgeStateStreamResponse(cargo: [50, 0]))
            laterStream(DetectingCartridgeStateStreamResponse(cargo: [100, 0]), after: 2)
            return ExitChangeCartridgeModeResponse(cargo: [0])
        case (.control, EnterFillTubingModeRequest.props.opCode) where pump.isMobi:
            if pump.therapyWriteStatus == 0 { pump.fillTubingStatus = 2 }
            return EnterFillTubingModeResponse(cargo: [pump.therapyWriteStatus])
        case (.control, ExitFillTubingModeRequest.props.opCode) where pump.isMobi:
            if pump.therapyWriteStatus == 0 {
                pump.tubingFilled = true
                pump.fillTubingStatus = nil
            }
            return ExitFillTubingModeResponse(cargo: [pump.therapyWriteStatus])
        case (.control, PrimeTubingSuspendRequest.props.opCode) where pump.isMobi:
            if pump.primeTubingSuspendStatus == 0, pump.fillTubingStatus != nil {
                pump.fillTubingStatus = UInt8(LoadStatusResponse.primeTubingSuspendedStatus)
            }
            return PrimeTubingSuspendResponse(cargo: [pump.primeTubingSuspendStatus, 0, 0])
        case (.control, FillCannulaRequest.props.opCode) where pump.isMobi:
            guard pump.therapyWriteStatus == 0 else { return FillCannulaResponse(cargo: [1]) }
            pump.cannulaFills.append(Int(cargo[0]) | Int(cargo[1]) << 8)
            laterStream(FillCannulaStateStreamResponse(cargo: [2]))
            return FillCannulaResponse(cargo: [0])
        case (.control, SetTempRateRequest.props.opCode) where pump.isMobi:
            let taken = pump.tempRateWriteStatus == 0 && pump.tempRateResult == 0 && cargo.count >= 6
            if taken {
                let minutes = Int(readU32(cargo, 0) / 60_000)
                let percent = Int(cargo[4]) | Int(cargo[5]) << 8
                pump.tempRatesSet.append((minutes, percent))
                pump.tempRatePercent = percent
                pump.tempRateDurationSeconds = UInt32(minutes * 60)
                pump.notice(.basalChange)
            }
            let result: [UInt8] = pump.tempRateReplyShort ? [] : [pump.tempRateResult]
            return SetTempRateResponse(cargo: [pump.tempRateWriteStatus] + le16(7) + result)
        case (.control, StopTempRateRequest.props.opCode) where pump.isMobi:
            if pump.tempRateWriteStatus == 0, pump.tempRatePercent != nil {
                pump.tempRatePercent = nil
                pump.tempRatesStopped += 1
                pump.notice(.basalChange)
            }
            return StopTempRateResponse(cargo: [pump.tempRateWriteStatus] + le16(7))
        case (.control, SetModesRequest.props.opCode) where pump.isMobi:
            let status = pump.setModesStatus
            guard status == 0, let command = cargo.first else { return SetModesResponse(cargo: [status]) }
            pump.modesSet.append(Int(command))
            switch command {
            case 1: pump.controlIQUserMode = 1
            case 3: pump.controlIQUserMode = 2
            case 2 where pump.controlIQUserMode == 1, 4 where pump.controlIQUserMode == 2: pump.controlIQUserMode = 0
            default: break
            }
            return SetModesResponse(cargo: [0])
        case (.control, SetSleepScheduleRequest.props.opCode) where pump.isMobi:
            let status = pump.sleepScheduleWriteStatus
            guard status == 0, cargo.count >= 8, Int(cargo[0]) < pump.sleepSchedules.count else {
                return SetSleepScheduleResponse(cargo: [status])
            }
            let slot = Int(cargo[0])
            pump.sleepSchedules[slot] = (
                cargo[1] != 0, Int(cargo[2]), Int(cargo[3]) | Int(cargo[4]) << 8, Int(cargo[5]) | Int(cargo[6]) << 8
            )
            pump.sleepSchedulesSet.append((slot, Int(cargo[7])))
            pump.notice(.controlIQSleep)
            return SetSleepScheduleResponse(cargo: [0])
        case (.control, CreateIDPRequest.props.opCode) where pump.isMobi:
            if pump.takesProfileWrite, cargo.count >= 35, pump.profiles.count < 6 {
                pump.createProfile(cargo)
                pump.profileWritesTaken.append(CreateIDPRequest.props.opCode)
                pump.notice(.profileChange)
            }
            return CreateIDPResponse(cargo: pump.profileWriteReply)
        case (.control, DeleteIDPRequest.props.opCode) where pump.isMobi:
            let slot = cargo.count >= 2 ? Int(cargo[1]) : 0
            if pump.takesProfileWrite, slot > 0, slot < pump.profiles.count, pump.profiles[slot].id == Int(cargo[0]) {
                pump.profiles.remove(at: slot)
                pump.profileWritesTaken.append(DeleteIDPRequest.props.opCode)
                pump.notice(.profileChange)
            }
            return DeleteIDPResponse(cargo: pump.profileWriteReply)
        case (.control, RenameIDPRequest.props.opCode) where pump.isMobi:
            let slot = cargo.count >= 19 ? Int(cargo[1]) : 0xFF
            if pump.takesProfileWrite, slot < pump.profiles.count, pump.profiles[slot].id == Int(cargo[0]) {
                pump.profiles[slot].name = String(decoding: cargo[2..<18].prefix(while: { $0 != 0 }), as: UTF8.self)
                pump.profileWritesTaken.append(RenameIDPRequest.props.opCode)
                pump.notice(.profileChange)
            }
            return RenameIDPResponse(cargo: pump.profileWriteReply)
        case (.control, SetActiveIDPRequest.props.opCode) where pump.isMobi:
            let slot = cargo.count >= 2 ? Int(cargo[1]) : 0xFF
            if pump.profileWriteStatus == 0, slot < pump.profiles.count, pump.profiles[slot].id == Int(cargo[0]) {
                // The chosen profile takes slot 0 and the others keep their order: how a Mobi orders them isn't
                // on record.
                pump.profiles.insert(pump.profiles.remove(at: slot), at: 0)
                pump.profileWritesTaken.append(SetActiveIDPRequest.props.opCode)
                pump.notice([.profileChange, .activeProfileSegmentChange])
            }
            return SetActiveIDPResponse(cargo: [pump.profileWriteStatus])
        case (.control, SetIDPSegmentRequest.props.opCode) where pump.isMobi:
            if pump.takesProfileWrite, cargo.count >= 17, pump.editSegment(cargo) {
                pump.profileWritesTaken.append(SetIDPSegmentRequest.props.opCode)
                pump.notice(.profileChange)
            }
            return SetIDPSegmentResponse(cargo: pump.profileWriteReply)
        case (.control, SetIDPSettingsRequest.props.opCode) where pump.isMobi:
            let slot = cargo.count >= 6 ? Int(cargo[1]) : 0xFF
            if pump.takesProfileWrite, slot < pump.profiles.count, pump.profiles[slot].id == Int(cargo[0]) {
                if cargo[5] & 1 != 0 { pump.profiles[slot].insulinDurationMinutes = readU16(cargo, 2) }
                if cargo[5] & 4 != 0 { pump.profiles[slot].carbEntry = cargo[4] != 0 }
                pump.profileWritesTaken.append(SetIDPSettingsRequest.props.opCode)
                pump.notice(.profileChange)
            }
            return SetIDPSettingsResponse(cargo: pump.profileWriteReply)
        case (.control, SetLowInsulinAlertRequest.props.opCode) where pump.isMobi:
            if pump.alertWriteStatus == 0, cargo.count >= 1 { pump.lowInsulinAlertUnits = Int(cargo[0]) }
            return SetLowInsulinAlertResponse(cargo: [pump.alertWriteStatus])
        case (.control, SetAutoOffAlertRequest.props.opCode) where pump.isMobi:
            // Hours, as Tandem's Mobi app writes them; bit 0 marks on or off, bit 1 the hours.
            let status = pump.autoOffWriteStatus ?? pump.alertWriteStatus
            if status == 0, cargo.count >= 4 {
                let mask = Int(cargo[3])
                pump.alertWriteMasks.append(mask)
                if mask & 1 != 0 { pump.autoOffEnabled = cargo[0] != 0 }
                if mask & 2 != 0 { pump.autoOffHours = readU16(cargo, 1) }
            }
            return SetAutoOffAlertResponse(cargo: [status])
        case (.control, SetBgReminderRequest.props.opCode) where pump.isMobi:
            // Type 0 high, 1 low, 2 after bolus; bit 0 marks on or off, bit 1 the level, bit 2 the minutes.
            let slots = [0: 1, 1: 0, 2: 7]
            if pump.alertWriteStatus == 0, cargo.count >= 9, let slot = slots[Int(cargo[0])] {
                let mask = Int(cargo[8])
                pump.alertWriteMasks.append(mask)
                if mask & 1 != 0 { pump.reminders[slot].enabled = cargo[1] != 0 }
                if mask & 2 != 0, slot != 7 {
                    if slot == 0 { pump.lowGlucoseReminderMgdl = readU16(cargo, 2) }
                    if slot == 1 { pump.highGlucoseReminderMgdl = readU16(cargo, 2) }
                }
                if mask & 4 != 0 { pump.reminders[slot].frequency = readU32(cargo, 4) }
            }
            return SetBgReminderResponse(cargo: [pump.alertWriteStatus])
        case (.control, SetMissedMealBolusReminderRequest.props.opCode) where pump.isMobi:
            // Index 0-3; bit 0 marks on or off, bit 1 the start, bit 2 the end, bit 3 the days.
            if pump.alertWriteStatus == 0, cargo.count >= 8, cargo[0] < 4 {
                let slot = 3 + Int(cargo[0])
                let mask = Int(cargo[7])
                pump.alertWriteMasks.append(mask)
                if mask & 1 != 0 { pump.reminders[slot].enabled = cargo[1] != 0 }
                if mask & 2 != 0 { pump.reminders[slot].start = readU16(cargo, 2) }
                if mask & 4 != 0 { pump.reminders[slot].end = readU16(cargo, 4) }
                if mask & 8 != 0 { pump.reminders[slot].days = Int(cargo[6]) }
            }
            return SetMissedMealBolusReminderResponse(cargo: [pump.alertWriteStatus])
        case (.control, SetSiteChangeReminderRequest.props.opCode) where pump.isMobi:
            // The time of day goes in the reminder's frequency field, as Tandem's Mobi app reads it back.
            if pump.alertWriteStatus == 0, cargo.count >= 7 {
                let mask = Int(cargo[6])
                pump.alertWriteMasks.append(mask)
                if mask & 1 != 0 { pump.reminders[2].enabled = cargo[0] != 0 }
                if mask & 2 != 0 { pump.siteChangeDays = Int(cargo[1]) }
                if mask & 4 != 0 { pump.reminders[2].frequency = readU32(cargo, 2) }
            }
            return SetSiteChangeReminderResponse(cargo: [pump.alertWriteStatus])
        case (.control, CgmHighLowAlertRequest.props.opCode) where pump.isMobi:
            // The level, the repeat, type 0 high or 1 low, on; bit 0 marks on or off, bit 1 the level, bit 2 the
            // repeat.
            if pump.alertWriteStatus == 0, cargo.count >= 7, cargo[4] < 2 {
                let mask = Int(cargo[6])
                pump.alertWriteMasks.append(mask)
                var alert = cargo[4] == 0 ? pump.cgmHighAlert : pump.cgmLowAlert
                if mask & 1 != 0 { alert.enabled = cargo[5] != 0 }
                if mask & 2 != 0 { alert.mgdl = readU16(cargo, 0) }
                if mask & 4 != 0 { alert.repeatMinutes = readU16(cargo, 2) }
                if cargo[4] == 0 { pump.cgmHighAlert = alert } else { pump.cgmLowAlert = alert }
            }
            return CgmHighLowAlertResponse(cargo: [pump.alertWriteStatus])
        case (.control, CgmRiseFallAlertRequest.props.opCode) where pump.isMobi:
            // Type 0 rise or 1 fall, on, the rate; bit 0 marks on or off, bit 1 the rate.
            if pump.alertWriteStatus == 0, cargo.count >= 4, cargo[0] < 2 {
                let mask = Int(cargo[3])
                pump.alertWriteMasks.append(mask)
                var alert = cargo[0] == 0 ? pump.cgmRiseAlert : pump.cgmFallAlert
                if mask & 1 != 0 { alert.enabled = cargo[1] != 0 }
                if mask & 2 != 0 { alert.rate = Int(cargo[2]) }
                if cargo[0] == 0 { pump.cgmRiseAlert = alert } else { pump.cgmFallAlert = alert }
            }
            return CgmRiseFallAlertResponse(cargo: [pump.alertWriteStatus])
        case (.control, CgmOutOfRangeAlertRequest.props.opCode) where pump.isMobi:
            // On, the minutes; bit 0 marks on or off, bit 1 the minutes.
            if pump.alertWriteStatus == 0, cargo.count >= 3 {
                let mask = Int(cargo[2])
                pump.alertWriteMasks.append(mask)
                if mask & 1 != 0 { pump.cgmOutOfRangeAlert.enabled = cargo[0] != 0 }
                if mask & 2 != 0 { pump.cgmOutOfRangeAlert.minutes = Int(cargo[1]) }
            }
            return CgmOutOfRangeAlertResponse(cargo: [pump.alertWriteStatus])
        case (.control, SetMaxBasalLimitRequest.props.opCode) where pump.isMobi:
            if pump.basalLimitWriteStatus == 0, cargo.count >= 4 {
                pump.basalLimitMilliunits = readU32(cargo, 0)
                pump.basalLimitsSet.append(Int(pump.basalLimitMilliunits))
                pump.notice(.globalPumpSettings)
            }
            return SetMaxBasalLimitResponse(cargo: [pump.basalLimitWriteStatus])
        case (.control, SetMaxBolusLimitRequest.props.opCode) where pump.isMobi:
            if pump.maxBolusLimitWriteStatus == 0, cargo.count >= 2 {
                let milliunits = readU16(cargo, 0)
                pump.maxBolusSettingMilliunits = milliunits
                pump.maxBolusMilliunits = milliunits
                pump.maxBolusLimitsSet.append(milliunits)
                pump.notice(.globalPumpSettings)
            }
            return SetMaxBolusLimitResponse(cargo: [pump.maxBolusLimitWriteStatus])
        case (.control, ChangeControlIQSettingsRequest.props.opCode) where pump.isMobi:
            if pump.controlIQSettingsEmptyReply { return ChangeControlIQSettingsResponse(cargo: []) }
            if pump.controlIQSettingsWriteStatus == 0, cargo.count >= 6 {
                let mask = cargo[5]
                if mask & 1 != 0 {
                    pump.controlIQEnabled = cargo[0] == 1
                    if !pump.controlIQEnabled { pump.controlIQUserMode = 0 }
                }
                if mask & 2 != 0 {
                    pump.controlIQWeight = readU16(cargo, 1)
                    pump.controlIQWeightUnit = cargo[3]
                }
                if mask & 4 != 0 { pump.controlIQTotalDailyInsulin = Int(cargo[4]) }
                pump.controlIQSettingsTaken.append(Array(cargo.prefix(6)))
                pump.notice(.controlIQInfo)
            }
            return ChangeControlIQSettingsResponse(
                cargo: [pump.controlIQSettingsWriteStatus] + le16(Int(pump.controlIQSettingsRefusal)))
        case (.control, SetQuickBolusSettingsRequest.props.opCode) where pump.isMobi:
            if pump.quickBolusEmptyReply { return SetQuickBolusSettingsResponse(cargo: []) }
            if pump.quickBolusWriteStatus == 0, cargo.count >= 7 {
                let mask = cargo[6]
                if mask & 1 != 0 { pump.quickBolusEnabled = cargo[0] == 1 }
                if mask & 2 != 0 { pump.quickBolusType = cargo[1] }
                if mask & 4 != 0 { pump.quickBolusUnitsStep = readU16(cargo, 2) }
                if mask & 8 != 0 { pump.quickBolusCarbsStep = readU16(cargo, 4) }
                pump.quickBolusTaken.append(Array(cargo.prefix(7)))
                pump.notice(.globalPumpSettings)
            }
            return SetQuickBolusSettingsResponse(cargo: [pump.quickBolusWriteStatus])
        case (.control, SetPumpAlertSnoozeRequest.props.opCode) where pump.isMobi:
            // On, then minutes; no mask.
            let status = pump.snoozeWriteStatus ?? pump.alertWriteStatus
            if status == 0, cargo.count >= 2 { pump.snooze = (enabled: cargo[0] != 0, minutes: Int(cargo[1])) }
            return SetPumpAlertSnoozeResponse(cargo: [status])
        case (.control, SetPumpSoundsRequest.props.opCode) where pump.isMobi:
            // The seven sounds, the CGM sound, then the mask: bit 0 the button through bit 6 fill tubing, bit 7 the
            // CGM sound. Only a marked field changes.
            let status = pump.soundsWriteStatus ?? pump.alertWriteStatus
            if status == 0, cargo.count >= 9 {
                let mask = Int(cargo[8])
                pump.alertWriteMasks.append(mask)
                func take(_ bit: Int, _ value: inout Int, _ byte: Int) {
                    if mask & (1 << bit) != 0 { value = Int(cargo[byte]) }
                }
                take(0, &pump.sounds.button, 0)
                take(1, &pump.sounds.quickBolus, 1)
                take(2, &pump.sounds.bolus, 2)
                take(3, &pump.sounds.reminders, 3)
                take(4, &pump.sounds.alerts, 4)
                take(5, &pump.sounds.alarms, 5)
                take(6, &pump.sounds.fillTubing, 6)
                take(7, &pump.cgmSound, 7)
            }
            return SetPumpSoundsResponse(cargo: [status])
        case (.control, FactoryResetBRequest.props.opCode) where pump.isMobi:
            if (pump.developerWriteReply.first ?? 0) == 0, cargo.count >= 8 {
                pump.factoryResets.append(readU32(cargo, 4))
            }
            return FactoryResetBResponse(cargo: pump.developerWriteReply)
        case (.control, ActivateShelfModeRequest.props.opCode) where pump.isMobi:
            if (pump.developerWriteReply.first ?? 0) == 0 { pump.shelfModeStarts += 1 }
            return ActivateShelfModeResponse(cargo: pump.developerWriteReply)
        case (.control, SendTipsControlGenericTestRequest.props.opCode) where pump.isMobi:
            if pump.testRequestStatus == 0, cargo.count >= 24 {
                pump.testRequests.append((0..<6).map { readU32(cargo, $0 * 4) })
            }
            return SendTipsControlGenericTestResponse(cargo: [pump.testRequestStatus])
        case (.control, DisconnectPumpRequest.props.opCode) where pump.isMobi:
            pump.toldToUnpair = true
            return DisconnectPumpResponse(cargo: [0])
        case (.control, DismissNotificationRequest.props.opCode):
            let id = Int(readU32(cargo, 0))
            if cargo[4] == NotificationKind.malfunction.rawValue {
                // A Mobi's malfunction acknowledgement: the malfunction stays (it stops the pump for good), and
                // only its unacknowledged bit clears.
                let status = pump.malfunctionAcknowledgementStatus
                if status == 0, id < 64 { pump.unacknowledgedMalfunctions &= ~(1 << UInt64(id)) }
                return DismissNotificationResponse(cargo: [status])
            }
            if pump.dismissLeavesAlert { return DismissNotificationResponse(cargo: [0]) }
            switch cargo[4] {
            case 0: pump.reminderBitmap &= ~(1 << UInt64(id))
            case 1: pump.alertBitmap &= ~(1 << UInt64(id))
            case 2: pump.alarmBitmap &= ~(1 << UInt64(id))
            default: pump.cgmAlertBitmap &= ~(1 << UInt64(id))
            }
            return DismissNotificationResponse(cargo: [0])
        case (.currentStatus, ProfileStatusRequest.props.opCode):
            let slots = (0..<6).map { $0 < pump.profiles.count ? UInt8(pump.profiles[$0].id) : 0xFF }
            return ProfileStatusResponse(cargo: [UInt8(pump.profiles.count)] + slots + [0])
        case (.currentStatus, IDPSettingsRequest.props.opCode):
            // A profile the pump doesn't have gets no reply here; a real one errors and drops the link.
            guard let p = pump.profiles.first(where: { $0.id == Int(cargo.first ?? 0xFF) }) else { return nil }
            let name = Array(p.name.utf8.prefix(16)) + [UInt8](repeating: 0, count: max(0, 16 - p.name.utf8.count))
            return IDPSettingsResponse(
                cargo: [UInt8(p.id)] + name + [UInt8(p.segments.count)] + le16(p.insulinDurationMinutes) + le16(25_000)
                    + [p.carbEntry ? 1 : 0])
        case (.currentStatus, IDPSegmentRequest.props.opCode):
            guard cargo.count >= 2, let p = pump.profiles.first(where: { $0.id == Int(cargo[0]) }),
                Int(cargo[1]) < p.segments.count
            else { return nil }
            let g = p.segments[Int(cargo[1])]
            return IDPSegmentResponse(
                cargo: [UInt8(p.id), cargo[1]] + le16(g.startMinute) + le16(g.basalMilliunitsPerHour)
                    + le32(g.carbRatioMilli) + le16(g.targetMgdl) + le16(g.isf) + [g.statusBits])
        default:
            return nil
        }
    }

    /// Sends a control-stream message unasked, as the pump reports a cartridge step's progress.
    func controlStream(_ message: any ResponseMessage) {
        send(message, txId: 0)
    }

    /// A control-stream message `after` seconds from now, after the reply that started the step.
    private func laterStream(_ message: any ResponseMessage, after seconds: Double = 1) {
        _ = clock.schedule(after: seconds) { [weak self] in self?.controlStream(message) }
    }

    /// The request names the newest record wanted: the pump streams from it down, newest first, as in
    /// t:connect's capture.
    private func streamHistory(start: UInt32, count: Int) {
        let lowest = Int64(start) - Int64(count) + 1
        let records = Array(
            pump.historyRecords.filter {
                let seq = Int64(readU32($0, 6))
                return seq <= Int64(start) && seq >= lowest
            }.reversed().prefix(pump.historyRecordsPerRequest ?? Int.max))
        var i = 0
        while i < records.count {
            let chunk = Array(records[i..<min(i + pump.recordsPerFrame, records.count)])
            send(HistoryLogStreamResponse(cargo: [UInt8(chunk.count), 1] + chunk.flatMap { $0 }), txId: 0)
            i += chunk.count
        }
    }

    /// Frames, signs and reports a reply, damaged as `fault` says.
    private func send(
        _ message: any ResponseMessage, txId: UInt8, fault: ScriptedPump.Answer = .normal, key otherKey: [UInt8]? = nil
    ) {
        var signingKey = message.signed ? otherKey ?? replyKey : []
        var replyTxId = txId
        switch fault {
        case .badSignature:
            precondition(message.signed, "badSignature is for a request whose reply is signed")
            // Neither the session key nor the other key `repliesVerify` signs with.
            signingKey = signingKey.map { ~$0 }
        case .wrongTxId: replyTxId = txId ^ 0x80
        default: break
        }
        // TandemKit's delivery wall guards what the phone sends; the profile writes' replies carry the same flag as
        // their request, and this is the pump answering, so it frames those. Only those: any other reply framed
        // past the wall would hide a phone path that mishandles the flag.
        let profileReply =
            message is CreateIDPResponse || message is DeleteIDPResponse || message is RenameIDPResponse
            || message is SetActiveIDPResponse || message is SetIDPSegmentResponse || message is SetIDPSettingsResponse
        // swiftlint:disable:next force_try - the pump's replies are well-formed
        var packets = try! Packetize.packetize(
            message, authenticationKey: signingKey, txId: replyTxId, pumpTimeSinceReset: pump.wallClock,
            actionsAffectingInsulinDeliveryEnabled: profileReply, maxChunkSize: 18
        ).map { $0.build() }
        if case .badCRC = fault, var last = packets.popLast(), !last.isEmpty {
            last[last.count - 1] ^= 0xFF
            packets.append(last)
        }
        let copies = if case .duplicate = fault { 2 } else { 1 }
        for _ in 0..<copies {
            for packet in packets { report?(.notified(message.characteristic, packet)) }
        }
    }

    // MARK: J-PAKE

    /// The pump side of the 6-digit pairing, against TandemKit's client: EC-JPAKE rounds 1a, 1b and 2
    /// (secp256r1, the code as the shared secret), then the session key (a nonce) and key confirmation
    /// (HMAC-SHA256 with HKDF(nonce, secret)), whose key then signs every reply. The layout follows the
    /// client's; what a t:slim checks and answers when a round or the confirmation fails is unconfirmed,
    /// so this pump answers a failed confirmation with one that can't verify.
    private final class JpakeExchange {
        let context: EcJpakeContext?
        var clientRound1a: [UInt8] = []
        var pumpRound1b: [UInt8] = []
        var derivedSecret: [UInt8]?
        var serverNonce: [UInt8]?
        init(context: EcJpakeContext?) { self.context = context }
    }

    private static let jpakeOpCodes: Set<UInt8> = [
        Jpake1aRequest.props.opCode, Jpake1bRequest.props.opCode, Jpake2Request.props.opCode,
        Jpake3SessionKeyRequest.props.opCode, Jpake4KeyConfirmationRequest.props.opCode
    ]

    private func answerJpake(_ opCode: UInt8, _ cargo: [UInt8], txId: UInt8, answer: ScriptedPump.Answer) {
        switch answer {
        case .silent:
            return
        case .drop(let acted):
            if acted { _ = jpakeReply(opCode, cargo) }
            return drop()
        case .actedWithoutReply:
            _ = jpakeReply(opCode, cargo)
        case .error(let code, let drops):
            sendError(.authorization, request: opCode, code: code, txId: txId)
            if drops { _ = clock.schedule(after: 0.09) { [weak self] in self?.drop() } }
        case .cargo, .badCRC, .badSignature, .wrongTxId, .duplicate, .late, .reply:
            preconditionFailure("this fault isn't modelled for a J-PAKE request")
        case .normal, .notice:
            guard let (replyOpCode, payload) = jpakeReply(opCode, cargo) else {
                return sendError(.authorization, request: opCode, code: 6, txId: txId)
            }
            if dropsAfterThisRequest {
                dropsAfterThisRequest = false
                return drop()
            }
            sendFrame(.authorization, opCode: replyOpCode, txId: txId, cargo: [0, 0] + payload)
        }
    }

    /// What the pump does with a J-PAKE request, and its reply's opcode and payload (after the app
    /// instance ID). Nil when it has nothing to answer with.
    private func jpakeReply(_ opCode: UInt8, _ cargo: [UInt8]) -> (UInt8, [UInt8])? {
        // Every request's cargo is the app instance ID (2 bytes), then its payload.
        let payload = Array(cargo.dropFirst(2))
        do {
            switch opCode {
            case Jpake1aRequest.props.opCode:
                guard let code = pump.jpakeCode else { return nil }
                let context = try EcJpakeContext(role: .server, secret: JpakeAuth.pairingCodeToBytes(code))
                let round1 = try context.writeRoundOne()
                let half = Self.keyKPLength(round1)
                let exchange = JpakeExchange(context: context)
                exchange.clientRound1a = Array(payload.prefix(165))
                exchange.pumpRound1b = Array(round1[half...])
                jpake = exchange
                return (33, Array(round1[..<half]))
            case Jpake1bRequest.props.opCode:
                guard let exchange = jpake, let context = exchange.context else { return nil }
                try context.readRoundOne(exchange.clientRound1a + payload.prefix(165))
                return (35, exchange.pumpRound1b)
            case Jpake2Request.props.opCode:
                guard let exchange = jpake, let context = exchange.context else { return nil }
                let round2 = try context.writeRoundTwo()
                try context.readRoundTwo(Array(payload.prefix(165)))
                exchange.derivedSecret = try context.deriveSecret()
                return (37, round2)
            case Jpake3SessionKeyRequest.props.opCode:
                // A finished full pairing continues its exchange; a reconnect starts here, with the kept
                // secret, and so does a full pairing that never reached its derived secret.
                let ongoing = jpake.flatMap { $0.context == nil || $0.derivedSecret != nil ? $0 : nil }
                let exchange = ongoing ?? JpakeExchange(context: nil)
                let nonce = Self.randomBytes(8)
                exchange.serverNonce = nonce
                jpake = exchange
                return (39, nonce + [UInt8](repeating: 0, count: 8))
            case Jpake4KeyConfirmationRequest.props.opCode:
                guard let exchange = jpake, let serverNonce = exchange.serverNonce else { return nil }
                jpake = nil
                let clientNonce = Array(payload.prefix(8))
                let clientHash = Array(payload.dropFirst(16).prefix(32))
                let nonce4 = Self.randomBytes(8)
                let reserved = [UInt8](repeating: 0, count: 8)
                guard let secret = exchange.derivedSecret ?? pump.jpakeSecret else {
                    if pump.isMobi { dropsAfterThisRequest = true }
                    return (41, nonce4 + reserved + [UInt8](repeating: 0, count: 32))
                }
                let key = Crypto.hkdf(nonce: serverNonce, keyMaterial: secret)
                guard Crypto.isValidHmacSha256(mac: clientHash, data: clientNonce, key: key) else {
                    // A Mobi drops the link at a failed key confirmation (a field log of a wrong code).
                    if pump.isMobi { dropsAfterThisRequest = true }
                    return (41, nonce4 + reserved + [UInt8](repeating: 0, count: 32))
                }
                pump.jpakeSecret = secret
                sessionKey = key
                return (41, nonce4 + reserved + Crypto.hmacSha256(data: nonce4, key: key))
            default:
                return nil
            }
        } catch {
            jpake = nil
            return nil
        }
    }

    /// The length of the first KeyKP in an EC-JPAKE round: three length-prefixed fields (X, V, r).
    private static func keyKPLength(_ round: [UInt8]) -> Int {
        var i = 0
        for _ in 0..<3 { i += 1 + Int(round[i]) }
        return i
    }

    private static func randomBytes(_ n: Int) -> [UInt8] {
        var g = SystemRandomNumberGenerator()
        return (0..<n).map { _ in UInt8.random(in: 0...255, using: &g) }
    }

    /// A frame of `cargo` (with any signed trailer already in it) and its CRC, in 18-byte packets.
    private func sendFrame(_ c: Characteristic, opCode: UInt8, txId: UInt8, cargo: [UInt8]) {
        var frame: [UInt8] = [opCode, txId, UInt8(cargo.count)] + cargo
        frame += Bytes.calculateCRC16(frame)
        let chunks = stride(from: 0, to: frame.count, by: 18).map { Array(frame[$0..<min($0 + 18, frame.count)]) }
        for (n, chunk) in chunks.enumerated() { report?(.notified(c, [UInt8(chunks.count - 1 - n), txId] + chunk)) }
    }

    /// An op-77, on the request's characteristic. On CONTROL the pump signs it.
    private func sendError(_ c: Characteristic, request: UInt8, code: UInt8, txId: UInt8) {
        guard c == .control else {
            return sendFrame(c, opCode: ErrorResponse.props.opCode, txId: txId, cargo: [0, code])
        }
        // The signed trailer (pump time and HMAC-SHA1) covers the header, whose length counts it.
        let cargo: [UInt8] = [request, code]
        let header: [UInt8] = [ErrorResponse.props.opCode, txId, UInt8(cargo.count + 24)]
        let time = le32(pump.wallClock)
        let hmac = Packetize.doHmacSha1(header + cargo + time, key: replyKey)
        sendFrame(c, opCode: ErrorResponse.props.opCode, txId: txId, cargo: cargo + time + hmac)
    }
}

func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
func le64(_ v: UInt64) -> [UInt8] { (0..<8).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) } }
func float(_ v: Float) -> [UInt8] { le32(v.bitPattern) }
func readU16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
func readU32(_ b: [UInt8], _ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << (8 * UInt32($1)) } }

extension ScriptedPump {
    /// CreateIDP's 35 bytes: name (17), carb ratio (u32), start, basal, target, correction factor and insulin
    /// duration (u16 each), the segment's and the settings' masks, the source profile (0xFF for none) and carbs.
    /// A copy takes everything from its source but the name. The pump's choice of ID isn't on record.
    func createProfile(_ cargo: [UInt8]) {
        let name = String(decoding: cargo[0..<17].prefix(while: { $0 != 0 }), as: UTF8.self)
        let id = (profiles.map(\.id).max() ?? 0) + 1
        let source = Int(cargo[33])
        if source != 0xFF {
            guard var copy = profiles.first(where: { $0.id == source }) else { return }
            copy.id = id
            copy.name = name
            profiles.append(copy)
            return
        }
        let segment = ScriptedProfile.Segment(
            startMinute: readU16(cargo, 21), basalMilliunitsPerHour: readU16(cargo, 23),
            carbRatioMilli: readU32(cargo, 17), targetMgdl: readU16(cargo, 25), isf: readU16(cargo, 27),
            statusBits: cargo[31] & 0x1F)
        profiles.append(
            ScriptedProfile(
                id: id, name: name, insulinDurationMinutes: readU16(cargo, 29), carbEntry: cargo[34] != 0,
                segments: [segment]))
    }

    /// SetIDPSegment's 17 bytes: profile, slot, segment index, operation (0 change, 1 add, 2 delete), start,
    /// basal, carb ratio (u32), target, correction factor, then the mask of the fields it sets. Only the marked
    /// fields change, and each marked one becomes set. Whether a Mobi fills an unset field into other segments
    /// isn't on record, so this one doesn't.
    func editSegment(_ cargo: [UInt8]) -> Bool {
        let slot = Int(cargo[1])
        guard slot < profiles.count, profiles[slot].id == Int(cargo[0]) else { return false }
        let index = Int(cargo[2])
        let mask = cargo[16] & 0x1F
        let start = readU16(cargo, 4)
        var segments = profiles[slot].segments
        switch cargo[3] {
        case 0:
            guard index < segments.count else { return false }
            var segment = segments[index]
            if mask & 16 != 0 { segment.startMinute = start }
            if mask & 1 != 0 { segment.basalMilliunitsPerHour = readU16(cargo, 6) }
            if mask & 2 != 0 { segment.carbRatioMilli = readU32(cargo, 8) }
            if mask & 4 != 0 { segment.targetMgdl = readU16(cargo, 12) }
            if mask & 8 != 0 { segment.isf = readU16(cargo, 14) }
            segment.statusBits |= mask
            segments[index] = segment
        case 1:
            guard segments.count < 16, !segments.contains(where: { $0.startMinute == start }) else { return false }
            segments.append(
                ScriptedProfile.Segment(
                    startMinute: start, basalMilliunitsPerHour: mask & 1 != 0 ? readU16(cargo, 6) : 0,
                    carbRatioMilli: mask & 2 != 0 ? readU32(cargo, 8) : 0,
                    targetMgdl: mask & 4 != 0 ? readU16(cargo, 12) : 0, isf: mask & 8 != 0 ? readU16(cargo, 14) : 0,
                    statusBits: mask))
        case 2:
            guard index > 0, index < segments.count else { return false }
            segments.remove(at: index)
        default:
            return false
        }
        profiles[slot].segments = segments.sorted { $0.startMinute < $1.startMinute }
        return true
    }
}

/// One insulin delivery profile on the scripted pump.
public struct ScriptedProfile: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public var startMinute: Int
        public var basalMilliunitsPerHour: Int
        public var carbRatioMilli: UInt32
        public var targetMgdl: Int
        public var isf: Int
        /// pumpX2's status bits: 1 basal, 2 carb ratio, 4 target, 8 correction factor, 16 start time.
        public var statusBits: UInt8

        public init(
            startMinute: Int, basalMilliunitsPerHour: Int = 800, carbRatioMilli: UInt32 = 10_000,
            targetMgdl: Int = 110, isf: Int = 40, statusBits: UInt8 = 31
        ) {
            self.startMinute = startMinute
            self.basalMilliunitsPerHour = basalMilliunitsPerHour
            self.carbRatioMilli = carbRatioMilli
            self.targetMgdl = targetMgdl
            self.isf = isf
            self.statusBits = statusBits
        }
    }

    public var id: Int
    public var name: String
    public var insulinDurationMinutes: Int
    public var carbEntry: Bool
    public var segments: [Segment]

    public init(
        id: Int = 1, name: String = "Weekday", insulinDurationMinutes: Int = 300, carbEntry: Bool = true,
        segments: [Segment] = [Segment(startMinute: 0)]
    ) {
        self.id = id
        self.name = name
        self.insulinDurationMinutes = insulinDurationMinutes
        self.carbEntry = carbEntry
        self.segments = segments
    }
}
