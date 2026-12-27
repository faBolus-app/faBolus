import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The glucose header: the reading, large and in its range's color, with its trend, its age and the pump link
/// beside it, in one row the width of the screen, so the chart fits on the first screen. The outline takes the
/// link's color, as the ring did, and is dashed while the pump is disconnected. A stale reading is shown greyed
/// with its age in red; past the hide window it isn't shown at all.
struct StatusRingView: View {
    let display: PumpDisplay
    var failoverSource: String?
    var bolusInProgress = false

    @ScaledMetric(relativeTo: .largeTitle) private var glucoseFontSize: CGFloat = 56

    private var link: PumpLinkState { display.pump.link }

    var body: some View {
        // The number and its arrow are never cut or split between lines: at the largest text the rest goes under them.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                // Its own width whole: a row shares out what it has, and would clip the arrow first.
                reading.fixedSize()
                Spacer(minLength: 8)
                status(.trailing)
            }
            VStack(alignment: .leading, spacing: 6) {
                reading
                status(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(
                    ringColor,
                    style: StrokeStyle(lineWidth: 3, dash: link == .disconnected ? [6, 5] : [])
                )
                .animation(.easeInOut, value: link)
        }
        .padding(.horizontal)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// The reading and its trend, as large as the row allows.
    @ViewBuilder private var reading: some View {
        switch display.glucose {
        case .current(let mgdl, let trend, _), .stale(let mgdl, let trend, _):
            let stale = isStale
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(display.unit.format(mgdl: mgdl))
                    .font(.system(size: glucoseFontSize, weight: .bold, design: .rounded))
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(AppTheme.glucoseColor(mgdl, stale: stale))
                if let trend {
                    GlucoseArrow(trend.rawValue, size: 28, relativeTo: .title, beside: glucoseFontSize)
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(stale ? AppTheme.stale : .primary)
                }
                if display.showUnitLabels {
                    Text(display.unitLabel).font(.caption).foregroundStyle(.secondary)
                }
            }
        case .hidden, .none:
            Text(PumpDisplay.unknown).font(.system(size: glucoseFontSize, weight: .bold, design: .rounded))
        }
    }

    /// The reading's age, then the pump link, then the backup source while one stands in.
    private func status(_ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 4) {
            switch display.glucose {
            case .current(_, _, let at), .stale(_, _, let at):
                let stale = isStale
                Text(display.age(at))
                    .font(.subheadline).fontWeight(stale ? .semibold : .regular)
                    .foregroundStyle(stale ? AppTheme.low : .secondary)
            case .hidden:
                Text("no recent CGM").font(.subheadline).foregroundStyle(.secondary)
            case .none:
                EmptyView()
            }
            HStack(spacing: 5) {
                Circle().fill(ringColor).frame(width: 8, height: 8)
                Text(linkText)
            }
            .font(.subheadline).foregroundStyle(.secondary)
            if let failoverSource {
                Label("via \(failoverSource)", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption).foregroundStyle(.orange)
                    // Under the reading it has the card's width, and as many lines as its words need.
                    .lineLimit(side == .leading ? nil : 1).truncationMode(.tail).minimumScaleFactor(0.75)
                    .frame(
                        maxWidth: side == .leading ? .infinity : 160, alignment: side == .leading ? .leading : .trailing
                    )
            }
        }
        .multilineTextAlignment(side == .leading ? .leading : .trailing)
    }

    private var ringColor: Color { AppTheme.ringColor(link: link, bolusInProgress: bolusInProgress) }

    private var isStale: Bool {
        if case .stale = display.glucose { return true }
        return false
    }

    private var linkText: String {
        switch link {
        case .disconnected: return "Disconnected"
        case .scanning: return "Searching"
        case .connecting: return "Connecting"
        case .authenticating: return "Authenticating"
        case .connected: return bolusInProgress ? "Bolusing" : "Connected"
        }
    }

    private var spoken: String {
        var parts: [String] = []
        switch display.glucose {
        case .current(let mgdl, _, let at):
            parts += ["Glucose \(display.unit.format(mgdl: mgdl)) \(display.unitLabel)", display.age(at)]
        case .stale(let mgdl, _, let at):
            parts += ["Glucose \(display.unit.format(mgdl: mgdl)) \(display.unitLabel), stale", display.age(at)]
        case .hidden: parts.append("No recent CGM")
        case .none: parts.append("Glucose unavailable")
        }
        parts.append(linkText)
        if let failoverSource { parts.append("via \(failoverSource)") }
        return parts.joined(separator: ", ")
    }
}
