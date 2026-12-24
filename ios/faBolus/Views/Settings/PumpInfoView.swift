import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's serial, part number, model number and software, read from it as the screen opens, and each processor's
/// software, read once a connection, and the API version it reported, for a pump with no screen of its own to show
/// them on. Nothing here changes the pump.
struct PumpInfoView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section {
                if let info = model.pumpVersionInfo {
                    LabeledContent(PumpInfoCopy.serialNumber, value: PumpInfoCopy.number(info.serialNumber))
                    LabeledContent(PumpInfoCopy.partNumber, value: PumpInfoCopy.number(info.partNumber))
                    LabeledContent(PumpInfoCopy.modelNumber, value: PumpInfoCopy.number(info.modelNumber))
                    LabeledContent(PumpInfoCopy.armSoftware, value: PumpInfoCopy.number(info.armSoftwareVersion))
                    LabeledContent(PumpInfoCopy.mspSoftware, value: PumpInfoCopy.number(info.mspSoftwareVersion))
                } else if model.pumpVersionReading {
                    Text(PumpInfoCopy.reading).foregroundStyle(.secondary)
                } else {
                    Text(PumpInfoCopy.notRead).foregroundStyle(.secondary)
                }
            } footer: {
                if model.pumpVersionInfo != nil {
                    Text(model.pumpVersionReadFailed ? PumpInfoCopy.notReadAgain : PumpInfoCopy.footer)
                }
            }
            if let software = model.pumpSoftwareVersions {
                Section {
                    LabeledContent(PumpInfoCopy.armProcessor, value: PumpInfoCopy.version(software.arm))
                    LabeledContent(PumpInfoCopy.bleProcessor, value: PumpInfoCopy.version(software.ble))
                    LabeledContent(PumpInfoCopy.mspProcessor, value: PumpInfoCopy.version(software.msp))
                } header: {
                    Text(PumpInfoCopy.processorSoftware)
                } footer: {
                    Text(PumpInfoCopy.processorFooter)
                }
            }
            if let api = model.pump.apiVersion?.value {
                Section {
                    LabeledContent("API version", value: "\(api.major).\(api.minor)")
                }
            }
        }
        .navigationTitle("Pump info")
        .task { await model.refreshPumpInfo() }
    }
}
