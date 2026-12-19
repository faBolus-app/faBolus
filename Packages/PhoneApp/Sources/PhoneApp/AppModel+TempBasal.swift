import Foundation
import faBolusCore

/// What the Temp Rate screen shows before a start: the covered stretches of the profile, the percent the screen
/// keeps, and what it says about it.
public struct TempBasalPlan: Sendable, Hashable {
    public let percent: Int
    public let minutes: Int
    public let adjustment: TempBasal.Adjustment
    public let stretches: [TempBasal.AffectedSegment]
    /// What the screen says about the percent, if anything.
    public let note: String?
    /// Start may be pressed.
    public let canStart: Bool
}

/// How a temp rate write went: the outcome, and faBolus's words for it.
public struct TempBasalResult: Sendable, Hashable {
    public let outcome: PumpWriteOutcome
    public let message: String
    public var succeeded: Bool { outcome == .accepted }

    public init(outcome: PumpWriteOutcome, message: String) {
        self.outcome = outcome
        self.message = message
    }
}

extension TempBasal.Adjustment {
    /// The percent the plan keeps may be started: something other than 100 fits.
    public var fits: Bool {
        switch self {
        case .none, .zero, .raisedToLowest, .loweredToLimit: return true
        case .noPercentFits, .otherSideOfHundred: return false
        }
    }
}

/// A temp rate write sent from the phone: when it went, and once answered, when, and when the session's
/// read-back after it came in (nil when it didn't).
public struct TempBasalWrite: Sendable, Hashable {
    public let sentAt: Date
    public var answeredAt: Date?
    public var readBackAt: Date?
    public var answered: Bool { answeredAt != nil }
}

/// The temp rate as the pump reports it, from reads recent enough to show as current.
public enum TempRateState: Sendable, Hashable {
    case running(PumpTempRate)
    /// The basal's flags, read lately, show a temp rate, but its percent hasn't been read since (the pump left
    /// the read unanswered, or it is held while a bolus is followed). It can be ended, not started: the app is
    /// the only way to end one on a pump with no screen. `last` is the last one read, to show marked as old.
    case runningRateNotRead(last: PumpTempRate?)
    case none
    /// Not read, or read too long ago. `last` is the last one read, to show marked as old.
    case unknown(last: PumpTempRate?)
}

// MARK: - Temp rate and the Actions tab

extension AppModel {
    /// The Actions tab shows: a paired pump whose display is the phone, as Tandem's Mobi app has one. Never a
    /// t:slim, whose actions are on its own screen.
    public var offersActionsTab: Bool { showsPumpStateCard }

    /// A temp rate is set and stopped from the phone: a pump managed that way. Never a t:slim.
    public var offersTempBasal: Bool {
        pairing != nil && display.capabilities.managementActions.contains(.tempBasal)
    }

    /// The temp rate from fresh reads: the basal's flags say whether one runs, and the temp rate's own read,
    /// once those flags show one, its percent. Anything older than the status window is unknown, never current.
    public var tempRateState: TempRateState {
        let window = freshness.pumpStatusStaleAfter
        let last = pump.tempRate?.value ?? nil
        guard let basal = pump.basalDeliveryState?.valueIfFresh(within: window, now: now) else {
            return .unknown(last: last)
        }
        guard case .tempRate = basal else { return .none }
        guard let read = pump.tempRate?.valueIfFresh(within: window, now: now), let rate = read else {
            return .runningRateNotRead(last: last)
        }
        return .running(rate)
    }

    /// Fresh flags show a temp rate running, its percent read or not.
    public var tempRateRuns: Bool {
        switch tempRateState {
        case .running, .runningRateNotRead: return true
        case .none, .unknown: return false
        }
    }

    /// The temp rate running, from fresh reads; nil when none runs or it isn't known.
    public var runningTempRate: PumpTempRate? {
        if case .running(let rate) = tempRateState { return rate }
        return nil
    }

    /// The last temp rate write is answered and a read after it shows what the pump runs: the session's own
    /// read-back once this copy of the state has caught up with it, or else a later read.
    public var tempBasalWriteSettled: Bool {
        guard let write = tempBasalWrite else { return true }
        guard let answeredAt = write.answeredAt, let basal = pump.basalDeliveryState else { return false }
        func after(_ received: Date?) -> Bool {
            guard let received else { return false }
            return write.readBackAt.map { received >= $0 } ?? (received > answeredAt)
        }
        guard after(basal.receivedAt) else { return false }
        switch tempRateState {
        case .unknown: return false
        // Flags read after the write settle whether one runs. A percent the pump hasn't answered with since
        // keeps Start closed on its own, and mustn't keep End closed too.
        case .none, .runningRateNotRead: return true
        case .running: return after(pump.tempRate?.receivedAt)
        }
    }

