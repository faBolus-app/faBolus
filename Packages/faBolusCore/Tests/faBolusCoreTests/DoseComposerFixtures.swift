import Foundation
import Testing

@testable import faBolusCore

/// The pump a fixture is for. The Mobi comes with a test-only support that also lets a remote bolus it at
/// API 3.8, so the remote dose rules run on it; the app's build boluses a Mobi from the phone only.
enum FixturePump: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case tslim, mobi

    var testDescription: String { rawValue }

    var model: PumpModel { self == .mobi ? .mobi : .tslimX2 }

    var support: PumpSupport {
        // A remote boluses the Mobi too, so the remote rules run over both pumps.
        self == .mobi
            ? PumpSupport(connects: [.tslimX2, .mobi], delivers: [.tslimX2, .mobi], remoteDelivers: [.tslimX2, .mobi])
            : .thisBuild
    }

    /// The API version the pump reports: a Mobi inside Tandem's window, a t:slim none (as the fixtures
    /// always had).
    var apiVersion: PumpAPIVersion? { self == .mobi ? PumpAPIVersion(major: 3, minor: 8) : nil }

    var capabilities: PumpCapabilities {
        PumpCapabilities.derive(model: model, apiVersion: apiVersion, features: [], support: support)
    }
}

/// A connected t:slim (or Mobi, `under`) with every input read fresh for the attempt: carb ratio 10 g/U, correction factor
/// 40 mg/dL/U, target 110, max 25 U, IOB 0.5 U, CGM 180 mg/dL. 60 g at 180 mg/dL comes to
/// 6.00 + (70 / 40 = 1.75) − 0.50 = 7.25 U.
enum DoseFixtures {
    /// The pump the fixtures describe: a t:slim unless a test runs over both.
    @TaskLocal static var under = FixturePump.tslim

    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// When the attempt asked the pump for fresh inputs.
    static let requestedAt = now.addingTimeInterval(-5)

    static func observed<T>(_ value: T, age: TimeInterval) -> Observed<T> {
        let at = now.addingTimeInterval(-age)
        return Observed(value, measuredAt: at, receivedAt: at)
    }

    static let settings = settings()

    /// The calculator settings, with the IOB the same reply reports (0.5 U, agreeing with the IOB reading).
    static func settings(target: Int = 110, reportedIOB: Double? = 0.5) -> BolusCalculatorSettings {
        BolusCalculatorSettings(
            carbRatio: 10, correctionFactor: 40, targetMgdl: target, maxBolusUnits: 25, insulinOnBoardUnits: reportedIOB
        )
    }

    /// - Parameter pumpReading: the reading is the pump's own. A Mobi's is checked from its calculator snapshot
    ///   (its auto-fill flag and reading), which `settings` doesn't carry, so by default a Mobi's comes from a
    ///   glucose source, as it would for a Mobi user with one, and the dose rules run over both pumps as they did.
    static func pump(glucose: Int? = 180, glucoseAge: TimeInterval = 60, pumpReading: Bool? = nil) -> PumpState {
        var pump = PumpState()
        pump.link = .connected
        pump.model = under.model
        pump.support = under.support
        pump.apiVersion = under.apiVersion.map { observed($0, age: 2) }
        pump.bolusCalculator = observed(settings, age: 2)
        pump.insulinOnBoard = observed(0.5, age: 2)
        let fromPump = pumpReading ?? (under != .mobi)
        pump.cgm = glucose.map {
            var reading = observed(PumpGlucose(mgdl: $0, trend: nil), age: glucoseAge)
            if !fromPump { reading.source = .glucoseSource(id: "fixture-cgm") }
            return reading
        }
        // The pump's CGM state, read for the attempt: no error, so the reading may correct a dose.
        pump.cgmDisplay = observed(PumpCGMDisplay(state: .noError, checkBG: false), age: 2)
        pump.cartridge = observed(CartridgeLoadState(rawValue: 5), age: 2)
        pump.reservoirUnits = observed(150, age: 2)
        return pump
    }

    static var openAccess: AccessPolicy.AccessContext {
        AccessPolicy.AccessContext(
            phoneReadOnly: false, remotesReadOnly: false, capabilities: under.capabilities, garminBolusEnabled: true)
    }

    static func context(
        pump: PumpState = pump(), access: AccessPolicy.AccessContext = openAccess, bolusBlock: BolusBlock? = nil,
        lastDeliveryAt: Date? = nil, lastDeliveryPeerId: String? = DoseRequest.Origin.phonePeerId,
        remoteSizeLimitUnits: Double? = nil, freshness: FreshnessThresholds = .standard, now: Date = now
    ) -> DoseContext {
        DoseContext(
            pump: pump, access: access, bolusBlock: bolusBlock, inputsRequestedAt: requestedAt,
            lastDeliveryAt: lastDeliveryAt, lastDeliveryPeerId: lastDeliveryPeerId,
            remoteSizeLimitUnits: remoteSizeLimitUnits, freshness: freshness,
            now: now)
    }

    static func remote(
        _ amount: RemoteDoseRequest.Amount?, glucose: Int? = 180, includeStale: Bool = false,
        sentAt: Date? = now.addingTimeInterval(-3), id: String = "watch-1", handlesNoScreenPump: Bool = true
    ) -> RemoteDoseRequest {
        RemoteDoseRequest(
            id: id, peerId: "garmin", surface: .garmin, sentAt: sentAt, amount: amount, glucoseMgdl: glucose,
            includeStaleGlucose: includeStale, handlesNoScreenPump: handlesNoScreenPump)
    }

    static func carbs(_ grams: Double, estimate: Double?) -> RemoteDoseRequest.Amount {
        .calculator(carbsGrams: grams, estimateUnits: estimate)
    }

    static func phone(_ amount: PhoneDoseEntry.Amount, answers: PhoneDoseAnswers = .init()) -> PhoneDoseEntry {
        PhoneDoseEntry(id: "phone-1", amount: amount, answers: answers)
    }

    /// A calculator dose through the current CGM reading, which the screen showed as `shown`.
    static func cgmDose(
        carbs: Double = 60, shown: Int? = 180, recommended: Double = 7.25, entered: Double = 7.25
    ) -> PhoneDoseEntry.Amount {
        .calculator(
            carbsGrams: carbs, glucose: .currentReading(shownMgdl: shown), recommendedUnits: recommended,
            enteredUnits: entered)
    }
}

extension RemoteDoseDecision {
    var dose: ComposedDose? {
        if case .deliver(let dose) = self { return dose }
        return nil
    }
    var refusal: DoseRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
}

extension PhoneDoseDecision {
    var dose: ComposedDose? {
        if case .deliver(let dose) = self { return dose }
        return nil
    }
    var refusal: DoseRefusal? {
        if case .refused(let refusal) = self { return refusal }
        return nil
    }
    var prompt: PhoneDosePrompt? {
        if case .confirm(let prompt) = self { return prompt }
        return nil
    }
}

extension DoseComposer {
    /// The phone's dose as a user who answers "add it" to the correction question: for the tests about
    /// everything else a CGM dose above target meets. `CorrectionPromptTests` asks the question itself.
    static func composePhoneCorrecting(_ entry: PhoneDoseEntry, context: DoseContext) -> PhoneDoseDecision {
        var entry = entry
        let decision = composePhone(entry, context: context)
        guard case .confirm(.correction(let mgdl, _, let apply, _)) = decision else { return decision }
        entry.answers.correction = .init(mgdl: mgdl, apply: true, units: apply)
        return composePhone(entry, context: context)
    }
}
