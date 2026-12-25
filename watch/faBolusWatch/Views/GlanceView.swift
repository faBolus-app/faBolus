import RemoteClient
import RemoteContent
import RemoteProtocol
import SwiftUI
import WatchContent
import faBolusCore
import faBolusDesign

/// The glucose with its age, and the bolus button under it. Drawn for the moment it is shown at, so that a reading turns
/// old on time with the wrist down too, while the app isn't running.
struct GlanceView: View {
    let flow: WatchFlow
    let showsBolus: Bool
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        TimelineView(.everyMinute) { context in content(max(context.date, flow.client.now.date)) }
    }

    private func content(_ date: Date) -> some View {
        let facts = flow.client.facts(at: date)
        let face = GlucoseFace(flow.snapshot(at: date), at: date)
        let line = isDimmed || !showsBolus ? nil : WatchWords.line(flow.client)
        let suspended = isDimmed || saysSuspended ? nil : WatchWords.suspended(facts)
        return VStack(spacing: 4) {
            Spacer(minLength: 0)
            // A bolus line takes the age's place over the button, and the age goes above the reading: never hidden.
            if line != nil || suspended != nil { AgeChip(face: face, now: date) }
            GlucoseNumber(face: face).accessibilityElement().accessibilityLabel(face.spoken(date))
            Text("mg/dL").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
            if let line {
                Chip(text: line.text, color: line.tone.color)
            } else if let suspended {
                Chip(text: suspended, color: .red)
            } else {
                AgeChip(face: face, now: date)
            }
            Spacer(minLength: 0)
            if !isDimmed {
                if showsBolus {
                    if let problem = flow.ownReadingProblem, !flow.phoneAnswers {
                        Text(problem).font(.caption2).foregroundStyle(.yellow).neverCut()
                    }
                    BolusButtonView(flow: flow)
                } else {
                    Text(link).font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The button says it already.
    private var saysSuspended: Bool {
        if showsBolus, case .suspended = flow.button.start { return true }
        return false
    }

    private var link: String { WatchWords.link(flow.client) }
}

/// Only the button, for a finger that shouldn't have to aim.
struct BolusOnlyView: View {
    let flow: WatchFlow
    @Environment(\.isLuminanceReduced) private var isDimmed

    var body: some View {
        VStack(spacing: 8) {
            if !isDimmed {
                if let line = WatchWords.line(flow.client) { Chip(text: line.text, color: line.tone.color) }
                BolusButtonView(flow: flow, isLarge: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The reading and its arrow, in its range's color only while it is current.
struct GlucoseNumber: View {
    let face: GlucoseFace
    @ScaledMetric(relativeTo: .largeTitle) private var size = 58

    var body: some View {
        HStack(spacing: 6) {
            Text(face.text).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            if let trend = face.trend { TrendArrow(trend: trend).font(.system(size: size * 0.45, weight: .bold)) }
        }
        .lineLimit(1).minimumScaleFactor(0.5)
        .foregroundStyle(face.color)
    }
}

struct TrendArrow: View {
    let trend: GlucoseTrend

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: symbol)
            if isDouble { Image(systemName: symbol) }
        }
    }

    private var isDouble: Bool { trend == .upUp || trend == .downDown }
    private var symbol: String {
        switch trend {
        case .up, .upUp: return "arrow.up"
        case .rising: return "arrow.up.right"
        case .flat: return "arrow.right"
        case .falling: return "arrow.down.right"
        case .down, .downDown: return "arrow.down"
        }
    }
}

struct AgeChip: View {
    let face: GlucoseFace
    let now: Date

    var body: some View {
        if let age = face.ageAndSource(now) {
            Chip(text: age, color: face.isOld ? .orange : .secondary).accessibilityHidden(true)
        }
    }
}

struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text).font(.caption2).neverCut()
            .foregroundStyle(color)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .background(Color(white: 0.15), in: .capsule)
    }
}

/// The bolus button in every state `BolusButton` has.
struct BolusButtonView: View {
    let flow: WatchFlow
    var isLarge = false

    var body: some View {
        let button = flow.button
        HStack(spacing: 6) {
            if let start = button.start { startView(start, isSplit: button.isSplit) }
            if let cancel = button.cancel {
                // Half a button holds one short word.
                let hint = button.isSplit ? nil : cancel.hint
                half(hint ?? cancel.label, isReason: hint != nil, .red, .white) { flow.pressCancel() }
                    .accessibilityLabel(cancel.hint.map { "Cancel bolus. \($0)" } ?? "Cancel bolus")
            }
        }
    }

    @ViewBuilder private func startView(_ start: BolusButton.Start, isSplit: Bool) -> some View {
        switch start {
        case .bolus: half("Bolus", AppTheme.insulin, .white) { flow.pressStart() }
        case .review: half(isSplit ? "Review" : "Review last bolus", AppTheme.veryHigh, .white) { flow.pressStart() }
        case .suspended(let text):
            half(text, Color(red: 0.29, green: 0, blue: 0), .red) { flow.pressStart() }
                .accessibilityLabel("Bolus. Pump \(text.lowercased())")
        case .asking(let text): half(text, isReason: true, AppTheme.insulin.opacity(0.4), .white) { flow.pressStart() }
        case .blocked(let why):
            half(why, isReason: true, Color(white: 0.2), .secondary) { flow.pressStart() }
                .accessibilityLabel("Bolus not available. \(why)")
        case .readOnly: Text("Read-only").font(.caption2).foregroundStyle(.secondary).padding(.bottom, 8)
        }
    }

    private func half(
        _ text: String, isReason: Bool = false, _ fill: Color, _ color: some ShapeStyle, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(text)
                .font(isReason ? .caption2 : isLarge ? .title2 : .headline)
                .lineLimit(isReason ? 2 : 1).minimumScaleFactor(0.6).multilineTextAlignment(.center)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: isLarge ? 64 : 38)
                .padding(.horizontal, 6)
                .background(fill, in: .rect(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

extension GlucoseFace {
    var color: Color {
        switch range {
        case .low: return AppTheme.low
        case .inRange: return AppTheme.inRange
        case .high: return AppTheme.high
        case .urgentHigh: return AppTheme.urgentHigh
        case nil: return AppTheme.stale
        }
    }
}

extension BolusWords.Tone {
    var color: Color {
        switch self {
        case .going: return Color(red: 0.54, green: 0.71, blue: 1)
        case .done: return .green
        case .warning: return .yellow
        case .bad: return .red
        }
    }
}
