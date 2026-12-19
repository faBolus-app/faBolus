import Foundation
import TandemMessages
import faBolusCore

/// The signed messages for one bolus, built from a composed dose the way Tandem's own app builds them, so
/// the pump's records (and t:connect's) read as they would for a bolus from Tandem's app. Each rule cites
/// the pumpx2 capture (`InitiateBolusRequestTest`, `RemoteCarbEntryRequestTest`, `RemoteBgEntryRequestTest`)
/// it follows.
///
/// - Carbs with a correction on top (ID10677, ID10678): type bits 3, the volume split into the carbs'
///   part and the correction's.
/// - Carbs alone, or carbs with the dose at or under the carbs' part (ID10652, ID10653): type bits 1, all
///   of it food.
/// - No carbs, whether units the user entered or a calculator dose for 0 g (ID10650): type bits 8, no
///   food or correction volume. The phone and the remotes send 0 g the same way.
/// - The BG entry, then the carb entry, carry the pump's seconds since boot (TimeSinceReset's
///   `pumpTimeSinceReset`) and the bolus ID; the BG entry is manual and remote (entry type 0, source 1).
///
/// - An extended bolus, as Tandem's Mobi app builds it (its two captured extended boluses): the now part is
///   the total volume, the later part the extended volume and its duration in seconds, with the extended
///   type bit. The food and correction split, and the no-carbs bits, follow the rules above over the whole
///   dose. The captures carry type bits 12 (extended, no carbs) with no food or correction volume.
///
/// The delivered amount depends only on the total (and an extended bolus's later part and duration); the
/// split and the entries are the pump's record.
struct BolusCommands: Sendable {
    let initiate: InitiateBolusRequest
    let bgEntry: RemoteBgEntryRequest?
    let carbEntry: RemoteCarbEntryRequest?
    let totalMilliunits: UInt32

    enum Refusal: Error, Equatable {
        /// An extended bolus whose later part or duration isn't one the pump can be told.
        case invalidExtended
        /// The dose isn't a finite, positive number of whole milliunits within the pump's limits.
        case invalidAmount
        /// More carbs than the pump records (999 g).
        case carbsOutOfRange
        /// TandemKit's validator refused the request.
        case rejected(String)
    }

    /// The most carbs the pump's bolus screen takes, so the most a record can say.
    static let maxCarbGrams = 999

