import StatusContent
import SwiftUI
import WatchContent
import WidgetKit
import faBolusCore
import faBolusDesign

struct FaceEntry: TimelineEntry {
    let date: Date
    let snapshot: StatusSnapshot?
}

/// The reading with the time it was measured, which says how old it is at a glance beside the time of day. Grey and without
/// its arrow once it is old.
struct GlucoseFaceView: View {
    let entry: FaceEntry
    let family: WidgetFamily

    var body: some View {
        let face = GlucoseFace(entry.snapshot, at: entry.date)
        Group {
            switch family {
            case .accessoryInline: Text(inline(face))
            case .accessoryCorner:
                Text(face.text).font(.system(.title2, design: .rounded, weight: .semibold))
                    .foregroundStyle(color(face))
                    .widgetLabel { label(face) }
            case .accessoryRectangular:
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        reading(face, .title)
                        label(face).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.25)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(FaceValue.activeInsulin.text(entry.snapshot, at: entry.date)).font(.headline)
                        Text("active").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: -1) {
                        reading(face, .title3)
                        time(face).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    .padding(3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.spoken(entry.date))
    }

    private func color(_ face: GlucoseFace) -> Color {
        switch face.range {
        case .low: return AppTheme.low
        case .inRange: return AppTheme.inRange
        case .high: return AppTheme.high
        case .urgentHigh: return AppTheme.urgentHigh
        case nil: return AppTheme.stale
        }
    }

    /// The arrow shrinks with the number, so that no digit is ever left out.
    private func reading(_ face: GlucoseFace, _ style: Font.TextStyle) -> some View {
        let number = Text(face.text).font(.system(style, design: .rounded, weight: .semibold))
        let arrow = Text(face.trend.map { "\u{2009}\($0.rawValue)" } ?? "").font(.caption2.bold())
        return (number + arrow).lineLimit(1).minimumScaleFactor(0.25).foregroundStyle(color(face))
    }

    @ViewBuilder private func time(_ face: GlucoseFace) -> some View {
        if let at = face.measuredAt { Text(at, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute()) }
    }

    @ViewBuilder private func label(_ face: GlucoseFace) -> some View {
        if let at = face.measuredAt {
            Text(face.isOld ? "Old · " : face.source.map { "\($0) " } ?? "At ") + Text(at, style: .time)
        } else {
            Text("No reading")
        }
    }

    /// The system draws this in one color, so an old reading has to be said to be old.
    private func inline(_ face: GlucoseFace) -> String {
        guard let at = face.measuredAt else { return "Glucose \(face.text)" }
        let time = at.formatted(date: .omitted, time: .shortened)
        return face.isOld ? "Old: \(face.text) at \(time)" : "\(face.text) \(face.trend?.rawValue ?? "") \(time)"
    }
}

struct ValueFaceView: View {
    let value: FaceValue
    let entry: FaceEntry
    let family: WidgetFamily

    var body: some View {
        let text = value.text(entry.snapshot, at: entry.date)
        Group {
            switch family {
            case .accessoryInline:
                Label {
                    Text(text)
                } icon: {
                    icon
                }
            case .accessoryCorner:
                icon.font(.title2).widgetLabel { Text(text) }
            default:
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        icon.font(.caption)
                        Text(value.number(entry.snapshot, at: entry.date))
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.25)
                    }
                    .padding(3)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value.label) \(text == "--" ? "not known" : text)")
    }

    private var icon: Image {
        switch value {
        case .activeInsulin: return StatusFigure.activeInsulin.symbol
        case .reservoir: return StatusFigure.cartridge().symbol
        case .battery: return Image(systemName: "battery.100percent")
        }
    }
}
