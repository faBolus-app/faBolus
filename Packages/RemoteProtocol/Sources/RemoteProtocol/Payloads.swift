import Foundation

/// Glucose history, sent only when the watch asks: the whole chart, or only what it missed. Oldest first, at most
/// `WireLimits.maxHistoryPoints`. On the wire a point is one number, its seconds after the first one's time and its
/// reading, so a chart is half the size it would be as two lists: it's the largest message there is.
public struct HistoryPayload: Sendable, Hashable {
    public struct Point: Sendable, Hashable {
        public var at: Int
        public var mgdl: Int
        public init(at: Int, mgdl: Int) {
            self.at = at
            self.mgdl = mgdl
        }
    }
    /// What a point's seconds are multiplied by, to leave room for its reading below.
    static let pack = 1024

    public var sentAt: Int
    public var points: [Point]
    /// The points are only those after this time, to go beside what the watch holds; `nil` for the whole chart.
    public var after: Int?
    public init(sentAt: Int, points: [Point], after: Int? = nil) {
        self.sentAt = sentAt
        self.points = points
        self.after = after
    }

    /// The newest `maxHistoryPoints`, oldest first, one per second (the last given wins): what fits the
    /// watch's chart and memory, and what the decoder accepts.
    public static func newest(_ points: [Point], sentAt: Int) -> HistoryPayload {
        var byTime: [Int: Point] = [:]
        for point in points where WireLimits.epochs.contains(point.at) && WireLimits.glucose.contains(point.mgdl) {
            byTime[point.at] = point
        }
        let sorted = byTime.values.sorted { $0.at < $1.at }
        return HistoryPayload(sentAt: sentAt, points: Array(sorted.suffix(WireLimits.maxHistoryPoints)))
    }

    var wire: WireValue {
        var w = FieldWriter()
        let base = points.first?.at ?? sentAt
        w.set("sentAt", sentAt)
        w.set("base", base)
        w.set("points", ints: points.map { ($0.at - base) * Self.pack + $0.mgdl })
        w.set("after", after)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        sentAt = try r.int("sentAt", in: epochRange)
        after = try r.optionalInt("after", in: epochRange)
        let base = try r.int("base", in: epochRange)
        let packed = try r.intArray("points", maxCount: WireLimits.maxHistoryPoints, in: 0...Int(Int32.max))
        points = packed.map { Point(at: base + $0 / Self.pack, mgdl: $0 % Self.pack) }
        guard points.allSatisfy({ epochRange.contains($0.at) && glucoseRange.contains($0.mgdl) }),
            zip(points, points.dropFirst()).allSatisfy({ $0.at < $1.at })
        else { throw .outOfRange(field: "payload.points") }
    }
}

/// The watch asks for a status. It names what it holds, so the phone can resend what it missed.
public struct PollPayload: Sendable, Hashable {
    /// The config revision the watch holds; `nil` when it has none (first launch, or its storage was wiped).
    public var configRevision: String?
    /// The bolus request the watch is waiting on, so its outcome is sent again if a message was lost.
    public var awaitingRequestId: String?
    /// The watch wants the glucose history.
    public var wantsHistory: Bool
    /// It holds the chart up to this time, and needs only what came after; `nil` asks for all of it.
    public var historyAfter: Int?
    /// The watch's bolus screen is opening: read the CGM now rather than wait for the next reading.
    public var freshGlucose: Bool
    /// The watch app's version, for diagnostics.
    public var appVersion: String
    /// The user acted on the watch on purpose since its last poll: opened the app, tapped it or pressed a
    /// button. Staying open and refreshing never set it. The phone counts it as an interaction with a pump
    /// that tracks one.
    public var userActed: Bool
    /// The watch app handles a pump with no screen of its own: its words point to faBolus, and it reviews and
    /// clears an unknown outcome itself. A watch that doesn't say so is shown such a pump as bolused from the
    /// phone only (`remoteBolusNotOffered`). Absent is false.
    public var noScreenPump: Bool
    public init(
        configRevision: String?, awaitingRequestId: String?, wantsHistory: Bool, freshGlucose: Bool,
        appVersion: String, userActed: Bool = false, noScreenPump: Bool = false, historyAfter: Int? = nil
    ) {
        self.historyAfter = historyAfter
        self.noScreenPump = noScreenPump
        self.configRevision = configRevision
        self.awaitingRequestId = awaitingRequestId
        self.wantsHistory = wantsHistory
        self.freshGlucose = freshGlucose
        self.appVersion = appVersion
        self.userActed = userActed
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("configRevision", configRevision)
        w.set("awaiting", awaitingRequestId)
        w.set("history", wantsHistory)
        w.set("historyAfter", historyAfter)
        w.set("freshGlucose", freshGlucose)
        w.set("appVersion", appVersion)
        // Absent when false, so a poll reads the same to a phone from before it.
        w.set("userActed", userActed ? true : nil)
        w.set("noScreenPump", noScreenPump ? true : nil)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        configRevision = try r.optionalId("configRevision")
        awaitingRequestId = try r.optionalId("awaiting")
        wantsHistory = try r.bool("history")
        historyAfter = try r.optionalInt("historyAfter", in: epochRange)
        freshGlucose = try r.bool("freshGlucose")
        appVersion = try r.string("appVersion", maxLength: WireLimits.maxIdLength)
        userActed = try r.optionalBool("userActed") ?? false
        noScreenPump = try r.optionalBool("noScreenPump") ?? false
    }
}

