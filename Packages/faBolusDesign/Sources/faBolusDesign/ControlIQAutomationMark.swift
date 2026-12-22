import SwiftUI
import faBolusCore

/// The small mark the dashboard and the Live Activity show beside an Exercise or Sleep the pump reports running:
/// the activity's own symbol, whoever started it, then a wand when a Focus or a Shortcut started it through faBolus,
/// so that one reads as faBolus's rather than the user's or the pump's schedule's. SF Symbols only. The wand's
/// version always speaks to VoiceOver. The plain one speaks only where asked (`speaksPlain`): on the dashboard it
/// would only repeat the Control-IQ row, but a Live Activity may not show the Control-IQ value at all.
public struct ControlIQAutomationMark: View {
    public static let symbol = "wand.and.sparkles"

    let activity: ControlIQActivity
    let automated: Bool
    let speaksPlain: Bool

    // Nonisolated: the Live Activity builds it from `LAView`, which isn't on the main actor, and Xcode 26's
    // SwiftUI puts a view's initializer there. It only stores values.
    nonisolated public init(activity: ControlIQActivity, automated: Bool, speaksPlain: Bool = false) {
        self.activity = activity
        self.automated = automated
        self.speaksPlain = speaksPlain
    }

    public var body: some View {
        HStack(spacing: 1) {
            Image(systemName: Self.activitySymbol(activity))
            if automated { Image(systemName: Self.symbol).imageScale(.small) }
        }
        .foregroundStyle(AppTheme.basal)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(automated ? Self.label(activity) : Self.plainLabel(activity))
        .accessibilityHidden(!automated && !speaksPlain)
    }

    // Nonisolated, as the initializer is: Xcode 26's SwiftUI puts a view's static methods on the main actor too, and
    // these only choose a word or a symbol.
    nonisolated public static func activitySymbol(_ activity: ControlIQActivity) -> String {
        activity == .sleep ? "moon.zzz.fill" : "figure.run"
    }

    /// What VoiceOver says for the plain mark, where it speaks.
    nonisolated public static func plainLabel(_ activity: ControlIQActivity) -> String {
        activity == .sleep ? "Sleep" : "Exercise"
    }

    /// What VoiceOver says for the wand's mark.
    nonisolated public static func label(_ activity: ControlIQActivity) -> String {
        "\(activity == .sleep ? "Sleep" : "Exercise") started by a Focus or Shortcut"
    }
}
