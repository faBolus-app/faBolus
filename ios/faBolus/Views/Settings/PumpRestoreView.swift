import PhoneApp
import SwiftUI
import faBolusCore

/// A backup's pump settings beside what the pump has, group by group. Nothing goes to the pump until a group is opened and
/// confirmed on its own page.
struct PumpRestoreView: View {
    @Bindable var model: AppModel
    @State private var comparison: PumpComparison?
    @State private var reading = false
    @State private var confirmDrop = false
    @Environment(\.dismiss) private var dismiss

    /// - Parameter comparison: one already made, for the snapshot tests; the page makes its own as it opens.
    init(model: AppModel, comparison: PumpComparison? = nil) {
        self.model = model
        _comparison = State(initialValue: comparison)
    }

    var body: some View {
        Form {
            if let waiting = model.waitingPumpRestore {
                Section {
                    LabeledContent("Backup of", value: waiting.madeAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("From", value: waiting.pump.model.displayName)
                    if let old = waiting.pump.readLongBefore(waiting.madeAt, by: PumpSettingsAge.notable) {
                        PumpSettingsAge(old: old)
                    }
                    LabeledContent("Your pump now", value: model.pairing?.model.displayName ?? "None paired")
                    if model.pairing == nil {
                        PageRow("Pair your pump", .pumpDetails)
                    } else {
                        Button("Read the pump again") { compare() }.disabled(reading)
                    }
                } footer: {
                    if let comparison, !comparison.isFresh {
                        Text(
                            model.pumpHasNoScreen
                                ? "The pump couldn’t be read now, so this is what it last said. Connect it and read it again."
                                : "This is what the pump last said."
                        )
                    }
                }
                if reading, comparison == nil {
                    HStack {
                        ProgressView()
                        Text("Reading the pump’s settings…")
                    }
                }
                if let comparison { groups(comparison) }
                Section {
                    Button("Remove these from this iPhone", role: .destructive) { confirmDrop = true }
                } footer: {
                    Text("The backup file stays, and the pump keeps what it has.")
                }
            } else {
                ContentUnavailableView(
                    "Nothing to restore", systemImage: "arrow.down.doc",
                    description: Text("Open a backup under Backup & restore."))
            }
        }
        .navigationTitle("Restore the pump’s settings")
        .navigationBarTitleDisplayMode(.inline)
        .task { compare() }
        .alert("Remove the pump’s settings from this iPhone?", isPresented: $confirmDrop) {
            Button("Remove", role: .destructive) {
                model.dropWaitingPumpRestore()
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private func groups(_ comparison: PumpComparison) -> some View {
        Section {
            ForEach(comparison.restore.items) { item in
                NavigationLink {
                    PumpRestoreGroupView(model: model, group: item.group, comparison: $comparison)
                } label: {
                    LabeledContent(item.group.title) {
                        Text(Self.word(item.status)).foregroundStyle(Self.color(item.status))
                    }
                }
            }
        } footer: {
            Text(footer(comparison))
        }
        let others = comparison.restore.otherProfiles
        if !others.isEmpty {
            Section("On the pump, not in the backup") {
                ForEach(others, id: \.self) { Text($0) }
                Text("faBolus leaves these profiles as they are.").font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section {
            Text(
                "The pump’s clock, its sensor and transmitter, its cartridge, a running temp rate and its history. faBolus "
                    + "can’t read the button and tubing sounds, or a t:slim X2’s own display, sound and security settings."
            )
        } header: {
            Text("Never restored")
        }
        .font(.footnote)
    }

    private func footer(_ comparison: PumpComparison) -> String {
        if !model.pumpHasNoScreen {
            return "Open one to see its values. faBolus doesn’t set these on a t:slim X2: enter them on the pump."
        }
        return comparison.restore.backup.model != comparison.model
            ? "The backup is from another kind of pump, so some settings may not carry over. Check each one."
            : "Open one to see its values. Each is written only when you confirm it."
    }

    static func word(_ status: PumpRestore.Status) -> String {
        switch status {
        case .same: "Same"
        case .differs: "Different"
        case .onThePump: "Set on the pump"
        case .blocked: "Can’t restore yet"
        case .notInBackup: "Not in the backup"
        case .notRead: "Not read"
        }
    }

    static func color(_ status: PumpRestore.Status) -> Color {
        switch status {
        case .differs, .onThePump, .blocked: .orange
        case .same, .notInBackup, .notRead: .secondary
        }
    }

    private func compare() {
        guard !reading, !model.restoringPump else { return }
        reading = true
        Task {
            comparison = await model.comparePump()
            reading = false
        }
    }
}

/// One group: every value beside the pump's, what to know first, and the one button that writes it.
struct PumpRestoreGroupView: View {
    @Bindable var model: AppModel
    let group: PumpRestore.Group
    @Binding var comparison: PumpComparison?
    @State private var confirming = false
    @State private var end: PumpRestoreEnd?

    private var item: PumpRestore.Item? { comparison?.restore.item(group) }
    /// When this group was read from the pump the backup is of, if that was well before the backup was made.
    private var readLongBefore: PumpSettingsBackup.Old? {
        guard let comparison, let read = comparison.restore.backup.readAt(group),
            comparison.madeAt.timeIntervalSince(read) > PumpSettingsAge.notable
        else { return nil }
        return .init(names: [group.title], readAt: read)
    }

    var body: some View {
        Form {
            if let item {
                if let why = explanation(item) { Section { Text(why) } }
                if let old = readLongBefore { Section { PumpSettingsAge(old: old) } }
                if !item.rows.isEmpty {
                    Section {
                        ForEach(item.rows) { row in
                            if row.isSame {
                                LabeledContent {
                                    Text("Same")
                                } label: {
                                    Text(row.title)
                                    if let value = row.pump { Text(value) }
                                }
                            } else {
                                ComparedRow(
                                    title: row.title, backup: row.backup ?? "Not in the backup",
                                    now: row.pump ?? (item.status == .notRead ? "Not known" : "Not on the pump"),
                                    nowTitle: "Pump now")
                            }
                        }
                    }
                }
                if let leftOut = item.leftOut { Section { Text(leftOut).foregroundStyle(.orange) } }
                if !item.cautions.isEmpty {
                    Section("Before you restore") { ForEach(item.cautions, id: \.self) { Text($0) } }
                }
                if item.next != nil {
                    Section {
                        Button {
                            confirming = true
                        } label: {
                            if model.restoringPump {
                                HStack {
                                    ProgressView()
                                    Text("Writing to the pump…")
                                }
                            } else {
                                Text("Write to the pump")
                            }
                        }
                        .disabled(model.restoringPump || model.pump.link != .connected)
                    } footer: {
                        Text(
                            model.pump.link == .connected
                                ? "Keep faBolus open until it’s done." : "The pump isn’t connected.")
                    }
                }
                if let end { Section { Text(end.message).foregroundStyle(end.isDone ? Color.primary : Color.orange) } }
            }
        }
        .navigationTitle(group.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(model.restoringPump)
        .onChange(of: end) { _, now in
            if let now { AccessibilityNotification.Announcement(now.message).post() }
        }
        .alert("Write these to the pump?", isPresented: $confirming) {
            Button("Write to the pump") { write() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(question)
        }
    }

    /// The numbers again where they fit; a profile's many segments are named, with their values on the page behind.
    private var question: String {
        guard let item else { return "" }
        let changes = item.rows.filter { !$0.isSame }
        let what =
            changes.count <= 4
            ? changes.map { "\($0.title): \($0.pump ?? "none") now, \($0.backup ?? "none") after" }
                .joined(separator: "\n")
            : changes.map(\.title).joined(separator: ", ") + "."
        return ([what] + item.cautions).joined(separator: "\n\n")
    }

    private func explanation(_ item: PumpRestore.Item) -> String? {
        switch item.status {
        case .same: "The pump already has these."
        case .differs: nil
        case .onThePump: "Change these on the pump’s own screen. faBolus can’t set them on this pump."
        case .blocked(let why): why
        case .notInBackup: "The backup has none of these: the pump they came from wasn’t asked, or didn’t say."
        case .notRead:
            model.pumpHasNoScreen
                ? "The pump hasn’t said what it has. Connect it and read it again."
                : "faBolus can’t read these from this pump. Check them on the pump’s own screen."
        }
    }

    private func write() {
        guard let shown = comparison, let item else { return }
        end = nil
        Task {
            let result = await model.restoreToPump(item, of: shown)
            comparison = result.1
            end = result.0
        }
    }
}

extension PumpRestoreEnd {
    fileprivate var isDone: Bool {
        if case .done = self { return true }
        return false
    }
}
