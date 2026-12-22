import RemoteProtocol
import faBolusCore

/// What this side knows at one moment: the phone's latest status and settings, judged for age now. Everything
/// the bolus screen offers follows from it.
public struct ClientFacts: Sendable {
    public var status: ReceivedStatus?
    public var config: WatchConfig?
    public var now: ClientTime

    public init(status: ReceivedStatus?, config: WatchConfig?, now: ClientTime) {
        self.status = status
        self.config = config
        self.now = now
    }

    var payload: StatusPayload? { status?.payload }

    /// The pump's step, milliunits: a dose is a whole number of these.
    public static let stepMilliunits = 50
    public static let maxCarbsGrams = 200
    /// The dial's top when neither the remote limit nor the pump's max is known. Not a dose limit: the phone and
    /// the pump check every dose.
    static let fallbackDialMaxMilliunits = 25_000

    /// Whether `value` is older than `minutes`; 0 counts nothing as current, as on the phone.
    func isOld<V>(_ value: Timed<V>, minutes: Int?) -> Bool {
        guard let status, let minutes, minutes > 0 else { return true }
        return status.age(value, now: now) > minutes * 60
    }

    // MARK: Glucose

    public var glucose: Timed<RemoteProtocol.GlucoseReading>? { payload?.glucose }
    public var glucoseIsStale: Bool { glucose.map { isOld($0, minutes: config?.glucoseStaleMinutes) } ?? true }

    /// A stale reading may still be included in a correction when the user chooses to: young enough that the phone
    /// would include it, within the calculator's range, and not one the pump cautions against.
    public var staleReadingIncludable: Bool {
        guard let glucose, glucose.value.caution == nil, CalculatorGlucose.isValid(mgdl: glucose.value.mgdl),
            glucoseIsStale
        else { return false }
        return !isOld(glucose, minutes: config?.glucoseIncludableMinutes)
    }

    // MARK: The calculator

    public var carbsOff: Bool { payload?.calculator?.value.carbsOff ?? false }

    /// The calculator's settings and IOB, only while both are inside the phone's windows.
    var calculator: (settings: CalculatorSettings, iobMilliunits: Int)? {
        guard let calculator = payload?.calculator, let iob = payload?.insulinOnBoardMilliunits,
            !isOld(calculator, minutes: config?.therapyStaleMinutes), !isOld(iob, minutes: config?.iobStaleMinutes)
        else { return nil }
        return (calculator.value, iob.value)
    }

    /// The lower of the remote limit and the pump's max bolus, whichever are known.
    public var dialMaxMilliunits: Int {
        let known = [payload?.calculator?.value.maxBolusMilliunits, payload?.remoteLimitMilliunits]
            .compactMap { $0 }.filter { $0 > 0 }
        return known.min() ?? Self.fallbackDialMaxMilliunits
    }
}
