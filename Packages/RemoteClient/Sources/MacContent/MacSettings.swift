import Foundation
import Observation
import RemoteProtocol

/// The Mac app's own settings: how it lays out what the phone sends. Nothing about a dose is set here; that is the
/// phone's.
@Observable @MainActor
public final class MacSettings {
    @ObservationIgnored private let defaults: UserDefaults

    public var menuBar: [MenuBarValue] { didSet { defaults.set(menuBar.map(\.rawValue), forKey: "menuBar") } }
    /// Color the glucose by its range. Off, it is the menu bar's own color.
    public var colorsGlucose: Bool { didSet { defaults.set(colorsGlucose, forKey: "colorsGlucose") } }
    public var details: [DetailToken] { didSet { defaults.set(details.map(\.rawValue), forKey: "details") } }
    public var chartHours: Int { didSet { defaults.set(chartHours, forKey: "chartHours") } }
    /// The panel at its smallest, with its tabs in a menu.
    public var isSlim: Bool { didSet { defaults.set(isSlim, forKey: "slimPanel") } }
    /// The Mac posts a notification for each alert the phone announces.
    public var notifiesAlerts: Bool { didSet { defaults.set(notifiesAlerts, forKey: "notifiesAlerts") } }
    /// The user has seen the note on the iPhone's Live Activity in this Mac's menu bar.
    public var seenLiveActivityGuide: Bool {
        didSet { defaults.set(seenLiveActivityGuide, forKey: "seenLiveActivityGuide") }
    }

    public static let chartHourOptions = [3, 6, 8, 12, 24]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        menuBar = MenuBarValue.restore(defaults.stringArray(forKey: "menuBar"))
        colorsGlucose = defaults.object(forKey: "colorsGlucose") as? Bool ?? true
        details = DetailToken.restore(defaults.stringArray(forKey: "details"))
        let hours = defaults.integer(forKey: "chartHours")
        chartHours = Self.chartHourOptions.contains(hours) ? hours : 3
        isSlim = defaults.bool(forKey: "slimPanel")
        notifiesAlerts = defaults.object(forKey: "notifiesAlerts") as? Bool ?? true
        seenLiveActivityGuide = defaults.bool(forKey: "seenLiveActivityGuide")
    }

    /// The next of the chart's spans, and from the longest back to the shortest.
    public func nextChartHours() {
        let options = Self.chartHourOptions
        chartHours = options.first { $0 > chartHours } ?? options[0]
    }
}
