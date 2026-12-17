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

/// How a temp rate write went, in faBolus's words.
public struct TempBasalResult: Sendable, Hashable {
    public let succeeded: Bool
    public let message: String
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

    /// The temp rate running, as the pump last reported it.
    public var runningTempRate: PumpTempRate? { pump.tempRate?.value ?? nil }

    /// The Temp Rate entry may be opened, as Tandem's Mobi app enables its card: connected, no malfunction, the
    /// active profile read, and insulin running or a temp rate already on (to stop it).
    public var canOpenTempBasal: Bool {
        offersTempBasal && pump.link == .connected && pump.profile != nil
            && !(pump.alerts?.value ?? []).contains(where: \.isMalfunction)
            && (!insulinStopped || runningTempRate != nil)
    }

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
        // A limit read too long ago isn't trusted to cap the percent; the pump enforces its own.
        let limit = pump.maxBasalUnitsPerHour?.valueIfFresh(within: freshness.settingsStatusStaleAfter, now: now)
        let asked = TempBasal.affectedSegments(profile.segments, startMinute: start, minutes: minutes, percent: percent)
        let adjusted = TempBasal.adjust(percent: percent, over: asked, basalLimitUnitsPerHour: limit)
        let stretches =
            adjusted.percent == percent
            ? asked
            : TempBasal.affectedSegments(
                profile.segments, startMinute: start, minutes: minutes, percent: adjusted.percent)
        let note: String? =
            switch adjusted.adjustment {
            case .none: nil
            case .zero: TempBasalCopy.zero
            case .raisedToLowest: TempBasalCopy.raised(to: adjusted.percent)
            case .loweredToLimit: limit.map { TempBasalCopy.lowered(to: adjusted.percent, limitUnitsPerHour: $0) }
            case .noPercentFits: TempBasalCopy.noPercentFits
            }
        return TempBasalPlan(
            percent: adjusted.percent, minutes: minutes, adjustment: adjusted.adjustment, stretches: stretches,
            note: note,
            canStart: adjusted.adjustment != .noPercentFits
                && TempBasal.canStart(percent: adjusted.percent, minutes: minutes))
    }

    private var phoneMinuteOfDay: Int {
        let parts = Calendar.current.dateComponents(in: environment.sessionConfiguration.timeZone(), from: now)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// Starts a temp rate, only one the plan keeps as asked (the screen shows a changed percent before Start).
    public func startTempBasal(percent: Int, minutes: Int) async -> TempBasalResult {
        let plan = tempBasalPlan(percent: percent, minutes: minutes)
        // The time covered may have moved on since the screen drew it: say why rather than refuse silently.
        guard plan.canStart, plan.percent == percent else {
            return TempBasalResult(succeeded: false, message: plan.note ?? TempBasalCopy.notStarted(nil))
        }
        guard AccessPolicy.evaluate(.setTempBasal, surface: .phoneUI, context: access).allowed else {
            return TempBasalResult(succeeded: false, message: TempBasalCopy.notStarted(nil))
        }
        let start = await session.setTempBasal(percent: percent, minutes: minutes)
        switch start.outcome {
        case .accepted:
            return TempBasalResult(
                succeeded: true, message: TempBasalCopy.started(percent: percent, minutes: minutes))
        case .unconfirmed: return TempBasalResult(succeeded: false, message: TempBasalCopy.unconfirmed)
        case .refused, .notSent:
            return TempBasalResult(succeeded: false, message: TempBasalCopy.notStarted(start.refusal))
        }
    }

    /// Stops the running temp rate.
    public func stopTempBasal() async -> TempBasalResult {
        guard AccessPolicy.evaluate(.stopTempBasal, surface: .phoneUI, context: access).allowed else {
            return TempBasalResult(succeeded: false, message: TempBasalCopy.notStopped)
        }
        switch await session.stopTempBasal() {
        case .accepted: return TempBasalResult(succeeded: true, message: TempBasalCopy.stopped)
        case .unconfirmed: return TempBasalResult(succeeded: false, message: TempBasalCopy.unconfirmed)
        case .refused, .notSent: return TempBasalResult(succeeded: false, message: TempBasalCopy.notStopped)
        }
    }
}
