import SwiftUI
import faBolusCore

/// The small mark the dashboard and the Live Activity show beside an Exercise or Sleep the pump reports running:
/// the activity's own symbol, whoever started it, then a wand when a Focus or a Shortcut started it through faBolus,
/// so that one reads as faBolus's rather than the user's or the pump's schedule's. SF Symbols only. Only the wand's
/// version speaks to VoiceOver: the plain one would only repeat what the Control-IQ value says.
public struct ControlIQAutomationMark: View {
    public static let symbol = "wand.and.sparkles"

    let activity: ControlIQActivity
    let automated: Bool

    public init(activity: ControlIQActivity, automated: Bool) {
        self.activity = activity
        self.automated = automated
    }

    public var body: some View {
        HStack(spacing: 1) {
            Image(systemName: Self.activitySymbol(activity))
            if automated { Image(systemName: Self.symbol).imageScale(.small) }
        }
        .foregroundStyle(AppTheme.basal)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.label(activity))
        .accessibilityHidden(!automated)
    }

    public static func activitySymbol(_ activity: ControlIQActivity) -> String {
        activity == .sleep ? "moon.zzz.fill" : "figure.run"
    }

    /// What VoiceOver says for the wand's mark.
    public static func label(_ activity: ControlIQActivity) -> String {
        "\(activity == .sleep ? "Sleep" : "Exercise") started by a Focus or Shortcut"
    }
}
