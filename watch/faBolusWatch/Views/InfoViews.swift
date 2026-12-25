import Charts
import Foundation
import RemoteClient
import RemoteContent
import SwiftUI
import WatchContent
import faBolusCore
import faBolusDesign

/// The chart, its right edge at now, so readings that stopped coming leave a gap there. A tap shows the next span.
struct HistoryView: View {
    let flow: WatchFlow

    var body: some View {
        let now = flow.client.now.date
        let hours = flow.chartHours
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        let bounds = PlotPoint.bounds(flow.client.facts)
        let recent = flow.snapshot(at: now, readings: true)?.recent.filter { $0.t >= start } ?? []
        let points = PlotPoint.points(recent, in: bounds)
        Button {
            flow.nextChartHours()
        } label: {
            VStack(spacing: 2) {
                Text("\(hours) hours").font(.caption2).foregroundStyle(.secondary)
                if points.isEmpty {
                    Text("No readings").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    chart(points, start...now, bounds, hours)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Glucose over the last \(hours) hours")
        .accessibilityHint("Shows the next span")
    }

    private func chart(
        _ points: [PlotPoint], _ span: ClosedRange<Date>, _ bounds: ClosedRange<Int>, _ hours: Int
    ) -> some View {
        Chart {
            RectangleMark(yStart: .value("Low", GlucoseThresholds.low), yEnd: .value("High", GlucoseThresholds.high))
                .foregroundStyle(AppTheme.inRange.opacity(0.15))
            ForEach(points) { point in
                if flow.client.config?.plotStyle == .line {
                    LineMark(
                        x: .value("Time", point.at), y: .value("Glucose", point.drawn), series: .value("Run", point.run)
                    )
                    .foregroundStyle(.secondary)
                }
                PointMark(x: .value("Time", point.at), y: .value("Glucose", point.drawn))
                    .foregroundStyle(AppTheme.glucoseColor(point.mgdl))
                    // Off the plot it sits on the edge, hollow, as on the phone.
                    .symbol(point.isOffPlot ? Self.ring : Self.dot)
                    .symbolSize(hours > 6 ? 8 : 16)
            }
        }
        .chartXScale(domain: span)
        .chartYScale(domain: bounds)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: max(1, hours / 3))) { _ in
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .chartYAxis { AxisMarks(values: [GlucoseThresholds.low, GlucoseThresholds.high]) }
    }

    private static let dot = AnyChartSymbolShape(.circle)
    private static let ring = AnyChartSymbolShape(.circle.strokeBorder(lineWidth: 1.5))
}

/// The rows chosen on the phone, on one scrolling list. An old value stays, marked.
struct DetailsView: View {
    let flow: WatchFlow

    var body: some View {
        let client = flow.client
        let rows = DetailRow.rows(
            client.config?.detailsOrder ?? DetailRow.defaults, facts: client.facts, alerts: client.alerts.items.count,
            appVersion: Bundle.main.appVersion)
        if rows.isEmpty, flow.ownLines.isEmpty {
            Text("No rows chosen in faBolus on the iPhone").font(.caption).multilineTextAlignment(.center)
        } else {
            List {
                ForEach(rows) { row in
                    line(row.label, row.isOld ? "\(row.value) (old)" : row.value, isOld: row.isOld)
                }
                if !flow.ownLines.isEmpty {
                    Section("Read by the watch") {
                        ForEach(flow.ownLines, id: \.name) { line($0.name, $0.text, isOld: false) }
                    }
                }
            }
        }
    }

    private func line(_ label: String, _ value: String, isOld: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.body).foregroundStyle(isOld ? Color.secondary : .primary)
                .lineLimit(3).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

extension Bundle {
    /// The watch app's own, which is the iPhone app's.
    var appVersion: String { object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
}