    /// - Parameter uptime: the pump's seconds since boot, for the entries.
    static func make(_ dose: ComposedDose, bolusId: Int, uptime: UInt32) throws(Refusal) -> BolusCommands {
        // The now part (the whole dose for a bolus all now), and an extended bolus's later part and duration.
        let units: Double
        var laterMilliunits: UInt32 = 0
        var laterSeconds: UInt32 = 0
        switch dose.request.shape {
        case .now(let all):
            units = all
        case .extended(let now, let later, let duration):
            guard later.isFinite, later > 0, later * 1000 <= Double(UInt32.max), duration.isFinite, duration > 0,
                duration <= Double(UInt32.max), duration == duration.rounded()
            else { throw .invalidExtended }
            units = now
            laterMilliunits = UInt32((later * 1000).rounded())
            laterSeconds = UInt32(duration)
        }
        let isExtended = laterMilliunits > 0
        guard units.isFinite, units >= 0, isExtended || units > 0, units * 1000 <= Double(UInt32.max) else {
            throw .invalidAmount
        }
        let total = UInt32((units * 1000).rounded())
        // What the food and correction volumes split: the whole dose.
        let (whole, overflow) = total.addingReportingOverflow(laterMilliunits)
        guard !overflow else { throw .invalidAmount }

        let carbs = try carbGrams(dose.request.carbsGrams)
        let bg = dose.correctionGlucoseMgdl.flatMap { CalculatorGlucose.isValid(mgdl: $0) ? $0 : nil } ?? 0
        let iobUnits = dose.calculatorIOBUnits.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        let iob = UInt32(min((iobUnits * 1000).rounded(), 1_000_000))

        var bitmask = InitiateBolusRequest.typeBitmask(hasCarbs: false, hasCorrection: false, isExtended: isExtended)
        var food: UInt32 = 0
        var correction: UInt32 = 0
        if carbs > 0 {
            food = dose.calculatorCarbUnits.map { min(whole, UInt32(max(0, ($0 * 1000).rounded()))) } ?? whole
            correction = whole - food
            bitmask = InitiateBolusRequest.typeBitmask(
                hasCarbs: true, hasCorrection: correction > 0, isExtended: isExtended)
        }

        let initiate: InitiateBolusRequest
        do {
            initiate = try InitiateBolusRequest(
                validating: total, bolusID: bolusId, bolusTypeBitmask: bitmask, foodVolume: food,
                correctionVolume: correction, bolusCarbs: carbs, bolusBG: bg, bolusIOB: iob,
                extendedVolume: laterMilliunits, extendedSeconds: laterSeconds, extended3: 0)
        } catch {
            throw .rejected(String(describing: error))
        }
        // TandemKit builds an entry only when its values fit their fields (from 0.23.0 its inits return nil
        // rather than wrapping a value). The optional binding compiles against either form. A value that doesn't
        // fit refuses the bolus, so the pump's record never shows a different BG or carbs than were dosed for.
        var bgEntry: RemoteBgEntryRequest?
        if bg > 0 {
            guard let entry = Self.bgEntry(mgdl: bg, uptime: uptime, bolusId: bolusId, calibrating: false) else {
                throw .rejected("The BG entry doesn't fit the pump's record.")
            }
            bgEntry = entry
        }
        var carbEntry: RemoteCarbEntryRequest?
        if carbs > 0 {
            let entry: RemoteCarbEntryRequest? = RemoteCarbEntryRequest(
                carbs: carbs, unknown: 1, pumpTimeSecondsSinceBoot: uptime, bolusId: bolusId)
            guard let entry else { throw .rejected("The carb entry doesn't fit the pump's record.") }
            carbEntry = entry
        }
        return BolusCommands(initiate: initiate, bgEntry: bgEntry, carbEntry: carbEntry, totalMilliunits: total)
    }

    /// A BG entry for `mgdl` at the pump's `uptime`, manual (entry type 0). Before a bolus it is remote (source 1)
    /// and names the bolus, with the calibrate flag off. A calibration from the phone, as Tandem's Mobi app's
    /// Calibrate CGM sends it, has the flag on, names no bolus, and carries `calibrationSourceId`. Nil when TandemKit
    /// won't build it (a value that doesn't fit its field): the caller sends nothing.
    static func bgEntry(mgdl: Int, uptime: UInt32, bolusId: Int, calibrating: Bool) -> RemoteBgEntryRequest? {
        let entry: RemoteBgEntryRequest? = RemoteBgEntryRequest(
            bg: mgdl, useForCgmCalibration: calibrating, entryTypeId: 0,
            sourceId: calibrating ? calibrationSourceId : 1, pumpTimeSecondsSinceBoot: uptime, bolusId: bolusId)
        return entry
    }

    /// The reading source a calibration carries. Tandem's Mobi app leaves it at a default whose value isn't on
    /// record, so faBolus sends the source its BG entry before a bolus carries (remote, 1) until a capture of that
    /// app calibrating settles it.
    static let calibrationSourceId = 1

    /// Whole grams, as the pump records them. A dose entered in units has none.
    static func carbGrams(_ grams: Double?) throws(Refusal) -> Int {
        guard let grams else { return 0 }
        guard grams.isFinite, grams >= 0 else { throw .carbsOutOfRange }
        let whole = Int(grams.rounded())
        guard whole <= maxCarbGrams else { throw .carbsOutOfRange }
        return whole
    }
}
