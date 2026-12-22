import Foundation

// The fixed vocabularies of the contract. Each raw value is a wire token, so renaming a case is a protocol
// change. A remote that meets a token it doesn't know shows it generically rather than failing the message.

/// The phone's link to the pump.
public enum PumpLinkToken: String, Sendable, Hashable, CaseIterable {
    case disconnected, scanning, connecting, authenticating, connected
}

/// The direction the CGM reported. Never inferred.
public enum TrendToken: String, Sendable, Hashable, CaseIterable {
    case flat, up, upUp = "upup", rising = "up45", down, downDown = "downdown", falling = "down45"
}

/// Why the pump says its CGM reading shouldn't correct a dose by itself: the remote doses carbs only from
/// it, as the phone does. Absent: it may correct one.
public enum GlucoseCautionToken: String, Sendable, Hashable, CaseIterable {
    /// The pump's reading is LOW or HIGH, outside what the CGM measures.
    case low, high
    /// The pump shows a sensor state (warming up, replace sensor ...) in place of the number.
    case sensor
    /// The CGM says to check BG.
    case checkBG = "checkbg"
    /// The pump's calculator doesn't allow its reading to fill in a correction.
    case autoFillOff = "autofilloff"
    /// The pump's CGM state hasn't been read, so it can't be checked yet.
    case notRead = "notread"
    /// The pump never reports its CGM's state, so its reading never corrects a dose. This phone no longer
    /// sends it (a Mobi's state comes from its calculator snapshot); the token stays so a watch still reads
    /// a status from a phone that does.
    case notReported = "notreported"
}

public enum SeverityToken: String, Sendable, Hashable, CaseIterable {
    case info, warning, critical
}

/// How the watch announces an alert. The phone decides; the watch follows, capped at vibration. An alert
/// the user turned off on the phone isn't sent at all.
public enum WatchIntentToken: String, Sendable, Hashable, CaseIterable {
    /// Shown, without vibration.
    case quiet
    /// Shown, with vibration.
    case alert
}

/// The pump's Control-IQ activity.
public enum ActivityToken: String, Sendable, Hashable, CaseIterable {
    case normal, sleep, exercise
}

/// Why a remote can't start a bolus right now.
public enum BolusBlockToken: String, Sendable, Hashable, CaseIterable {
    case pumpNotConnected
    case bolusInProgress
    case cartridgeNotReady
    /// Remotes are read-only.
    case readOnly
    /// Bolusing from this watch is turned off on the phone.
    case watchBolusOff
    /// The connected pump can't take a dose from this app.
    case pumpCannotBolus
    /// An earlier bolus's outcome is unknown; it's settled from pump history or by confirming on the pump.
    case outcomeUnknown
    /// The phone can't record a bolus safely (its ledger can't be read or written).
    case deliveryLocked
    /// The connected pump takes a bolus from the phone only, not from a remote, in this build.
    case remoteBolusNotOffered
}

public enum BolusModeToken: String, Sendable, Hashable, CaseIterable {
    /// Carbs through the calculator.
    case carbs
    /// Units the user dials.
    case units
}

/// Something about the pump the user confirms before a remote dose goes. A refused `bolusOutcome` names the
/// ones to ask (`confirm`); the new request the user sends from them names the ones they went on from
/// (`confirmed`).
public enum ConfirmationToken: String, Sendable, Hashable, CaseIterable {
    /// The pump says too many boluses were asked for in a short time.
    case tooManyBoluses
    /// This dose and the last hour's boluses come to more than the max hourly bolus.
    case maxHourlyBolus
    /// The pump's count of the last hour's boluses couldn't be read for this dose, so neither the max hourly
    /// bolus nor too many boluses can be checked. Never answered by `maxHourlyBolus`.
    case bolusLimitsNotChecked
    /// The dose is more than the insulin left, or little is left.
    case lowInsulin
}

public enum GlucoseUnitToken: String, Sendable, Hashable, CaseIterable {
    case mgdl, mmol
}

/// Tia mode's way with an even carb amount: a gram down or a gram up.
public enum OddCarbsToken: String, Sendable, Hashable, CaseIterable {
    case down, up
}

/// How the watch's chart draws its readings: a dot each, or a line through them.
public enum PlotStyleToken: String, Sendable, Hashable, CaseIterable {
    case dots, line
}

public enum ScreenToken: String, Sendable, Hashable, CaseIterable {
    case glance, glucose, clock, bolusOnly = "bolusonly", alerts, history, details
}