    /// A bolus is going or may be: an untested write waits behind it, so a temp rate pressed now could reach the
    /// pump hours later.
    var bolusHoldsTempBasal: Bool {
        if case .inProgress = display.bolusState?.value { return true }
        if latestOutcome?.outcome.isInFlight == true { return true }
        return !cancellableBoluses.isEmpty
    }

    private var pumpMalfunctioning: Bool { (pump.alerts?.value ?? []).contains(where: \.isMalfunction) }

    /// The Temp Rate entry may be opened, as Tandem's Mobi app enables its card: connected, no malfunction, the
    /// active profile read, and insulin running or a temp rate already on (to stop it).
    public var canOpenTempBasal: Bool {
        offersTempBasal && pump.link == .connected && pump.profile != nil && !pumpMalfunctioning
            && (!insulinStopped || tempRateRuns)
    }

    /// The open Temp Rate screen closes itself: the profile is gone or the pump reports a malfunction. Insulin
    /// stopping doesn't close it, so an end's result made while stopped stays shown.
    public var tempBasalScreenMustClose: Bool {
        offersTempBasal && pump.link == .connected && (pump.profile == nil || pumpMalfunctioning)
    }

    /// Why a temp rate can't be started or stopped now, with the screen open; nil when it can.
    public var tempBasalWriteClosed: String? {
        if !canOpenTempBasal {
            if pump.profile == nil { return TempBasalCopy.needsProfile }
            if pumpMalfunctioning { return TempBasalCopy.malfunction }
            if insulinStopped { return TempBasalCopy.resumeFirst }
            return TempBasalCopy.closed
        }
        // Read-only mode closes both, saying so, rather than letting a press read as the pump's refusal.
        if let denied = AccessPolicy.evaluate(.setTempBasal, surface: .phoneUI, context: access).reason {
            return denied.userMessage
        }
        if !tempBasalWriteSettled { return TempBasalCopy.waitingForPump }
        if bolusHoldsTempBasal { return TempBasalCopy.bolusGoing }
        if case .unknown = tempRateState { return TempBasalCopy.notKnown }
        return nil
    }

    /// Start may be pressed: the screen's checks pass and no temp rate runs.
    public var canStartTempBasal: Bool { tempBasalWriteClosed == nil && tempRateState == .none && !insulinStopped }

    /// Stop may be pressed: the screen's checks pass and fresh flags show a temp rate, even one whose percent
    /// hasn't been read: the pump says one runs, and nothing else can end it.
    public var canStopTempBasal: Bool { tempBasalWriteClosed == nil && tempRateRuns }

    /// The plan for a temp rate of `percent` for `minutes` from now: the active profile's stretches it covers,
    /// by the pump's clock (the phone's local time until the pump's is read), and the percent kept between the
    /// pump's lowest basal and its basal limit over all of them.
    public func tempBasalPlan(percent: Int, minutes: Int) -> TempBasalPlan {
        guard let profile = pump.profile?.value else {
            return TempBasalPlan(
                percent: percent, minutes: minutes, adjustment: .none, stretches: [], note: TempBasalCopy.needsProfile,
                canStart: false)
        }
        let start = pumpDisplay(now: now).pumpMinuteOfDay ?? phoneMinuteOfDay
        // A limit read too long ago isn't trusted: Start waits for a fresh one rather than send a percent nothing
        // checked against it.
        let limit = pump.maxBasalUnitsPerHour?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
        let asked = TempBasal.affectedSegments(
            profile.segments, startMinute: start, minutes: minutes, percent: percent)
        let adjusted = TempBasal.adjust(percent: percent, over: asked, basalLimitUnitsPerHour: limit)
        let stretches =
            adjusted.percent == percent
            ? asked
            : TempBasal.affectedSegments(
                profile.segments, startMinute: start, minutes: minutes, percent: adjusted.percent)
        guard limit != nil else {
            return TempBasalPlan(
                percent: percent, minutes: minutes, adjustment: .none, stretches: asked,
                note: TempBasalCopy.limitNotRead, canStart: false)
        }
        let note: String? =
            switch adjusted.adjustment {
            case .none: nil
            case .zero: TempBasalCopy.zero
            case .raisedToLowest: TempBasalCopy.raised(to: adjusted.percent)
            case .loweredToLimit: limit.map { TempBasalCopy.lowered(to: adjusted.percent, limitUnitsPerHour: $0) }
            case .noPercentFits: TempBasalCopy.noPercentFits
            case .otherSideOfHundred(let onlyLower): TempBasalCopy.otherSideOfHundred(onlyLower: onlyLower)
            }
        return TempBasalPlan(
            percent: adjusted.percent, minutes: minutes, adjustment: adjusted.adjustment, stretches: stretches,
            note: note,
            canStart: adjusted.adjustment.fits
                && TempBasal.canStart(percent: adjusted.percent, minutes: minutes))
    }

