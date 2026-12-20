import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's sensor type and Rejoin G7, on a pump whose Dexcom sensor is managed from the phone, following
/// Tandem's Mobi app: Change Sensor Type opens a screen with a card per sensor while no session runs, and with no
/// session running a G7 whose pairing code the pump still holds can be paired again with that code. A t:slim never
/// shows it.
struct PumpCGMSensorTypeSection: View {
    @Bindable var model: AppModel
    @State private var rejoining = false
    @State private var result: DexcomResult?

    /// What decides whether the pump's stored G7 code is worth reading: it is read again whenever one changes.
    private var storedCodeReadKey: String {
        "\(String(describing: model.pumpCGMSensor))|\(String(describing: model.pumpCGMSession))|"
            + "\(model.pump.link == .connected)|\(model.storedG7CodeReadMayGo)"
    }

    var body: some View {
        Section {
            NavigationLink(CGMSensorTypeCopy.change) { SelectCGMSensorView(model: model) }
                .disabled(!model.canChangeCGMSensorType)
            if model.canRejoinG7 {
                Button(CGMSensorTypeCopy.rejoinG7) { rejoining = true }
            }
            if let result {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = result.title { Text(title).font(.footnote).fontWeight(.semibold) }
                    Text(result.message).font(.footnote)
                }
                .foregroundStyle(result.succeeded ? Color.secondary : Color.orange)
            }
        } header: {
            Text(CGMSensorTypeCopy.title)
        } footer: {
            Text(model.canRejoinG7 ? CGMSensorTypeCopy.rejoinG7Footer : CGMSensorTypeCopy.footer)
        }
        .task(id: storedCodeReadKey) { await model.refreshStoredG7PairingCode() }
        .sheet(isPresented: $rejoining) {
            NavigationStack {
                RejoinG7View(model: model) { outcome in
                    rejoining = false
                    if let outcome { result = outcome }
                }
            }
        }
    }
}

/// Rejoin G7: the pairing code the pump holds, sent back to it on Pair, as Tandem's Mobi app's Rejoin G7 sends it.
/// The user never types it.
struct RejoinG7View: View {
    @Bindable var model: AppModel
    let done: (DexcomResult?) -> Void
    @State private var working = false

    var body: some View {
        Form {
            Section {
                LabeledContent(CGMSensorTypeCopy.storedCode, value: model.pumpStoredG7PairingCode ?? "–")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(CGMSensorTypeCopy.rejoinExplanation)
                    if working { Text(DexcomCopy.g7Pairing) }
                }
            }
        }
        .navigationTitle(CGMSensorTypeCopy.rejoinG7)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) {
                Button(CGMSensorTypeCopy.rejoinSend) {
                    working = true
                    Task { done(await model.rejoinG7()) }
                }
                .disabled(working || !model.canRejoinG7)
            }
        }
    }
}

/// Select Sensor: a card per sensor type the pump's Dexcom feature set offers, each sent to the pump as soon as it
/// is tapped, as Tandem's Mobi app sends it. Once the pump takes a G7 with no session running, its pairing code is
/// asked for next.
struct SelectCGMSensorView: View {
    @Bindable var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var reading = false
    @State private var sending: CGMSensorChoice?
    @State private var failure: CGMSensorTypeResult?
    @State private var note: String?
    @State private var pairing = false
    @State private var pairResult: DexcomResult?

    var body: some View {
        Form {
            Section {
                ForEach(model.cgmSensorChoices, id: \.self) { choice in
                    Button {
                        send(choice)
                    } label: {
                        HStack {
                            Label(choice.name, systemImage: "sensor.tag.radiowaves.forward")
                            Spacer()
                            if sending == choice {
                                ProgressView()
                            } else if CGMSensorChoice(model.pumpCGMSensor) == choice {
                                Image(systemName: "checkmark").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(sending != nil || !model.canChangeCGMSensorType)
                }
            } footer: {
                Text(footer)
            }
            if let message = pairResult?.message ?? note {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(CGMSensorTypeCopy.title)
        .task {
            reading = true
            await model.refreshPumpSensorOptions()
            reading = false
        }
        .alert(
            failure?.title ?? CGMSensorTypeCopy.notChangedTitle,
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure?.message ?? "")
        }
        .sheet(isPresented: $pairing) {
            NavigationStack {
                G7CodeForm(title: DexcomCopy.g7Title) { code, verify in
                    await model.joinG7(code: code, verify: verify)
                } done: { outcome in
                    pairing = false
                    if outcome?.succeeded == true {
                        dismiss()
                    } else if let outcome {
                        pairResult = outcome
                    }
                }
            }
        }
    }

    private var footer: String {
        if sending != nil { return CGMSensorTypeCopy.sending }
        if model.cgmSensorChoices.isEmpty {
            return reading ? CGMSensorTypeCopy.readingChoices : CGMSensorTypeCopy.noChoices
        }
        return CGMSensorTypeCopy.choose
    }

    private func send(_ choice: CGMSensorChoice) {
        sending = choice
        note = nil
        pairResult = nil
        Task {
            let result = await model.setCGMSensorType(choice)
            sending = nil
            switch result.next {
            case .sensorControls?: dismiss()
            case .pairG7?: pairing = true
            case .sessionUnknown?: note = result.message
            case nil:
                if result.title == nil { note = result.message } else { failure = result }
            }
        }
    }
}

/// A G7's pairing code, entered twice, then sent by `send`.
private struct G7CodeForm: View {
    let title: String
    let send: @MainActor (String, String) async -> DexcomResult
    let done: (DexcomResult?) -> Void
    @State private var code = ""
    @State private var verify = ""
    @State private var working = false

    private var valid: Bool { DexcomSensorEntry.isG7PairingCode(code) && code == verify }

    var body: some View {
        Form {
            Section {
                field(DexcomCopy.g7Code, $code)
                field(DexcomCopy.g7Verify, $verify)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(DexcomCopy.g7Info)
                    if code.count >= 4, verify.count >= 4, !valid {
                        Text(DexcomCopy.g7Invalid).foregroundStyle(.orange)
                    }
                    if working { Text(DexcomCopy.g7Pairing) }
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    working = true
                    Task { done(await send(code, verify)) }
                }
                .disabled(working || !valid)
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text).keyboardType(.numberPad)
            .onChange(of: text.wrappedValue) { old, new in
                if new.count > 4 || !new.allSatisfy(\.isNumber) { text.wrappedValue = old }
            }
    }
}