/// A bolus the user confirmed on the watch. The phone checks it, recomputes a calculator dose, and is the
/// authority.
public struct BolusRequestPayload: Sendable, Hashable {
    public enum Amount: Sendable, Hashable {
        /// Units the user dialed, delivered as sent.
        case units(milliunits: Int)
        /// Carbs (zero for a correction only) through the calculator, with the watch's own estimate, which
        /// the phone's recompute must match.
        case calculator(carbsGrams: Int, estimateMilliunits: Int)
        /// With carbs off on the pump: the food entry is insulin units, through the calculator as carbs are,
        /// and no carbs go with the bolus.
        case insulinCalculator(foodMilliunits: Int, estimateMilliunits: Int)
    }
    /// The watch's ID for this request. A resend uses the same ID and gets the same outcome.
    public var requestId: String
    /// When the user confirmed it, by the watch's clock. The phone refuses a request older than two
    /// minutes.
    public var sentAt: Int
    public var amount: Amount
    /// The glucose the estimate used, when it used one.
    public var glucoseMgdl: Int?
    /// The user chose, for this attempt, to correct from a stale reading.
    public var includeStaleGlucose: Bool
    /// The confirmations the user went on from, from an earlier request's refused outcome. Absent is none.
    public var confirmed: [ConfirmationToken]
    /// The user chose carbs only when asked whether to correct from the reading (70 mg/dL or more), which
    /// `glucoseMgdl` names. Absent is false.
    public var declineCorrection: Bool
    /// Spread the food's insulin as an extended bolus, with the split the user confirmed. `nil` (absent):
    /// all of it now.
    public var extended: ExtendedRequest?
    /// The watch app handles a pump with no screen of its own (as `PollPayload.noScreenPump`). A request without
    /// it is refused on such a pump, so an older app never boluses one it can't follow. Absent is false.
    public var noScreenPump: Bool

    public init(
        requestId: String, sentAt: Int, amount: Amount, glucoseMgdl: Int?, includeStaleGlucose: Bool,
        confirmed: [ConfirmationToken] = [], declineCorrection: Bool = false, extended: ExtendedRequest? = nil,
        noScreenPump: Bool = false
    ) {
        self.noScreenPump = noScreenPump
        self.requestId = requestId
        self.sentAt = sentAt
        self.amount = amount
        self.glucoseMgdl = glucoseMgdl
        self.includeStaleGlucose = includeStaleGlucose
        self.confirmed = confirmed
        self.declineCorrection = declineCorrection
        self.extended = extended
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("sentAt", sentAt)
        switch amount {
        case .units(let mU):
            w.set("mode", BolusModeToken.units.rawValue)
            w.set("mU", mU)
        case .calculator(let carbs, let estimate):
            w.set("mode", BolusModeToken.carbs.rawValue)
            w.set("carbsG", carbs)
            w.set("estimateMU", estimate)
        case .insulinCalculator(let food, let estimate):
            w.set("mode", BolusModeToken.carbs.rawValue)
            w.set("foodMU", food)
            w.set("estimateMU", estimate)
        }
        w.set("glucoseMgdl", glucoseMgdl)
        w.set("includeStaleGlucose", includeStaleGlucose)
        if !confirmed.isEmpty { w.set("confirmed", strings: confirmed.map(\.rawValue)) }
        if declineCorrection { w.set("declineCorrection", true) }
        w.set("extended", extended?.wire)
        if noScreenPump { w.set("noScreenPump", true) }
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        sentAt = try r.int("sentAt", in: epochRange)
        switch try r.token("mode", as: BolusModeToken.self) {
        case .units:
            amount = .units(milliunits: try r.int("mU", in: milliunitRange))
        case .carbs:
            // The calculator's food entry is grams (`carbsG`) or, with carbs off, units (`foodMU`): one of
            // the two, never both.
            let estimate = try r.int("estimateMU", in: milliunitRange)
            if let food = try r.optionalInt("foodMU", in: milliunitRange) {
                guard try r.optionalInt("carbsG", in: 0...WireLimits.maxCarbsGrams) == nil else {
                    throw .outOfRange(field: "payload.carbsG")
                }
                amount = .insulinCalculator(foodMilliunits: food, estimateMilliunits: estimate)
            } else {
                amount = .calculator(
                    carbsGrams: try r.int("carbsG", in: 0...WireLimits.maxCarbsGrams), estimateMilliunits: estimate)
            }
        }
        glucoseMgdl = try r.optionalInt("glucoseMgdl", in: glucoseRange)
        includeStaleGlucose = try r.bool("includeStaleGlucose")
        confirmed = try r.optionalTokenArray("confirmed", as: ConfirmationToken.self)
        declineCorrection = try r.optionalBool("declineCorrection") ?? false
        extended = try r.optionalObject("extended").map { e throws(DecodeError) in try ExtendedRequest(e) }
        noScreenPump = try r.optionalBool("noScreenPump") ?? false
    }
}

