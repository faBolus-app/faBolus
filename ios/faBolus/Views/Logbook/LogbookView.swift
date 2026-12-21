import PhoneApp
import SwiftUI
import faBolusCore

/// The Logbook tab: the history in a navigation stack of its own.
struct LogbookView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack { LogbookContent(model: model).navigationTitle("Logbook") }
    }
}

/// The pump's history as a logbook, newest first, by day, with its filter. It's saved on the phone, so it's there
/// at launch before the pump is reached. It has no navigation stack of its own, so Settings can push it as History
/// when there's no room for a Logbook tab.
struct LogbookContent: View {
    @Bindable var model: AppModel
    @State private var filter: HistoryEvent.Category?
    /// Days and times in the phone's time zone, or one set for the view (the snapshot tests').
    @Environment(\.timeZone) private var timeZone

    /// The events the logbook shows: a CGM session or calibration is left to the CGM history.
    private var shown: [HistoryEvent] { model.logbook.filter { $0.category.logbookCategory != nil } }

    private var filtered: [HistoryEvent] {
        filter.map { f in shown.filter { $0.category.logbookCategory == f } } ?? shown
    }

    private var sections: [(day: Date, events: [HistoryEvent])] {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in (day, (groups[day] ?? []).sorted { $0.date > $1.date }) }
    }

    var body: some View {
        Group {
            if shown.isEmpty {
                ContentUnavailableView(
                    "No history yet", systemImage: "clock.arrow.circlepath",
                    description: Text(
                        "Pump history loads after connecting. Boluses, carbs, basal changes, alerts and cartridge events appear here."
                    ))
            } else {
                List {
                    ForEach(sections, id: \.day) { section in
                        Section(
                            section.day.formatted(
                                Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: timeZone))
                        ) {
                            ForEach(section.events) { LogbookRow(event: $0) }
                        }
                    }
                }
            }
        }
        .refreshable { await model.syncHistory() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("All events") { filter = nil }
                    Divider()
                    ForEach(HistoryEvent.Category.logbookCases, id: \.self) { category in
                        Button {
                            filter = category
                        } label: {
                            Label(category.rawValue.capitalized, systemImage: category.symbol)
                        }
                    }
                } label: {
                    Image(
                        systemName: filter == nil
                            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter events")
                .accessibilityValue(filter.map { $0.rawValue.capitalized } ?? "All events")
            }
        }
    }
}

struct LogbookRow: View {
    let event: HistoryEvent
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: event.category.symbol).frame(width: 26)
                .foregroundStyle(event.category == .couldNotDeliver ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.body)
                if !event.detail.isEmpty { Text(event.detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(event.date.formatted(.shortTime(in: timeZone))).font(.caption).foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
