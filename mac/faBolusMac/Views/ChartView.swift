import Charts
import MacContent
import RemoteClient
import RemoteProtocol
import StatusContent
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
            GlucoseChart(client: client, hours: settings.chartHours)
            // The phone keeps a chart this long for its remotes.
            if settings.chartHours == 24 {
                Text("The iPhone sends about the last 12 hours.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }
}

/// The last hours' readings, drawn small on the Now tab and full on the Chart tab.
struct GlucoseChart: View {
    let client: RemoteClient
    let hours: Int
    var isSmall = false
    /// Laid out as the Live Activity's: dots over the whole of the phone's plot range, and nothing else.
    var isCard = false

    var body: some View {
        if !points.isEmpty {
            chart
        } else if isSmall || isCard {
            Text("No readings yet").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("No readings", systemImage: "chart.xyaxis.line")
        }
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
    /// The small one spends its height on the readings: from the phone's floor to a little over the highest shown.
    private var scale: ClosedRange<Int> {
        guard isSmall, !isCard else { return bounds }
        let top = max(GlucoseThresholds.high + 40, (points.map(\.mgdl).max() ?? 0) + 20)
        return bounds.lowerBound...max(bounds.lowerBound + 1, min(top, bounds.upperBound))
    }

    private var bounds: ClosedRange<Int> {
        guard let config = client.config, config.plotFloorMgdl < config.plotCeilingMgdl else { return 40...400 }
        return config.plotFloorMgdl...config.plotCeilingMgdl
    }

    /// Every reading the Mac has for the hours shown. Only the Live Activity has to leave some out.
    var shown: [StatusSnapshot.Point] {
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        return (client.facts.snapshot(readings: client.readings)?.recent ?? []).filter { $0.t >= start }
    }

    private var points: [Point] {
        var run = 0
        var last: Date?
        // The card greys an old reading's chart with it.
        let isGrey = isCard && client.facts.glucoseIsStale
        return shown.map { reading in
            // Longer than two readings apart isn't joined: the line would draw glucose nobody measured.
            if let last, reading.t.timeIntervalSince(last) > 11 * 60 { run += 1 }
            last = reading.t
            return Point(
                at: reading.t, mgdl: min(bounds.upperBound, max(bounds.lowerBound, reading.mgdl)),
                offPlot: !bounds.contains(reading.mgdl),
                color: isGrey ? AppTheme.stale : AppTheme.glucoseColor(reading.mgdl), run: run)
        }
    }

    /// The card is too narrow for one size: its dots shrink with the hours, so readings five minutes apart don't smear.
    private var dotSize: CGFloat {
        guard isCard else { return hours > 6 ? 10 : 20 }
        return hours <= 6 ? 7.5 : hours <= 8 ? 5 : 3
    }

    private var chart: some View {
        Chart {
            if !isCard {
                RectangleMark(
                    yStart: .value("Low", GlucoseThresholds.low), yEnd: .value("High", GlucoseThresholds.high)
                )
                .foregroundStyle(AppTheme.inRange.opacity(0.10))
            }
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
                    .symbolSize(dotSize)
            }
        }
        .chartXScale(domain: now.addingTimeInterval(-Double(hours) * 3600)...now)
        .chartYScale(domain: scale)
        .chartXAxis(isCard ? .hidden : .automatic)
        .chartYAxis(isCard ? .hidden : .automatic)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: hours <= 3 ? 1 : hours <= 6 ? 2 : hours <= 12 ? 3 : 6)) {
                value in
                AxisGridLine()
                // One too near the right edge would be cut short.
                if let at = value.as(Date.self), now.timeIntervalSince(at) > Double(hours) * 3600 * 0.1 {
                    AxisValueLabel(format: .dateTime.hour())
                }
            }
        }
        .chartYAxis {
            // The small one marks the range's edges alone.
            if isSmall { AxisMarks(values: [GlucoseThresholds.low, GlucoseThresholds.high]) } else { AxisMarks() }
        }
        .accessibilityLabel("Glucose over the last \(hours) hours")
    }
}