/// The extended bolus a remote asks for: the user's choice, and the split the remote showed for it, which
/// the phone's own split from its fresh reads must equal exactly, or the request is refused and the remote
/// shows the new split.
public struct ExtendedRequest: Sendable, Hashable {
    /// Percent of the food's insulin delivered now.
    public var nowPercent: Int
    /// How long the later part takes, seconds.
    public var durationSeconds: Int
    /// The split the user confirmed: delivered now (the correction too), and later.
    public var nowMilliunits: Int
    public var laterMilliunits: Int

    public init(nowPercent: Int, durationSeconds: Int, nowMilliunits: Int, laterMilliunits: Int) {
        self.nowPercent = nowPercent
        self.durationSeconds = durationSeconds
        self.nowMilliunits = nowMilliunits
        self.laterMilliunits = laterMilliunits
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("nowPercent", nowPercent)
        w.set("durationSec", durationSeconds)
        w.set("nowMU", nowMilliunits)
        w.set("laterMU", laterMilliunits)
        return w.value
    }

    init(_ r: FieldReader) throws(DecodeError) {
        nowPercent = try r.int("nowPercent", in: WireLimits.percent)
        durationSeconds = try r.int("durationSec", in: WireLimits.extendedSeconds)
        nowMilliunits = try r.int("nowMU", in: milliunitRange)
        laterMilliunits = try r.int("laterMU", in: milliunitRange)
    }
}

/// Where a bolus request stands. Sent on every move, and again whenever the watch's poll names the request.
public struct BolusOutcomePayload: Sendable, Hashable {
    public var requestId: String
    public var outcome: OutcomeToken
    public var requestedMilliunits: Int?
    /// What the pump says went in, when it has said.
    public var deliveredMilliunits: Int?
    /// Why, for a refusal or failure; shown to the user.
    public var message: String?
    /// For a request not delivered (`failed` or `refused`): what the user may confirm, on the remote, to send
    /// the dose again as a new request naming them. Absent is none.
    public var confirm: [ConfirmationToken]
    public var sentAt: Int

    public init(
        requestId: String, outcome: OutcomeToken, requestedMilliunits: Int?, deliveredMilliunits: Int?,
        message: String?, confirm: [ConfirmationToken] = [], sentAt: Int
    ) {
        self.requestId = requestId
        self.outcome = outcome
        self.requestedMilliunits = requestedMilliunits
        self.deliveredMilliunits = deliveredMilliunits
        self.message = message
        self.confirm = confirm
        self.sentAt = sentAt
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("outcome", outcome.rawValue)
        w.set("requestedMU", requestedMilliunits)
        w.set("deliveredMU", deliveredMilliunits)
        w.set("message", message)
        if !confirm.isEmpty { w.set("confirm", strings: confirm.map(\.rawValue)) }
        w.set("sentAt", sentAt)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        outcome = try r.token("outcome", as: OutcomeToken.self)
        requestedMilliunits = try r.optionalInt("requestedMU", in: milliunitRange)
        deliveredMilliunits = try r.optionalInt("deliveredMU", in: milliunitRange)
        message = try r.optionalString("message", maxLength: WireLimits.maxTextLength)
        confirm = try r.optionalTokenArray("confirm", as: ConfirmationToken.self)
        // Only a request that wasn't delivered can be confirmed and sent again.
        guard confirm.isEmpty || outcome == .failed || outcome == .refused else {
            throw .outOfRange(field: "payload.confirm")
        }
        sentAt = try r.int("sentAt", in: epochRange)
    }
}

