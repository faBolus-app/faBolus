import SwiftUI
import faBolusCore

/// The small mark the dashboard and the Live Activity show beside an Exercise or Sleep the pump reports running:
/// the activity's own symbol, whoever started it, then a wand when a Focus or a Shortcut started it through faBolus,
/// so that one reads as faBolus's rather than the user's or the pump's schedule's. SF Symbols only. Shown only on
/// a pump whose activities are switched from the phone.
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
        .accessibilityLabel(Self.label(activity, automated: automated))
    }

    public static func activitySymbol(_ activity: ControlIQActivity) -> String {
        activity == .sleep ? "moon.zzz.fill" : "figure.run"
    }

    /// What VoiceOver says for the mark.
    public static func label(_ activity: ControlIQActivity, automated: Bool) -> String {
        let name = activity == .sleep ? "Sleep" : "Exercise"
        return automated ? "\(name) started by a Focus or Shortcut" : "\(name) on"
    }
}
