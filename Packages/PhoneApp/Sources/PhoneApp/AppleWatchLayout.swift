import RemoteHost
import faBolusCore

/// How the faBolus app on the Apple Watch is laid out: its own, apart from the Garmin's, as the two may be worn on
/// different days.
public struct AppleWatchLayout: Codable, Sendable, Equatable {
    /// The screens (`WatchScreen`), in swipe order.
    public var screens = ["glance", "alerts", "history", "details"]
    public var opensOn = "glance"
    /// What the bolus screen opens on.
    public var bolusMode = BolusEntryMode.carbs
    /// The Details rows (`DetailsField`), in order. Emptied, it stays empty.
    public var details = WatchPreferences().detailsOrder
    /// The spans a tap on the chart steps through.
    public var chartHours = AppSettings.watchChartRangeOptions
    /// The chart's own bounds; `nil` follows the iPhone's.
    public var plotFloor: Int?
    public var plotCeiling: Int?

    public init() {}

    /// Every screen but the clock: watchOS always shows the time, and an app can't be the watch face.
    public static let screenIDs = WatchScreen.allIDs.filter { $0 != WatchScreen.clock.rawValue }

    /// Only what this version knows, each once, and always a screen to open on.
    public var cleaned: AppleWatchLayout {
        let defaults = AppleWatchLayout()
        var out = self
        out.screens = AppSettings.restoreOrder(screens, allowed: Self.screenIDs, fallback: defaults.screens)
        if !out.screens.contains(opensOn) { out.opensOn = out.screens[0] }
        out.details = AppSettings.restoreOrder(
            details, allowed: DetailsField.watchIDs, fallback: defaults.details, mayBeEmpty: true)
        let hours = AppSettings.watchChartRangeOptions.filter(chartHours.contains)
        out.chartHours = hours.isEmpty ? defaults.chartHours : hours
        if let plotFloor, let plotCeiling {
            let plot = GlucosePlotScale.resolve(storedFloor: plotFloor, storedCeiling: plotCeiling)
            out.plotFloor = plot.floor
            out.plotCeiling = plot.ceiling
        }
        // Half a range is kept as it is: Settings sets one bound and then the other.
        return out
    }
}