/// Stop the bolus in progress. Never gated. The result arrives as the bolus's outcome and in the status.
public struct CancelPayload: Sendable, Hashable {
    public var requestId: String
    /// The bolus the watch means, when it started one; the phone cancels whatever the pump is delivering.
    public var bolusRequestId: String?
    public init(requestId: String, bolusRequestId: String?) {
        self.requestId = requestId
        self.bolusRequestId = bolusRequestId
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("bolusRequestId", bolusRequestId)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        bolusRequestId = try r.optionalId("bolusRequestId")
    }
}

/// Dismiss one alert on the pump. A resend uses the same request ID.
public struct DismissPayload: Sendable, Hashable {
    public var requestId: String
    public var alertId: String
    public init(requestId: String, alertId: String) {
        self.requestId = requestId
        self.alertId = alertId
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("alertId", alertId)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        alertId = try r.id("alertId")
    }
}

/// A remote answered one of a phone alert's actions (`AlertItem.actions`). There is no reply: the next status
/// no longer lists the alert once the phone has withdrawn it.
public struct AlertActionPayload: Sendable, Hashable {
    public var requestId: String
    public var alertId: String
    public var action: AlertActionToken
    public init(requestId: String, alertId: String, action: AlertActionToken) {
        self.requestId = requestId
        self.alertId = alertId
        self.action = action
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("alertId", alertId)
        w.set("action", action.rawValue)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        alertId = try r.id("alertId")
        action = try r.token("action", as: AlertActionToken.self)
    }
}

/// The answer to a dismiss. The status that follows is still the authority on which alerts are active.
public struct DismissResultPayload: Sendable, Hashable {
    public var requestId: String
    public var alertId: String
    public var result: DismissResultToken
    public init(requestId: String, alertId: String, result: DismissResultToken) {
        self.requestId = requestId
        self.alertId = alertId
        self.result = result
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("alertId", alertId)
        w.set("result", result.rawValue)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        alertId = try r.id("alertId")
        result = try r.token("result", as: DismissResultToken.self)
    }
}

/// The reply to a message from another protocol version: the two sides can't talk until one is updated.
public struct IncompatiblePayload: Sendable, Hashable {
    /// The version the other side sent.
    public var peerVersion: Int
    public init(peerVersion: Int) { self.peerVersion = peerVersion }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("peerVersion", peerVersion)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        peerVersion = try r.int("peerVersion", in: 0...1000)
    }
}

/// A remote asks to review the unknown outcomes blocking a bolus, on a pump with no screen of its own. The
/// phone reads the pump's last bolus and IOB now and answers with `unknownReview`. Nothing changes.
public struct ReviewUnknownPayload: Sendable, Hashable {
    public var requestId: String
    public init(requestId: String) { self.requestId = requestId }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
    }
}

/// The unknown outcomes blocking a bolus beside the pump's own record, read just now: what the user compares
/// before clearing the block (`clearUnknown`, naming this review's `requestId`). Or why there is none.
public struct UnknownReviewPayload: Sendable, Hashable {
    /// One bolus faBolus sent whose outcome is unknown.
    public struct Outcome: Sendable, Hashable {
        public var requestedMilliunits: Int
        /// When its outcome became unknown: when faBolus last heard of it.
        public var at: Int
        public init(requestedMilliunits: Int, at: Int) {
            self.requestedMilliunits = requestedMilliunits
            self.at = at
        }
    }

    /// The pump's last finished bolus.
    public struct PumpBolus: Sendable, Hashable {
        public var requestedMilliunits: Int
        public var deliveredMilliunits: Int
        /// When it started.
        public var at: Int
        public init(requestedMilliunits: Int, deliveredMilliunits: Int, at: Int) {
            self.requestedMilliunits = requestedMilliunits
            self.deliveredMilliunits = deliveredMilliunits
            self.at = at
        }

        var wire: WireValue {
            var o = FieldWriter()
            o.set("mU", requestedMilliunits)
            o.set("deliveredMU", deliveredMilliunits)
            o.set("at", at)
            return o.value
        }

        init(_ o: FieldReader) throws(DecodeError) {
            requestedMilliunits = try o.int("mU", in: milliunitRange)
            deliveredMilliunits = try o.int("deliveredMU", in: milliunitRange)
            at = try o.int("at", in: epochRange)
        }
    }

