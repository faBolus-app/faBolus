import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The History tab.
struct HistoryView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack { LogbookContent(model: model).navigationTitle("History") }
    }
}

/// The pump's history, newest first, by day, with its filter: boluses, basal, alerts, the cartridge, and the CGM's
/// sessions and calibrations. It's saved on the phone, so it's there at launch before the pump is reached.
struct LogbookContent: View {
    @Bindable var model: AppModel
    @State private var filter: Filter?
    /// Days and times in the phone's time zone, or one set for the view (the snapshot tests').
    @Environment(\.timeZone) private var timeZone

    /// What the filter shows alone: one kind of event, or everything about the CGM.
    enum Filter: Hashable {
        case category(HistoryEvent.Category)
        case cgm

        var name: String {
            switch self {
            case .category(let category): return category.historyName
            case .cgm: return "CGM"
            }
        }

        func shows(_ event: HistoryEvent) -> Bool {
            switch self {
            case .category(let category): return event.category.logbookCategory == category
            case .cgm: return HistoryEvent.Category.cgmCases.contains(event.category)
            }
        }
    }

    private var filtered: [HistoryEvent] { filter.map { model.logbook.filter($0.shows) } ?? model.logbook }

    private var sections: [(day: Date, events: [HistoryEvent])] {
        var calendar = Calendar.current
        calendar.timeZone = timeZone
        let groups = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { day in (day, (groups[day] ?? []).sorted { $0.date > $1.date }) }
    }

    var body: some View {
        Group {
            if model.logbook.isEmpty {
                ContentUnavailableView(
                    "No history yet", systemImage: "clock.arrow.circlepath",
                    description: Text("It loads from the pump after connecting."))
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
                            filter = .category(category)
                        } label: {
                            Label {
                                Text(category.historyName)
                            } icon: {
                                category.historyIcon
                            }
                        }
                    }
                    Button {
                        filter = .cgm
                    } label: {
                        Label {
                            Text(Filter.cgm.name)
                        } icon: {
                            SensorFigure(model.pumpCGMSensor).symbol
                        }
                    }
                } label: {
                    Image(
                        systemName: filter == nil
                            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Filter events")
                .accessibilityValue(filter?.name ?? "All events")
            }
        }
    }
}

struct LogbookRow: View {
    let event: HistoryEvent
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        HStack(spacing: 12) {
            event.category.historyIcon.frame(width: 26)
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

extension HistoryEvent.Category {
    var historyName: String {
        switch self {
        case .bg: return "Blood glucose"
        case .tempRate: return "Temp rate"
        case .mode: return "Sleep & Exercise"
        case .pumping: return "Insulin stopped or resumed"
        case .autoCorrection: return "Control-IQ corrections"
        case .couldNotDeliver: return "Control-IQ couldn’t deliver"
        case .clock: return "Pump clock"
        case .cgmAlert: return "CGM alerts"
        case .cgmSession: return "Sensor sessions"
        case .cgmCalibration: return "Calibrations"
        case .bolus: return "Boluses"
        case .carbs: return "Carbs"
        case .basal: return "Basal"
        case .cartridge: return "Cartridge"
        case .alarm: return "Alarms"
        case .alert: return "Alerts"
        case .reminder: return "Reminders"
        case .other: return "Other"
        }
    }

    /// The app's own mark where it has one, so a drop means glucose alone.
    var historyIcon: Image {
        switch self {
        case .bolus: return StatusFigure.bolus.symbol
        case .basal: return StatusFigure.basal.symbol
        case .cartridge: return StatusFigure.cartridge().symbol
        case .cgmSession: return SensorFigure.generic.symbol
        default: return Image(systemName: symbol)
        }
    }
}
