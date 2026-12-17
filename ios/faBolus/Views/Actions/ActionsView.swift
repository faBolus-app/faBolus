import PhoneApp
import SwiftUI
import faBolusCore

/// The Actions tab, for a pump with no screen of its own, as Tandem's Mobi app has one: stopping and resuming
/// insulin, loading a cartridge, Control-IQ's Exercise and Sleep and its sleep schedules, and a temp rate. A
/// t:slim does these on its own screen and gets no tab.
struct ActionsView: View {
    @Bindable var model: AppModel
    @State private var activityMessage: String?
    @State private var switching = false

    var body: some View {
        NavigationStack {
            // Redrawn as time passes, not only when a reading changes: a temp rate read too long ago (during a
            // link loss, say) is shown marked as old, never as current.
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                Form {
                    if model.managesInsulin { InsulinSection(model: model) }
                    if model.offersControlIQActivities {
                        activitiesSection
                        focusSection
                    }
                    if model.offersSleepSchedules {
                        Section {
                            NavigationLink {
                                SleepSchedulesView(model: model)
                            } label: {
                                LabeledContent(SleepScheduleCopy.title, value: model.sleepSchedulesSummary)
                            }
                            .disabled(!model.canOpenSleepSchedules)
                        } footer: {
                            if model.pump.link == .connected, let closed = model.sleepSchedulesClosed {
                                Text(SleepScheduleCopy.closed(closed))
                            }
                        }
                    }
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

    /// Exercise and Sleep, each a switch that shows what the pump reports. A tap sends the change at once, as in
    /// Tandem's app; what it says afterwards comes from the pump's next read. A read too old to count as current
    /// still shows, each switch marked as old and closed.
    private var activitiesSection: some View {
        Section {
            ForEach(ControlIQSwitch.allCases, id: \.self) { activity in
                Toggle(isOn: switchBinding(activity)) {
                    Text(
                        model.oldControlIQActivity == nil
                            ? ControlIQActivityCopy.name(activity) : ControlIQActivityCopy.old(activity))
                    if let status = model.controlIQFocusStatus(activity) { Text(status) }
                }
                .disabled(switching || !model.canSwitchControlIQActivity)
                .disabled(switching || !model.canSwitchControlIQActivity)
            }
        } footer: {
            if model.pump.link == .connected, let closed = model.controlIQActivitiesClosed {
                Text(ControlIQActivityCopy.closed(closed))
            } else if let activityMessage {
                Text(activityMessage)
            } else if model.pump.link == .connected, let held = model.controlIQWriteHeld {
                Text(held)
            }
        }
        // A reason the switches closed for replaces the last result, unless that result is a change the pump
        // may not have made and no read has settled yet: that warning stays until one has.
        .onChange(of: model.controlIQActivitiesClosed) { _, closed in
            if closed != nil, model.controlIQWriteSettled { activityMessage = nil }
        }
    }

    /// What a Focus asks of Control-IQ, and how to set one up. faBolus stops only what it started for the Focus.
    private var focusSection: some View {
        Section {
            LabeledContent(
                "Your Focus asks for",
                value: model.controlIQFocusAsksFor.map(ControlIQActivityCopy.name) ?? "Neither")
        } footer: {
            Text(
                "To have a Focus start Sleep or Exercise, add faBolus’s filter to it in iOS Settings → Focus and turn on Control-IQ Sleep or Control-IQ Exercise. faBolus starts it once the pump is connected and the switch above could be used, never after the Focus ends, and stops it when the Focus ends if faBolus started it."
            )
        }
    }

    private func switchBinding(_ activity: ControlIQSwitch) -> Binding<Bool> {
        Binding(
            get: { model.controlIQSwitchIsOn(activity) },
            set: { on in
                switching = true
                activityMessage = nil
                Task {
                    activityMessage = await model.setControlIQActivity(activity, on: on).message
                    switching = false
                }
            })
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