public enum DetailToken: String, Sendable, Hashable, CaseIterable {
    case iob, reservoir, battery, cgm, lastBolus, carbRatio, isf, target, maxBolus, maxBasal
    /// When Control-IQ last auto-corrected; the row is left out while none is known.
    case autoCorrection
    /// When the CGM sensor started and was last calibrated; each row is left out while its time is unknown.
    case sensorStarted, lastCalibration
    /// The count of open alerts, and the remote app's version. A remote from before `detailRows` always shows them,
    /// last, and refuses a config whose `details` names them.
    case alerts, version

    static let alwaysShownBefore: [DetailToken] = [.alerts, .version]
}

/// What the watch can put in its three assignable complications.
public enum ComplicationSlotToken: String, Sendable, Hashable, CaseIterable {
    case iob, reservoir, battery, basal
}

/// Where a bolus request stands, as the watch is told.
public enum OutcomeToken: String, Sendable, Hashable, CaseIterable {
    /// The phone has the request and is working on it; nothing that delivers has been sent.
    case received
    /// The pump granted permission; delivery is about to start.
    case accepted
    case delivering
    /// All of it went in.
    case delivered
    /// Less than requested went in: cancelled, stopped by an alarm, or interrupted.
    case stopped
    /// The pump refused. Nothing was delivered.
    case refused
    /// Nothing was delivered, for a reason the phone knows for certain (including the phone's own checks).
    case failed
    /// The phone lost track after something that could deliver was sent. It may have delivered; it's
    /// settled from pump history.
    case unknown

    /// No later message for this request can change it, except `unknown`, which pump history settles.
    public var isFinal: Bool {
        switch self {
        case .delivered, .stopped, .refused, .failed: return true
        case .received, .accepted, .delivering, .unknown: return false
        }
    }

    /// Whether a message saying `next` may replace one saying `self`. A late or duplicated message can't
    /// take a request back to an earlier state or rewrite a settled one. The watch applies the same table.
    public func canMove(to next: OutcomeToken) -> Bool {
        switch (self, next) {
        case (.received, .accepted), (.received, .delivering), (.received, .delivered), (.received, .stopped),
            (.received, .refused), (.received, .failed), (.received, .unknown):
            return true
        case (.accepted, .delivering), (.accepted, .delivered), (.accepted, .stopped), (.accepted, .refused),
            (.accepted, .failed), (.accepted, .unknown):
            return true
        case (.delivering, .delivered), (.delivering, .stopped), (.delivering, .unknown):
            return true
        case (.unknown, .delivered), (.unknown, .stopped), (.unknown, .failed):
            return true
        default:
            return false
        }
    }
}

/// What a remote may offer on a phone alert, and what it answers with in `alertAction`. None doses.
public enum AlertActionToken: String, Sendable, Hashable, CaseIterable {
    /// The remote opens its own bolus entry, empty or with the phone's pre-fill, and confirms there as always.
    /// The phone withdraws the alert everywhere.
    case bolus
    /// The alert is set aside: the phone withdraws it everywhere.
    case dismiss
    /// The user has seen an alert that repeats until acknowledged: the phone stops its repeat and its alarm.
    /// The alert stays listed while it holds.
    case acknowledge
}

/// Why the phone sent no review of the unknown outcomes a remote asked for.
public enum UnknownReviewProblemToken: String, Sendable, Hashable, CaseIterable {
    /// The pump has its own screen: its unknown outcomes are checked there, not cleared from a remote.
    case checkOnPump
    /// No unknown outcome is blocking a bolus.
    case nothingToReview
    /// The pump's last bolus and IOB couldn't be read just now.
    case pumpNotRead
    /// More unknown outcomes than a remote's review lists: they're reviewed in faBolus on the phone.
    case reviewOnPhone
    /// The pump names one of them as still running: nothing is cleared until it ends, and the remote offers its
    /// Cancel, which is never gated.
    case bolusRunning
}

/// The phone's answer to a remote's clear of the unknown outcomes it reviewed.
public enum ClearUnknownResultToken: String, Sendable, Hashable, CaseIterable {
    /// They no longer block a bolus. Each stays unknown, for the pump's records to settle later.
    case cleared
    /// Nothing was cleared: the review's reading of the pump is over two minutes old, or the phone no
    /// longer holds that review. The remote asks for a new one.
    case stale
    /// Nothing was cleared: the pump isn't one whose unknown outcomes are cleared from an app.
    case refused
}

/// The result of a dismiss from the watch.
public enum DismissResultToken: String, Sendable, Hashable, CaseIterable {
    /// The pump confirmed it. The only result that lets the watch stop showing the alert before the next
    /// status.
    case cleared
    /// The pump refused.
    case refused
    /// No confirmed answer; the alert stays.
    case unconfirmed
    /// This pump can't dismiss it remotely.
    case unsupported
    /// The phone no longer has that alert.
    case notFound
}
