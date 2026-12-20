import PhoneApp
import SwiftUI
import faBolusCore

/// The Actions tab, for a pump with no screen of its own, as Tandem's Mobi app has one: stopping and resuming
/// insulin, loading a cartridge, and a temp rate. A t:slim does these on its own screen and gets no tab.
struct ActionsView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationStack {
            // Redrawn as time passes, not only when a reading changes: a temp rate read too long ago (during a
            // link loss, say) is shown marked as old, never as current.
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                Form {
                    if model.managesInsulin { InsulinSection(model: model) }
                    if model.offersTempBasal {
                        Section {
                            NavigationLink {
                                TempBasalView(model: model)
                            } label: {
                                LabeledContent(TempBasalCopy.title, value: tempRateValue)
                            }
                            .disabled(!model.canOpenTempBasal)
                        } footer: {
                            if model.pump.link == .connected, !model.canOpenTempBasal, let why = tempRateClosed {
                                Text(why)
                            }
                        }
                    }
                }
                .navigationTitle("Actions")
            }
        }
    }

    /// Why the Temp Rate entry is closed while connected.
    private var tempRateClosed: String? {
        if model.pump.profile == nil { return TempBasalCopy.needsProfile }
        if (model.pump.alerts?.value ?? []).contains(where: \.isMalfunction) { return TempBasalCopy.malfunction }
        if model.insulinStopped { return TempBasalCopy.resumeFirst }
        return nil
    }

    /// What the entry says: on with its percent, off, or the last one known marked as old.
    private var tempRateValue: String {
        switch model.tempRateState {
        case .running(let rate): return "\(TempBasalCopy.running), \(rate.percent)%"
        case .runningRateNotRead(let last): return TempBasalCopy.onRateNotRead(last?.percent)
        case .none: return TempBasalCopy.off
        case .unknown(let last): return TempBasalCopy.old(last?.percent)
        }
    }
}
