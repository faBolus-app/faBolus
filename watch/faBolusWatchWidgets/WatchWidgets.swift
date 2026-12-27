import StatusContent
import SwiftUI
import WatchContent
import WidgetKit

/// The complications. Each draws the last status the watch app saved, as it stands at the moment it is drawn for.
@main
struct WatchWidgets: WidgetBundle {
    var body: some Widget {
        GlucoseComplication()
        ChartComplication()
        ActiveInsulinComplication()
        ReservoirComplication()
        BatteryComplication()
        if #available(watchOS 26.0, *) { BolusControl() }
    }
}

struct FaceProvider: TimelineProvider {
    var drawsChart = false

    func placeholder(in context: Context) -> FaceEntry { FaceEntry(date: .now, snapshot: .placeholder()) }

    func getSnapshot(in context: Context, completion: @escaping (FaceEntry) -> Void) {
        let entry = entries()[0]
        completion(context.isPreview ? FaceEntry(date: .now, snapshot: .placeholder()) : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FaceEntry>) -> Void) {
        // Drawn again when the watch app has something new.
        completion(Timeline(entries: entries(), policy: .never))
    }

    private func entries() -> [FaceEntry] {
        FaceTimeline.entries(
            StatusSnapshotStore().load(), own: OwnReadingStore().load(), now: .now, chart: drawsChart
        )
        .map { FaceEntry(date: $0.0, snapshot: $0.1) }
    }
}

struct GlucoseComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FaBolusWatchGlucose", provider: FaceProvider()) { entry in
            FamilyReader { GlucoseFaceView(entry: entry, family: $0) }
        }
        .configurationDisplayName("Glucose")
        .description("Glucose, its arrow and when it was read.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryRectangular, .accessoryInline])
    }
}

struct ChartComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "FaBolusWatchChart", provider: FaceProvider(drawsChart: true)) { entry in
            ChartFaceView(entry: entry).containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Glucose chart")
        .description("Glucose over the last 3 hours.")
        .supportedFamilies([.accessoryRectangular])
    }
}

struct ActiveInsulinComplication: Widget {
    var body: some WidgetConfiguration { valueWidget(.activeInsulin, "FaBolusWatchActiveInsulin") }
}

struct ReservoirComplication: Widget {
    var body: some WidgetConfiguration { valueWidget(.reservoir, "FaBolusWatchReservoir") }
}

struct BatteryComplication: Widget {
    var body: some WidgetConfiguration { valueWidget(.battery, "FaBolusWatchBattery") }
}

@MainActor private func valueWidget(_ value: FaceValue, _ kind: String) -> some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: FaceProvider()) { entry in
        FamilyReader { ValueFaceView(value: value, entry: entry, family: $0) }
    }
    .configurationDisplayName(value.label)
    .description("From the pump.")
    .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
}

/// Hands the place on the watch face to a view, which is then the same view wherever else it is drawn.
struct FamilyReader<Content: View>: View {
    @Environment(\.widgetFamily) private var family
    @ViewBuilder let content: (WidgetFamily) -> Content

    var body: some View { content(family).containerBackground(.clear, for: .widget) }
}
