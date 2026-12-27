import PhoneApp
import SwiftUI
import UniformTypeIdentifiers
import faBolusCore

extension UTType {
    /// Declared in Info.plist. By its extension where the declaration isn't seen, as in a test host.
    static let faBolusBackup = UTType("org.fabolus.backup") ?? UTType(filenameExtension: "fabolusbackup") ?? .data
}

/// Backing up the settings, the app's and the pump's, by themselves or to a file, and restoring them. Restoring the pump's
/// is a page of its own (`PumpRestoreView`): nothing here writes to a pump.
struct BackupView: View {
    @Bindable var model: AppModel
    @State private var settingUp = false
    @State private var confirmOff = false
    @State private var working = false
    @State private var note: String?
    @State private var saving: BackupContents?
    @State private var choosing = false
    @State private var found: [String] = []
    @State private var opening: BackupToOpen?
    @State private var unlocked: OpenedBackup?
    @State private var opened: OpenedBackup?
    @State private var fetching: String?
    @State private var problem: String?

    private var automatic: AutomaticBackup { model.automaticBackup }

    var body: some View {
        Form {
            if let waiting = model.waitingPumpRestore {
                Section {
                    PageRow(
                        "Restore the pump’s settings", .pumpRestore, note: "From the backup of \(day(waiting.madeAt))")
                }
            }
            automaticSection
            Section {
                Button {
                    make()
                } label: {
                    if working {
                        HStack {
                            ProgressView()
                            Text("Reading the settings…")
                        }
                    } else {
                        Label("Save a backup file", systemImage: "square.and.arrow.down")
                    }
                }
                .disabled(working)
            } footer: {
                Text("Save it to iCloud Drive, this iPhone, or any app in Files, like Dropbox or Google Drive.")
            }
            restoreSection
            Section("In a backup") {
                Text(
                    "Every faBolus setting, and the pump’s settings faBolus can read: profiles, limits, Control-IQ, sleep "
                        + "schedules, alerts, reminders, sounds and the button bolus. From a t:slim X2, only the active "
                        + "profile, the limits, Control-IQ, sleep schedules, low insulin and Auto-Off.")
                Text(
                    "Not in it: pairings, passwords, access tokens, your pump’s serial number, transmitter IDs, bolus records "
                        + "and history.")
            }
            .font(.subheadline)
        }
        .navigationTitle("Backup & restore")
        .task { await automatic.lookForICloud() }
        .task(id: automatic.lastSavedAt) { found = await automatic.found() }
        .sheet(isPresented: $settingUp) { AutomaticBackupSheet(model: model) { note = nil } }
        .sheet(item: $saving) { SaveBackupSheet(model: model, contents: $0) }
        // The next sheet waits for this one to go: iOS can refuse a second while the first is still closing.
        .sheet(
            item: $opening,
            onDismiss: {
                opened = unlocked
                unlocked = nil
            }
        ) { backup in PassphraseSheet(backup: backup) { unlocked = OpenedBackup(contents: $0) } }
        .sheet(item: $opened) { RestoreBackupSheet(model: model, contents: $0.contents) }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.faBolusBackup, .data]) { result in
            guard case .success(let url) = result else { return }
            open(url.lastPathComponent) { await AppModel.readBackupFile(url) }
        }
        .alert("Turn off automatic backup?", isPresented: $confirmOff) {
            Button("Turn off", role: .destructive) { automatic.turnOff() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The backups already saved stay where they are.")
        }
    }

    // MARK: Automatic

    private var automaticSection: some View {
        Section {
            if automatic.isOn {
                LabeledContent("Saved in", value: place)
                LabeledContent("Last backup", value: automatic.lastSavedAt.map(when) ?? "None yet")
                LabeledContent("Encrypted", value: automatic.isEncrypted ? "With your passphrase" : "No")
                if let problem = automatic.problem { Text(problem).foregroundStyle(.orange) }
                Button("Back up now") {
                    working = true
                    note = nil
                    Task {
                        note = await model.backUpNow() ? "Backed up." : nil
                        working = false
                    }
                }
                .disabled(working)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                Button("Change where or how") { settingUp = true }
                Button("Turn off", role: .destructive) { confirmOff = true }
            } else {
                Button("Turn on automatic backup") { settingUp = true }
                if let problem = automatic.problem { Text(problem).foregroundStyle(.orange) }
            }
        } header: {
            Text("Automatic backup")
        } footer: {
            Text(
                automatic.isOn
                    ? "While faBolus is open, it saves a new backup when a setting changes. Each day has its own file, and "
                        + "older ones are never deleted."
                    : "faBolus saves a backup by itself when a setting changes, to iCloud Drive or a folder you choose."
            )
        }
    }

    private var place: String {
        switch automatic.place {
        case .iCloud: "iCloud Drive"
        case .folder(let name): name
        case nil: "Nowhere yet"
        }
    }

    private func make() {
        working = true
        Task {
            saving = await model.makeBackup()
            working = false
        }
    }

    // MARK: Restoring

    private var restoreSection: some View {
        Section {
            ForEach(found.prefix(5), id: \.self) { name in
                Button {
                    open(name) {
                        do { return .success(try await automatic.read(name)) } catch {
                            return .failure(error as? BackupFile.Problem ?? .damaged)
                        }
                    }
                } label: {
                    HStack {
                        Text(title(name))
                        if fetching == name {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
            }
            Button {
                choosing = true
            } label: {
                Label("Choose a backup file", systemImage: "folder")
            }
            if let problem { Text(problem).foregroundStyle(.orange) }
        } header: {
            Text("Restore")
        } footer: {
            Text("You see what would change before anything does. Your pump’s settings are a separate step.")
        }
        .disabled(fetching != nil)
    }

    /// `faBolus-backup-2027-01-15-2.fabolusbackup` as its day, and its number when that day has more.
    private func title(_ name: String) -> String {
        let parts = name.split(separator: ".").first?.split(separator: "-").dropFirst(2).map(String.init) ?? []
        guard parts.count >= 3,
            let date = try? Date(parts.prefix(3).joined(separator: "-"), strategy: .iso8601.year().month().day())
        else { return name }
        let day = date.formatted(.dateTime.year().month(.wide).day().locale(.autoupdatingCurrent).utc)
        return parts.count > 3 ? "\(day) (\(parts[3]))" : day
    }

    private func open(_ name: String, _ read: @escaping () async -> Result<Data, BackupFile.Problem>) {
        fetching = name
        problem = nil
        Task {
            defer { fetching = nil }
            switch await read() {
            case .failure(let why): problem = why.message
            case .success(let data):
                do {
                    if try BackupFile.isEncrypted(data) {
                        opening = BackupToOpen(data: data)
                        return
                    }
                } catch {
                    problem = (error as? BackupFile.Problem ?? .damaged).message
                    return
                }
                switch await AppModel.openBackup(data, passphrase: nil) {
                case .success(let contents): opened = OpenedBackup(contents: contents)
                case .failure(let why): problem = why.message
                }
            }
        }
    }

    private func day(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .omitted) }
    private func when(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}

extension Date.FormatStyle {
    /// A day read from a file's name has no time zone of its own.
    fileprivate var utc: Date.FormatStyle {
        var style = self
        style.timeZone = .gmt
        return style
    }
}

extension BackupContents: @retroactive Identifiable {
    public var id: Date { madeAt }
}

private struct BackupToOpen: Identifiable {
    let id = UUID()
    let data: Data
}

struct OpenedBackup: Identifiable {
    let id = UUID()
    let contents: BackupContents
}

// MARK: - A passphrase

/// Encrypt or not, and the passphrase typed twice. On to start with.
struct EncryptionSection: View {
    @Binding var encrypts: Bool
    @Binding var passphrase: String
    @Binding var again: String

    static func isReady(_ encrypts: Bool, _ passphrase: String, _ again: String) -> Bool {
        !encrypts || passphrase.count >= BackupKey.shortestPassphrase && passphrase == again
    }

    var body: some View {
        Section {
            Toggle("Encrypt with a passphrase", isOn: $encrypts)
            if encrypts {
                SecureField("Passphrase", text: $passphrase).textContentType(.newPassword)
                SecureField("Passphrase again", text: $again).textContentType(.newPassword)
                if !again.isEmpty, passphrase != again {
                    Text("The two don’t match.").foregroundStyle(.orange)
                } else if !passphrase.isEmpty, passphrase.count < BackupKey.shortestPassphrase {
                    Text("Use at least \(BackupKey.shortestPassphrase) characters.").foregroundStyle(.orange)
                }
            }
        } footer: {
            Text(
                encrypts
                    ? "You need it to restore, on any phone. Nobody can recover it for you, so write it down."
                    : "Without a passphrase, anyone who gets the file can read your profiles, limits and alerts. In "
                        + "iCloud Drive, Dropbox or Google Drive that includes anyone who gets into your account.")
        }
    }
}

/// Where the automatic backups go, and whether they are encrypted.
struct AutomaticBackupSheet: View {
    @Bindable var model: AppModel
    let onDone: () -> Void
    @State private var usesICloud = true
    @State private var folder: URL?
    @State private var choosing = false
    @State private var encrypts = true
    @State private var passphrase = ""
    @State private var again = ""
    @State private var working = false
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    private var hasICloud: Bool { model.automaticBackup.hasICloud == true }
    private var place: URL?? { hasICloud && usesICloud ? .some(nil) : folder.map { .some($0) } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if hasICloud {
                        Picker("Save in", selection: $usesICloud) {
                            Text("iCloud Drive").tag(true)
                            Text("A folder you choose").tag(false)
                        }
                    }
                    if !hasICloud || !usesICloud {
                        Button(folder?.lastPathComponent ?? "Choose a folder") { choosing = true }
                    }
                } footer: {
                    Text(
                        hasICloud && usesICloud
                            ? "In a faBolus folder. A new iPhone with your Apple account finds the backups there."
                            : "Choose a folder in iCloud Drive to find the backups on a new iPhone. One on this iPhone is "
                                + "lost with it. Dropbox and Google Drive usually can’t be chosen: save a file there by "
                                + "hand.")
                }
                EncryptionSection(encrypts: $encrypts, passphrase: $passphrase, again: $again)
                if let problem { Section { Text(problem).foregroundStyle(.orange) } }
            }
            .navigationTitle("Automatic backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Turn on") { turnOn() }
                            .disabled(place == nil || !EncryptionSection.isReady(encrypts, passphrase, again))
                    }
                }
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { folder = url }
            }
            .interactiveDismissDisabled(working)
        }
    }

    private func turnOn() {
        guard let place else { return }
        working = true
        let typed = encrypts ? passphrase : nil
        Task {
            let key = await Task.detached { typed.flatMap(BackupKey.init(passphrase:)) }.value
            defer { working = false }
            guard typed == nil || key != nil, model.automaticBackup.turnOn(key: key, folder: place) else {
                problem = model.automaticBackup.problem ?? "That passphrase can’t be used."
                return
            }
            onDone()
            dismiss()
            _ = await model.backUpNow()
        }
    }
}

