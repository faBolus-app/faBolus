import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's serial, part number, model number and software, read from it as the screen opens, for a pump with no
/// screen of its own to show them on. Nothing here changes the pump.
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
                if model.pumpVersionInfo != nil { Text(PumpInfoCopy.footer) }
            }
        }
        .navigationTitle(PumpInfoCopy.title)
        .task { await model.refreshPumpInfo() }
    }
}
