import Charts
import RemoteContent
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

    private func color(_ face: GlucoseFace) -> Color { face.faceColor }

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

/// The reading over its last three hours. The chart's right edge is the moment it is drawn for, so readings that stopped
/// coming leave a gap there.
struct ChartFaceView: View {
    let entry: FaceEntry

    var body: some View {
        let face = GlucoseFace(entry.snapshot, at: entry.date)
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(face.text + (face.trend.map { "\u{2009}\($0.rawValue)" } ?? ""))
                    .font(.system(.headline, design: .rounded, weight: .semibold))
                    .foregroundStyle(face.faceColor)
                Spacer(minLength: 2)
                if let at = face.measuredAt {
                    (Text(face.isOld ? "Old · " : face.source.map { "\($0) " } ?? "") + Text(at, style: .time))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.5)
            chart
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.spoken(entry.date))
    }

    private var chart: some View {
        let start = entry.date.addingTimeInterval(-FaceTimeline.chartSeconds)
        let recent = (entry.snapshot?.recent ?? []).filter { $0.t >= start && $0.t <= entry.date }
        // As much as the readings need and always the target range: on the phone's own scale so low a chart is a flat line.
        let bounds = min(60, (recent.map(\.mgdl).min() ?? 60) - 10)...max(200, (recent.map(\.mgdl).max() ?? 200) + 10)
        return Chart {
            ForEach([GlucoseThresholds.low, GlucoseThresholds.high], id: \.self) {
                RuleMark(y: .value("Range", $0)).foregroundStyle(.secondary.opacity(0.5)).lineStyle(
                    .init(lineWidth: 0.5))
            }
            ForEach(PlotPoint.points(recent, in: bounds)) {
                PointMark(x: .value("Time", $0.at), y: .value("Glucose", $0.drawn))
                    .foregroundStyle(AppTheme.glucoseColor($0.mgdl)).symbolSize(7)
            }
        }
        .chartXScale(domain: start...entry.date).chartYScale(domain: bounds)
        .chartXAxis(.hidden).chartYAxis(.hidden)
    }
}

extension GlucoseFace {
    /// Its range's, only while it is current.
    fileprivate var faceColor: Color {
        switch range {
        case .low: return AppTheme.low
        case .inRange: return AppTheme.inRange
        case .high: return AppTheme.high
        case .urgentHigh: return AppTheme.urgentHigh
        case nil: return AppTheme.stale
        }
    }
}