/// A backup made by hand: what it lacks, whether to encrypt it, then the system's own place to save it.
struct SaveBackupSheet: View {
    @Bindable var model: AppModel
    let contents: BackupContents
    @State private var encrypts = true
    @State private var passphrase = ""
    @State private var again = ""
    @State private var working = false
    @State private var problem: String?
    @State private var file: BackupDocument?
    @State private var exporting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                missing
                EncryptionSection(encrypts: $encrypts, passphrase: $passphrase, again: $again)
                if let problem { Section { Text(problem).foregroundStyle(.orange) } }
            }
            .navigationTitle("Save a backup file")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working {
                        ProgressView()
                    } else {
                        Button("Save") { make() }.disabled(!EncryptionSection.isReady(encrypts, passphrase, again))
                    }
                }
            }
            .fileExporter(
                isPresented: $exporting, document: file, contentType: .faBolusBackup,
                defaultFilename: model.backupName(contents)
            ) { result in
                switch result {
                case .success: dismiss()
                case .failure: problem = "The file couldn’t be saved there. Try another place."
                }
            }
        }
    }

    @ViewBuilder private var missing: some View {
        if let pump = contents.pump {
            // All of a Mobi's settings are read as the backup is made. A pump with its own screen is asked some of them
            // only now and then, and asking again brings nothing sooner.
            let isReadNow = pump.model == .mobi
            if let old = pump.readLongBefore(contents.madeAt, by: isReadNow ? 3600 : PumpSettingsAge.notable) {
                Section {
                    PumpSettingsAge(old: old)
                    if isReadNow {
                        Text(
                            "If any changed since, connect the pump, wait for a bolus to finish, and make the backup again."
                        )
                    }
                }
            }
            if !pump.missing.isEmpty {
                Section("Not read from the pump") {
                    ForEach(pump.missing, id: \.self) { Text($0) }
                    if pump.model == .tslimX2 {
                        Text("faBolus can’t read these from a t:slim X2. Write them down from the pump’s own screen.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("The backup won’t have them. Connect the pump and try again to include them.")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }
            }
        } else {
            Section {
                Text("No pump settings have been read, so this backup has only faBolus’s own.").foregroundStyle(.orange)
            }
        }
    }

    private func make() {
        working = true
        let typed = encrypts ? passphrase : nil
        Task {
            defer { working = false }
            switch await AppModel.backupData(contents, passphrase: typed) {
            case .success(let data):
                file = BackupDocument(data: data)
                exporting = true
            case .failure(let why): problem = why.message
            }
        }
    }
}

struct BackupDocument: FileDocument {
    static let readableContentTypes = [UTType.faBolusBackup]
    let data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct PassphraseSheet: View {
    let backup: BackupToOpen
    let onOpened: (BackupContents) -> Void
    @State private var passphrase = ""
    @State private var problem: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Passphrase", text: $passphrase).textContentType(.password).onSubmit(open)
                    if let problem { Text(problem).foregroundStyle(.orange) }
                } footer: {
                    Text("The one chosen when the backup was made.")
                }
            }
            .navigationTitle("Open the backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else { Button("Open", action: open).disabled(passphrase.isEmpty) }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func open() {
        guard !working, !passphrase.isEmpty else { return }
        working = true
        Task {
            let result = await AppModel.openBackup(backup.data, passphrase: passphrase)
            working = false
            switch result {
            case .success(let contents):
                onOpened(contents)
                dismiss()
            case .failure(let why): problem = why.message
            }
        }
    }
}

// MARK: - What a backup would change

/// An opened backup: what restoring the app's settings changes, and the way to the pump's.
struct RestoreBackupSheet: View {
    @Bindable var model: AppModel
    let contents: BackupContents
    @State private var review: AppSettingsReview?
    @State private var confirming = false
    @State private var note: String?
    @State private var restored = false
    @Environment(\.dismiss) private var dismiss

    /// - Parameter review: one already made, for the snapshot tests; the sheet makes its own as it opens.
    init(model: AppModel, contents: BackupContents, review: AppSettingsReview? = nil) {
        self.model = model
        self.contents = contents
        _review = State(initialValue: review)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Made", value: contents.madeAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("By faBolus", value: contents.appVersion)
                }
                if let review {
                    appSection(review)
                    pumpSection
                    if !review.again.isEmpty {
                        Section("Set up again") { ForEach(review.again, id: \.self) { Text($0) } }
                    }
                }
            }
            .navigationTitle("Restore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { review = await model.review(contents.app) }
            .alert("Restore faBolus’s settings?", isPresented: $confirming) {
                Button("Restore") { restore() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They replace the ones on this iPhone. Nothing is sent to the pump.")
            }
            .opensAppPages(model)
        }
    }

    @ViewBuilder private func appSection(_ review: AppSettingsReview) -> some View {
        if !review.permissions.isEmpty {
            Section {
                ForEach(review.permissions) { ComparedRow(title: $0.title, backup: $0.backup, now: $0.now) }
            } header: {
                Text("Who can bolus or change the pump")
            }
        }
        Section {
            if !review.places.isEmpty {
                ForEach(review.places, id: \.self) { Text($0) }
            }
            ForEach(review.notes, id: \.self) { Text($0).font(.footnote).foregroundStyle(.secondary) }
            if review.changesNothing {
                Text(restored ? "Restored." : "This iPhone already has these settings.").foregroundStyle(.secondary)
            } else {
                Button("Restore faBolus’s settings") { confirming = true }
            }
            if let note { Text(note).foregroundStyle(.orange) }
        } header: {
            Text(review.changesNothing ? "faBolus’s settings" : "faBolus’s settings that change")
        }
    }

    @ViewBuilder private var pumpSection: some View {
        Section {
            if let pump = contents.pump {
                LabeledContent("From", value: pump.model.displayName)
                if let old = pump.readLongBefore(contents.madeAt, by: PumpSettingsAge.notable) {
                    PumpSettingsAge(old: old)
                }
                if model.waitingPumpRestore?.pump == pump {
                    PageRow("Compare with your pump", .pumpRestore)
                } else {
                    Button("Keep them to compare with your pump") { model.keepForPump(contents) }
                }
            } else {
                Text("This backup has no pump settings.")
            }
        } header: {
            Text("The pump’s settings")
        } footer: {
            if contents.pump != nil {
                Text(pumpNote)
            }
        }
    }

    private var pumpNote: String {
        if model.pairing == nil {
            return "Pair your pump first. faBolus keeps these until then, under Backup & restore."
        }
        return model.pumpHasNoScreen
            ? "Nothing is written until you’ve seen each value beside the pump’s and confirmed it."
            : "faBolus doesn’t set these on a t:slim X2. It shows them beside the pump’s, for you to enter there."
    }

    private func restore() {
        Task {
            restored = await model.restore(contents.app)
            note = restored ? nil : BackupFile.Problem.unreadable.message
            review = await model.review(contents.app)
        }
    }
}

/// Says that a backup's pump settings are older than the backup.
struct PumpSettingsAge: View {
    /// The pump is read whole once a day, so up to that is as usual.
    static let notable: TimeInterval = 2 * 86_400
    let old: PumpSettingsBackup.Old

    var body: some View {
        Text(
            "Last read from the pump on \(old.readAt.formatted(date: .abbreviated, time: .shortened)), before this backup "
                + "was made: \(old.names.joined(separator: ", ")). Check them against what you use now."
        )
        .foregroundStyle(.orange)
    }
}

/// One value in the backup beside the one there is now.
struct ComparedRow: View {
    let title: String
    let backup: String
    let now: String
    var nowTitle = "Now"

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) { values }
                VStack(alignment: .leading, spacing: 6) { values }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var values: some View {
        value(nowTitle, now)
        value("Backup", backup)
    }

    private func value(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.subheadline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
