import Charts
import MacContent
import RemoteClient
import RemoteProtocol
import SwiftUI
import faBolusCore
import faBolusDesign

/// Recent glucose, in the phone's plot range and style. Its right edge is now, so readings that stopped coming leave a
/// gap there rather than look current.
struct ChartView: View {
    let client: RemoteClient
    @Bindable var settings: MacSettings

    var body: some View {
        VStack(spacing: 10) {
            Picker("", selection: $settings.chartHours) {
                ForEach(MacSettings.chartHourOptions, id: \.self) { Text("\($0) h").tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if points.isEmpty {
                ContentUnavailableView("No readings", systemImage: "chart.xyaxis.line")
            } else {
                chart
            }
            // The phone keeps a chart this long for its remotes.
            if settings.chartHours == 24 {
                Text("The iPhone sends about the last 12 hours.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private struct Point: Identifiable {
        var id: Date { at }
        let at: Date
        let mgdl: Int
        let offPlot: Bool
        /// By the reading itself, not where it's drawn.
        let color: Color
        /// Readings with no gap between them share a line.
        let run: Int
    }

    private static let dot = AnyChartSymbolShape(.circle)
    private static let ring = AnyChartSymbolShape(.circle.strokeBorder(lineWidth: 1.5))

    private var now: Date { client.now.date }
    private var bounds: ClosedRange<Int> {
        guard let config = client.config, config.plotFloorMgdl < config.plotCeilingMgdl else { return 40...400 }
        return config.plotFloorMgdl...config.plotCeilingMgdl
    }

    private var points: [Point] {
        let start = now.addingTimeInterval(-Double(settings.chartHours) * 3600)
        var run = 0
        var last: Date?
        return (client.facts.snapshot(readings: client.readings)?.recent ?? []).filter { $0.t >= start }.map {
            reading in
            // Longer than two readings apart isn't joined: the line would draw glucose nobody measured.
            if let last, reading.t.timeIntervalSince(last) > 11 * 60 { run += 1 }
            last = reading.t
            return Point(
                at: reading.t, mgdl: min(bounds.upperBound, max(bounds.lowerBound, reading.mgdl)),
                offPlot: !bounds.contains(reading.mgdl), color: AppTheme.glucoseColor(reading.mgdl), run: run)
        }
    }

    private var chart: some View {
        Chart {
            RectangleMark(
                yStart: .value("Low", GlucoseThresholds.low), yEnd: .value("High", GlucoseThresholds.high)
            )
            .foregroundStyle(AppTheme.inRange.opacity(0.10))
            ForEach(points) { point in
                if client.config?.plotStyle == .line {
                    LineMark(
                        x: .value("Time", point.at), y: .value("Glucose", point.mgdl), series: .value("Run", point.run)
                    )
                    .foregroundStyle(.secondary)
                }
                PointMark(x: .value("Time", point.at), y: .value("Glucose", point.mgdl))
                    .foregroundStyle(point.color)
                    // Off the plot it sits on the edge, hollow, as on the phone.
                    .symbol(point.offPlot ? Self.ring : Self.dot)
                    .symbolSize(settings.chartHours > 6 ? 10 : 20)
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-Double(settings.chartHours) * 3600)...now)
        .chartYScale(domain: bounds)
        .chartXAxis { AxisMarks(format: .dateTime.hour()) }
        .accessibilityLabel("Glucose over the last \(settings.chartHours) hours")
    }
}