    private var phoneMinuteOfDay: Int {
        let parts = Calendar.current.dateComponents(in: environment.sessionConfiguration.timeZone(), from: now)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Starts a temp rate, only one the plan keeps as asked (the screen shows a changed percent before Start), and
    /// only while the screen's checks pass on the state as it is now.
    public func startTempBasal(percent: Int, minutes: Int) async -> TempBasalResult {
        guard canStartTempBasal else {
            return TempBasalResult(outcome: .notSent, message: tempBasalWriteClosed ?? TempBasalCopy.notStarted(nil))
        }
        let plan = tempBasalPlan(percent: percent, minutes: minutes)
        // The time covered may have moved on since the screen drew it: say why rather than refuse silently.
        guard plan.canStart, plan.percent == percent else {
            return TempBasalResult(outcome: .notSent, message: plan.note ?? TempBasalCopy.notStarted(nil))
        }
        guard AccessPolicy.evaluate(.setTempBasal, surface: .phoneUI, context: access).allowed else {
            return TempBasalResult(outcome: .notSent, message: TempBasalCopy.notStarted(nil))
        }
        let sentAt = now
        tempBasalWrite = TempBasalWrite(sentAt: sentAt)
        let start = await session.setTempBasal(percent: percent, minutes: minutes)
        await settleTempBasalWrite(sentAt: sentAt, outcome: start.outcome)
        switch start.outcome {
        case .accepted:
            return TempBasalResult(
                outcome: .accepted, message: TempBasalCopy.started(percent: percent, minutes: minutes))
        case .unconfirmed: return TempBasalResult(outcome: .unconfirmed, message: TempBasalCopy.unconfirmed)
        case .refused: return TempBasalResult(outcome: .refused, message: TempBasalCopy.notStarted(start.refusal))
        // The session's own checks held it back (a bolus it follows, another write): say why when it's known.
        case .notSent:
            return TempBasalResult(outcome: .notSent, message: tempBasalWriteClosed ?? TempBasalCopy.notSentBusy)
        }
    }

    /// Stops the running temp rate, only while the screen's checks pass on the state as it is now.
    public func stopTempBasal() async -> TempBasalResult {
        guard canStopTempBasal,
            AccessPolicy.evaluate(.stopTempBasal, surface: .phoneUI, context: access).allowed
        else { return TempBasalResult(outcome: .notSent, message: tempBasalWriteClosed ?? TempBasalCopy.notStopped) }
        let sentAt = now
        tempBasalWrite = TempBasalWrite(sentAt: sentAt)
        let outcome = await session.stopTempBasal()
        await settleTempBasalWrite(sentAt: sentAt, outcome: outcome)
        switch outcome {
        case .accepted: return TempBasalResult(outcome: .accepted, message: TempBasalCopy.stopped)
        case .unconfirmed: return TempBasalResult(outcome: .unconfirmed, message: TempBasalCopy.unconfirmed)
        case .refused: return TempBasalResult(outcome: .refused, message: TempBasalCopy.notStopped)
        case .notSent:
            return TempBasalResult(outcome: .notSent, message: tempBasalWriteClosed ?? TempBasalCopy.notSentBusy)
        }
    }

    /// A write that reached the pump, or may have, holds the next one until a read after it; one that surely
    /// didn't (refused, or never sent) holds nothing.
    private func settleTempBasalWrite(sentAt: Date, outcome: PumpWriteOutcome) async {
        let readBackAt = await session.tempRateReadBackAt
        guard tempBasalWrite?.sentAt == sentAt else { return }
        switch outcome {
        case .accepted, .unconfirmed:
            tempBasalWrite?.answeredAt = now
            tempBasalWrite?.readBackAt = readBackAt
        case .refused, .notSent: tempBasalWrite = nil
        }
    }
}
