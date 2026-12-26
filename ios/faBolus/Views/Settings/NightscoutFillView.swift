import NightscoutUpload
import PhoneApp
import SwiftUI
import faBolusCore

/// Sending the Nightscout site past days it lacks: how far back, what would go and what is left out, and a yes before
/// anything does.
struct NightscoutFillView: View {
    @Bindable var model: AppModel
    /// Shown in place of the fill under way; a snapshot test sets it.
    var shown: NightscoutModel.Fill?
    @State private var days = 7

    private var nightscout: NightscoutModel { model.nightscout }

    var body: some View {
        Form {
            switch shown ?? nightscout.fill {
            case nil: startSection
            case .reading(let reached, let waits)?: readingSection(reached, waits)
            case .checking?: progress("Comparing with your site…")
            case .ready(let plan)?: planSections(plan)
            case .sending(let sent, let total)?: progress("Sending \(sent) of \(total)…")
            case .done(let sent)?:
                Section { Text(sent == 1 ? "1 record was sent." : "\(sent) records were sent.") }
                startSection
            case .failed(let why)?:
                Section { Text(why).foregroundStyle(.orange) }
                startSection
            }
            if nightscout.isFilling {
                Section {
                    if let problem = nightscout.fillTrouble {
                        Text(problem).foregroundStyle(.orange)
                        Button("Try again") { nightscout.tryFillAgain() }
                    } else if !nightscout.canFill {
                        Text("Waiting: nothing the pump’s log has is turned on.").foregroundStyle(.orange)
                    }
                    Button("Cancel", role: .destructive) { Task { await nightscout.cancelFill() } }
                } footer: {
                    Text("What was already sent stays on the site.")
                }
            }
        }
        .navigationTitle("Fill in missed records")
        .task {
            while !Task.isCancelled {
                await nightscout.lookAtFill()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private var startSection: some View {
        Section {
            Picker("How far back", selection: $days) {
                ForEach(NightscoutModel.fillDays, id: \.self) { Text($0 == 1 ? "1 day" : "\($0) days").tag($0) }
            }
            Button("Read the pump’s log") { Task { await nightscout.startFill(days: days) } }
                .disabled(!nightscout.canFill)
        } footer: {
            Text(
                "Reads the pump’s own log, then compares it with your site. You see what would be sent before anything is. "
                    + "Days that have insulin, carbs or basal from another source are left out. Only what is turned on is "
                    + "sent. Going far back can take hours and uses more of the pump’s battery.")
        }
    }

    private func readingSection(_ reached: Date?, _ waits: Bool) -> some View {
        Section {
            if waits {
                Text("Waiting for the pump’s battery to be charged")
            } else {
                HStack {
                    ProgressView()
                    Text("Reading the pump’s log…")
                }
            }
            if let reached { LabeledContent("Read back to", value: time(reached)) }
        } footer: {
            Text("You can leave this page. It goes on between the regular reads, and stands aside for a bolus.")
        }
    }

    private func progress(_ text: String) -> some View {
        Section {
            HStack {
                ProgressView()
                Text(text)
            }
        }
    }

    // MARK: What would go

    @ViewBuilder private func planSections(_ plan: FillPlan) -> some View {
        Section {
            if plan.items.isEmpty { Text("Nothing to send.") }
            ForEach(Self.groups, id: \.name) { group in
                let count = plan.count(group.kinds)
                if count > 0 { LabeledContent(group.name, value: count.formatted()) }
            }
            if !plan.items.isEmpty {
                Button("Send") { Task { await nightscout.confirmFill() } }.disabled(!nightscout.canFill)
            }
        } header: {
            Text("Would be sent")
        } footer: {
            if !plan.items.isEmpty { Text("Your site is checked once more before anything goes.") }
        }
        if !plan.leftOut.isEmpty {
            Section("Left out") { ForEach(plan.leftOut) { leftOutRow($0) } }
        }
    }

    private static let groups: [(name: String, kinds: Set<UploadItem.Kind>)] = [
        ("Boluses", [.bolus]), ("Carbs", [.carbs]), ("Basal rates and stops", [.basal]),
        ("Glucose readings", [.glucose]),
        ("Cartridge, tubing, site and sensor", [.equipment]), ("Fingersticks and calibrations", [.check]),
        ("Exercise, Sleep and Control-IQ", [.mode, .target, .control, .autoBolus]),
        ("Alarms, alerts and reminders", [.notice]), ("Clock changes and charging", [.clock, .charging])
    ]

    private func leftOutRow(_ stretch: FillPlan.LeftOut) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(time(stretch.from)) to \(time(stretch.to))")
            Text(Self.reason(stretch.reason)).font(.footnote).foregroundStyle(.secondary)
            if !stretch.missing.isEmpty {
                Text("The pump has these and your site seems not to:").font(.footnote).foregroundStyle(.secondary)
                ForEach(stretch.missing.prefix(Self.mostNamed), id: \.self) { dose in
                    Text("\(time(dose.date)): \(amount(dose))").font(.footnote)
                }
                if stretch.missing.count > Self.mostNamed {
                    Text("and \(stretch.missing.count - Self.mostNamed) more").font(.footnote)
                }
            }
        }
    }

    private static let mostNamed = 10

    private static func reason(_ reason: FillPlan.LeftOut.Reason) -> String {
        switch reason {
        case .otherSource: "Your site already has insulin, carbs or basal from another source."
        case .doesNotMatch:
            "Your site has records from another source that don’t match the pump’s, so a day around them is left out too."
        case .notFromPump: "The pump has no records from then, or it isn’t certain when they were written."
        case .restOfRate:
            "Part of a basal rate that other records on your site cut in pieces. Only one piece can be sent."
        }
    }

    private func amount(_ dose: FillPlan.Missing) -> String {
        if let units = dose.units { return formatUnits(units) }
        return dose.grams.map { "\($0.formatted(.number.precision(.fractionLength(0...1)))) g" } ?? ""
    }

    /// Without the year: a fill goes back 30 days at most.
    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
