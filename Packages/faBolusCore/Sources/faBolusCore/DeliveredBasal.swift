import Foundation

/// Why insulin stopped, or a bolus ended short, as the pump's record says. The user's stop can have been on the pump or
/// from a phone: the pump rarely says which.
public enum StopReason: String, Sendable, CaseIterable {
    case user, phone, alarm, malfunction
    /// Control-IQ or Basal-IQ, for a low it saw coming.
    case predictedLow
}

/// A change in what the pump delivers, from its history: a new basal rate, or pumping stopped or started.
public struct DeliveryChange: Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case basalRate, suspended, resumed
    }

    /// Who set a rate, as the pump's Basal Delivery record says.
    public enum Source: String, Sendable, CaseIterable {
        case profile, tempRate, controlIQ
        /// Control-IQ, while a temp rate runs.
        case tempRateWithControlIQ

        /// The pump chose the rate by itself.
        public var isAutomatic: Bool { self == .controlIQ || self == .tempRateWithControlIQ }
    }

    public let date: Date
    public let kind: Kind
    /// The new rate in U/h, for `basalRate`; 0 otherwise.
    public let unitsPerHour: Double
    /// `nil` when the record doesn't say, or was kept before this was.
    public let source: Source?
    /// Of a suspend; `nil` for a number Tandem doesn't name, or one kept before this was.
    public let stopReason: StopReason?
    /// The pump record it came from, when it was kept.
    public let record: PumpRecordID?

    public init(
        date: Date, kind: Kind, unitsPerHour: Double = 0, source: Source? = nil, stopReason: StopReason? = nil,
        record: PumpRecordID? = nil
    ) {
        self.date = date
        self.kind = kind
        self.unitsPerHour = kind == .basalRate ? unitsPerHour : 0
        self.source = kind == .basalRate ? source : nil
        self.stopReason = kind == .suspended ? stopReason : nil
        self.record = record
    }

    /// The same change when what changed, when and to what match; which record said so is bookkeeping.
    public static func == (lhs: DeliveryChange, rhs: DeliveryChange) -> Bool {
        lhs.date == rhs.date && lhs.kind == rhs.kind && lhs.unitsPerHour == rhs.unitsPerHour
            && lhs.source == rhs.source && lhs.stopReason == rhs.stopReason
    }
}

/// The basal the pump delivered over a window, from its history: the rate steps at each rate change and is 0
/// while pumping is suspended, and each suspend runs to the next resume, or to now when none has come. The
/// chart draws its basal line and suspended spans from it, and glucose models integrate its steps as
/// delivered insulin. A long gap between records isn't taken as a suspension: a gap is history not yet read,
/// not a pump that stopped.
public struct DeliveredBasal: Sendable, Equatable {
    public struct Step: Sendable, Equatable {
        public let start: Date
        public let end: Date
        public let unitsPerHour: Double
        /// Who set the rate. `nil` while pumping is suspended, or when the pump's record didn't say.
        public let source: DeliveryChange.Source?
        /// While pumping is suspended, why it was.
        public let stopReason: StopReason?

        public init(
            start: Date, end: Date, unitsPerHour: Double, source: DeliveryChange.Source? = nil,
            stopReason: StopReason? = nil
        ) {
            self.start = start
            self.end = end
            self.unitsPerHour = unitsPerHour
            self.source = source
            self.stopReason = stopReason
        }
    }

    /// Oldest first. None before the first rate the history holds: the rate then is unknown.
    public let steps: [Step]
    /// Oldest first.
    public let suspensions: [ClosedRange<Date>]

    /// The delivered basal for `changes` between `start` and `now`. `changes` may hold changes from before
    /// `start`, so a rate or a suspension already under way counts from the window's edge.
    public init(changes: [DeliveryChange], from start: Date, to now: Date) {
        var steps: [Step] = []
        var suspensions: [ClosedRange<Date>] = []
        var rate: Double?, source: DeliveryChange.Source?
        var suspendedSince: Date?, stopReason: StopReason?
        var since = start
        func close(at date: Date) {
            let lo = max(since, start), hi = min(date, now)
            if let rate, lo < hi {
                let runs = suspendedSince == nil
                steps.append(
                    Step(
                        start: lo, end: hi, unitsPerHour: runs ? rate : 0, source: runs ? source : nil,
                        stopReason: runs ? nil : stopReason))
            }
            since = date
        }
        // Oldest first; changes at one time keep the order given (the pump's record order), as a plain sort
        // doesn't promise.
        let ordered = changes.enumerated().sorted { ($0.element.date, $0.offset) < ($1.element.date, $1.offset) }
        for change in ordered.map(\.element) where change.date <= now {
            switch change.kind {
            case .basalRate:
                close(at: change.date)
                rate = change.unitsPerHour
                source = change.source
            case .suspended:
                guard suspendedSince == nil else { continue }
                close(at: change.date)
                suspendedSince = change.date
                stopReason = change.stopReason
            case .resumed:
                guard let from = suspendedSince else { continue }
                close(at: change.date)
                suspendedSince = nil
                if change.date > start { suspensions.append(max(from, start)...change.date) }
            }
        }
        close(at: now)
        if let from = suspendedSince { suspensions.append(max(from, start)...now) }
        self.steps = steps
        self.suspensions = suspensions
    }
}