    /// What was read.
    public struct Review: Sendable, Hashable {
        /// When the pump was read, by the phone's clock. A clear is refused once this is over two minutes old.
        public var readAt: Int
        /// The unknown outcomes the clear would lift, oldest first.
        public var outcomes: [Outcome]
        /// The pump's last finished bolus; `nil` when it reports none.
        public var lastBolus: PumpBolus?
        /// The pump's last finished extended bolus's later part, `at` when it ended; `nil` when it reports none.
        public var lastExtended: PumpBolus?
        public var insulinOnBoardMilliunits: Int
        public init(
            readAt: Int, outcomes: [Outcome], lastBolus: PumpBolus?, lastExtended: PumpBolus? = nil,
            insulinOnBoardMilliunits: Int
        ) {
            self.readAt = readAt
            self.outcomes = outcomes
            self.lastBolus = lastBolus
            self.lastExtended = lastExtended
            self.insulinOnBoardMilliunits = insulinOnBoardMilliunits
        }
    }

    public enum Answer: Sendable, Hashable {
        case review(Review)
        case none(UnknownReviewProblemToken)
    }

    /// The `reviewUnknown` it answers.
    public var requestId: String
    public var answer: Answer
    public var sentAt: Int

    public init(requestId: String, answer: Answer, sentAt: Int) {
        self.requestId = requestId
        self.answer = answer
        self.sentAt = sentAt
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("sentAt", sentAt)
        switch answer {
        case .none(let problem):
            w.set("problem", problem.rawValue)
        case .review(let review):
            w.set("readAt", review.readAt)
            w.set(
                "outcomes",
                .array(
                    review.outcomes.map {
                        var o = FieldWriter()
                        o.set("mU", $0.requestedMilliunits)
                        o.set("at", $0.at)
                        return o.value
                    }))
            w.set("lastBolus", review.lastBolus?.wire)
            w.set("lastExtended", review.lastExtended?.wire)
            w.set("iobMU", review.insulinOnBoardMilliunits)
        }
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        sentAt = try r.int("sentAt", in: epochRange)
        // A problem or a review, never both.
        if let problem = try r.optionalToken("problem", as: UnknownReviewProblemToken.self) {
            guard !r.has("readAt"), !r.has("outcomes"), !r.has("lastBolus"), !r.has("lastExtended"), !r.has("iobMU")
            else {
                throw .outOfRange(field: "payload.problem")
            }
            answer = .none(problem)
            return
        }
        var outcomes: [Outcome] = []
        for (index, element) in try r.array("outcomes", maxCount: WireLimits.maxReviewOutcomes).enumerated() {
            let o = try FieldReader(element, path: "payload.outcomes[\(index)]")
            outcomes.append(
                Outcome(requestedMilliunits: try o.int("mU", in: milliunitRange), at: try o.int("at", in: epochRange)))
        }
        // A review lists what it clears: one with nothing in it would clear nothing the user saw.
        guard !outcomes.isEmpty else { throw .outOfRange(field: "payload.outcomes") }
        answer = .review(
            Review(
                readAt: try r.int("readAt", in: epochRange), outcomes: outcomes,
                lastBolus: try r.optionalObject("lastBolus").map { o throws(DecodeError) in try PumpBolus(o) },
                lastExtended: try r.optionalObject("lastExtended").map { o throws(DecodeError) in try PumpBolus(o) },
                insulinOnBoardMilliunits: try r.int("iobMU", in: milliunitRange)))
    }
}

/// The user cleared, on the remote, the unknown outcomes a review showed them. Never clears one the review
/// didn't list, and never on a reading of the pump over two minutes old.
public struct ClearUnknownPayload: Sendable, Hashable {
    public var requestId: String
    /// The `requestId` of the `reviewUnknown` whose review the user saw.
    public var reviewId: String
    public init(requestId: String, reviewId: String) {
        self.requestId = requestId
        self.reviewId = reviewId
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("reviewId", reviewId)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        reviewId = try r.id("reviewId")
    }
}

/// The answer to a `clearUnknown`. The status that follows says whether a bolus may start.
public struct ClearUnknownResultPayload: Sendable, Hashable {
    public var requestId: String
    public var result: ClearUnknownResultToken
    public var sentAt: Int
    public init(requestId: String, result: ClearUnknownResultToken, sentAt: Int) {
        self.requestId = requestId
        self.result = result
        self.sentAt = sentAt
    }

    var wire: WireValue {
        var w = FieldWriter()
        w.set("requestId", requestId)
        w.set("result", result.rawValue)
        w.set("sentAt", sentAt)
        return w.value
    }

    init(wire: WireValue) throws(DecodeError) {
        let r = try FieldReader(wire, path: "payload")
        requestId = try r.id("requestId")
        result = try r.token("result", as: ClearUnknownResultToken.self)
        sentAt = try r.int("sentAt", in: epochRange)
    }
}
