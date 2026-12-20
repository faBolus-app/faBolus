import SwiftUI
import faBolusCore

/// The small mark the dashboard and the Live Activity show beside an Exercise or Sleep that a Focus or a Shortcut
/// started through faBolus: the activity's own symbol, then a wand, so it reads as one faBolus started for the
/// user rather than one they or the pump's schedule started. SF Symbols only. Shown only on a pump whose
/// activities are switched from the phone: nothing else ever reports one.
public struct ControlIQAutomationMark: View {
    public static let symbol = "wand.and.sparkles"

    let activity: ControlIQActivity

    public init(activity: ControlIQActivity) { self.activity = activity }

    public var body: some View {
        HStack(spacing: 1) {
            Image(systemName: Self.activitySymbol(activity))
            Image(systemName: Self.symbol).imageScale(.small)
        }
        .foregroundStyle(AppTheme.basal)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(activity))
    }

    public static func activitySymbol(_ activity: ControlIQActivity) -> String {
        activity == .sleep ? "moon.zzz.fill" : "figure.run"
    }

    /// What VoiceOver says for the mark.
    public static func label(_ activity: ControlIQActivity) -> String {
        "\(activity == .sleep ? "Sleep" : "Exercise") started by a Focus or Shortcut"
    }
}
