import Foundation

/// A condition the phone's alert pipeline is tracking, whether or not the user's notification settings
/// make it a notification. The alert engine is the one place these are judged; a reader outside the alert
/// path takes them from there rather than judging them again.
public enum AlertCondition: Sendable, Hashable {
    /// A notification the pump is showing.
    case pumpAlert(PumpAlert)
    /// The backup CGM reads urgently low while the pump's own CGM feed is unavailable.
    case urgentLowGlucose
    /// No fresh glucose from any source.
    case cgmDataLoss
    /// A bolus's outcome is unknown and nobody has confirmed it on the pump.
    case bolusResultUnknown
    /// The bolus record can't be read, so it may be hiding an unknown outcome.
    case bolusRecordUnreadable
    /// The pump hasn't been reachable since this time. Never set after a disconnect the user or the app
    /// asked for. How long counts as worth telling is the reader's to decide.
    case pumpUnreachable(since: Date)
    /// The link keeps dropping before it holds.
    case pumpConnectionUnstable
    /// Tonight's bedtime check found something to do before bed, not yet dealt with. Held whether or not the
    /// bedtime notification is on, so the lights can show it when the phone stays quiet.
    case bedtimeCheck
}

/// What the phone knows at one moment, for readers outside the alert and dose paths (the Hue lights). It
/// is handed to them and never waited on, and nothing a reader does reaches back into the app.
public struct PhoneStatus: Sendable, Hashable {
    /// The reading the dashboard shows (the pump's, or the backup source's while the pump's is stale),
    /// with its measurement time. A reader judges its freshness with `freshness`, never shows it as current
    /// past that.
    public var glucose: Observed<PumpGlucose>?
    public var freshness: FreshnessThresholds
    /// Everything the alert pipeline is tracking, whatever the user's notification settings.
    public var conditions: [AlertCondition]
    public var now: Date

    public init(
        glucose: Observed<PumpGlucose>?, freshness: FreshnessThresholds, conditions: [AlertCondition], now: Date
    ) {
        self.glucose = glucose
        self.freshness = freshness
        self.conditions = conditions
        self.now = now
    }
}
