import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own Dexcom sensor, managed from the phone on a pump with no screen of its own, as Tandem's Mobi app
/// does: the G6 transmitter ID, Start Sensor (a G6 with its code, a G7 paired with its code) and Stop Sensor.
struct PumpDexcomSection: View {
    @Bindable var model: AppModel
    @State private var sheet: Sheet?
    @State private var confirmStop = false
    @State private var confirmStopAgain = false
    @State private var result: DexcomResult?

    enum Sheet: String, Identifiable {
        case transmitter, startG6, joinG7
        var id: String { rawValue }
    }

    var body: some View {
        Section {
            LabeledContent("Sensor", value: sensorName)
            if model.pumpCGMSensor == .g6 {
                LabeledContent("Transmitter ID", value: model.pump.cgmHardwareInfo?.value ?? "—")
                Button(DexcomCopy.transmitterTitle) { sheet = .transmitter }
                    .disabled(!model.canSetG6TransmitterID)
            }
            switch model.pumpCGMSensor {
            case .g6: Button(DexcomCopy.startTitle) { sheet = .startG6 }.disabled(!model.canStartPumpCGMSession)
            case .g7: Button(DexcomCopy.g7Title) { sheet = .joinG7 }.disabled(!model.canStartPumpCGMSession)
            default: EmptyView()
            }
            Button(DexcomCopy.stopTitle, role: .destructive) { confirmStop = true }
                .disabled(!model.canStopPumpCGMSession)
            if let result {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = result.title { Text(title).font(.footnote).fontWeight(.semibold) }
                    Text(result.message).font(.footnote)
                }
                .foregroundStyle(result.succeeded || result.unconfirmed ? Color.secondary : Color.orange)
            }
        } header: {
            Text("Pump CGM")
        } footer: {
            Text("The Dexcom sensor the pump reads.")
        }
        // The pump's sensor groups read as one, under this section's header.
        .listSectionSpacing(.compact)
        .sheet(item: $sheet) { which in
            NavigationStack {
                switch which {
                case .transmitter: TransmitterIDForm { finish($0) }
                case .startG6: SensorCodeForm { finish($0) }
                case .joinG7: G7PairingForm { finish($0) }
                }
            }
            .environment(model)
            // A sheet swiped away mid-write would leave its answer nowhere to show.
            .interactiveDismissDisabled(model.dexcomWriteUnderWay)
        }
        .confirmationDialog(DexcomCopy.stopTitle, isPresented: $confirmStop, titleVisibility: .visible) {
            Button(DexcomCopy.stopTitle, role: .destructive) { confirmStopAgain = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DexcomCopy.stopConfirm)
        }
        .confirmationDialog(DexcomCopy.stopTitle, isPresented: $confirmStopAgain, titleVisibility: .visible) {
            Button(DexcomCopy.stopTitle, role: .destructive) {
                Task { result = await model.stopPumpCGMSession() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(DexcomCopy.stopConfirmAgain)
        }
    }

    private var sensorName: String {
        switch model.pumpCGMSensor {
        case .g6: return "Dexcom G6"
        case .g7: return "Dexcom G7"
        case .libre2: return "Libre 2"
        case .some(.none), .unknown: return "None"
        case nil: return "Not read yet"
        }
    }

    private func finish(_ outcome: DexcomResult?) {
        sheet = nil
        if let outcome { result = outcome }
    }
}

/// The transmitter ID, entered twice, each key checked as Tandem's app checks it.
private struct TransmitterIDForm: View {
    @Environment(AppModel.self) private var model
    let done: (DexcomResult?) -> Void
    @State private var id = ""
    @State private var verify = ""
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                field(DexcomCopy.transmitterTitle, $id)
                field(DexcomCopy.transmitterVerify, $verify)
            } footer: {
                if DexcomSensorEntry.isTransmitterID(id), DexcomSensorEntry.isTransmitterID(verify), id != verify {
                    Text(DexcomCopy.transmitterMismatch).foregroundStyle(.orange)
                }
            }
        }
        .navigationTitle(DexcomCopy.transmitterTitle)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    saving = true
                    Task { done(await model.setG6TransmitterID(id, verify: verify)) }
                }
                .disabled(saving || !DexcomSensorEntry.isTransmitterID(id) || id != verify)
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text)
            .textInputAutocapitalization(.characters).autocorrectionDisabled()
            .onChange(of: text.wrappedValue) { old, new in
                let upper = new.uppercased()
                text.wrappedValue = DexcomSensorEntry.acceptsTransmitterIDInput(upper) ? upper : old
            }
    }
}

/// A G6's Start Sensor: the code, or Skip, then Start.
private struct SensorCodeForm: View {
    @Environment(AppModel.self) private var model
    let done: (DexcomResult?) -> Void
    @State private var code = ""
    @State private var ready = false
    @State private var starting = false

    var body: some View {
        Form {
            if ready {
                Section { Text(DexcomCopy.readyToStart) }
            } else {
                Section {
                    TextField(DexcomCopy.sensorCodeHint, text: $code).keyboardType(.numberPad)
                        .onChange(of: code) { old, new in if new.count > 4 || !new.allSatisfy(\.isNumber) { code = old }
                        }
                } footer: {
                    Text(DexcomCopy.sensorCodeInfo)
                }
            }
        }
        .navigationTitle(DexcomCopy.startTitle)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) {
                if ready {
                    Button("Start") {
                        starting = true
                        Task { done(await model.startG6Session(code: code)) }
                    }
                    .disabled(starting)
                } else if code.isEmpty {
                    Button("Skip") { ready = true }
                } else {
                    Button("Next") { ready = true }.disabled(DexcomSensorEntry.sensorCode(code) == nil)
                }
            }
        }
    }
}

/// A G7's pairing code, entered twice.
private struct G7PairingForm: View {
    @Environment(AppModel.self) private var model
    let done: (DexcomResult?) -> Void
    @State private var code = ""
    @State private var verify = ""
    @State private var pairing = false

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
                    if pairing { Text(DexcomCopy.g7Pairing) }
                }
            }
        }
        .navigationTitle(DexcomCopy.g7Title)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    pairing = true
                    Task { done(await model.joinG7(code: code, verify: verify)) }
                }
                .disabled(pairing || !valid)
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
