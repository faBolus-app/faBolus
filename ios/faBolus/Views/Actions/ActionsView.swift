import PhoneApp
import SwiftUI
import faBolusCore

/// The Actions tab, for a pump with no screen of its own, in the order of Tandem's Mobi app's: Stop insulin (or
/// Resume insulin), Exercise and Sleep, Sleep schedules, Temp rate and Load cartridge, then whether a Focus and
/// Shortcuts may start Exercise and Sleep. A t:slim does these on its own screen and gets no tab.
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
                    if model.offersControlIQActivities { activitiesSection }
                    if model.offersSleepSchedules {
                        Section {
                            NavigationLink {
                                SleepSchedulesView(model: model)
                            } label: {
                                LabeledContent("Sleep schedules", value: model.sleepSchedulesSummary)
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
                                LabeledContent("Temp rate", value: tempRateValue)
                            }
                            .disabled(!model.canOpenTempBasal)
                        } footer: {
                            if model.pump.link == .connected, !model.canOpenTempBasal, let why = tempRateClosed {
                                Text(why)
                            }
                        }
                    }
                    // The cartridge steps stop and resume insulin, so the row needs that row too.
                    if model.managesInsulin, model.managesCartridge {
                        Section {
                            NavigationLink(LoadCartridgeView.title) { LoadCartridgeView(model: model) }
                                .disabled(model.pump.link != .connected)
                        }
                    }
                    if model.offersControlIQActivities { focusSection }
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

    /// Whether a Focus and faBolus's Shortcuts actions may start and stop Exercise and Sleep (off until the user
    /// turns it on), what the Focus asks for now, and how to set one up. faBolus stops only what it started for
    /// the Focus.
    private var focusSection: some View {
        Section {
            Toggle("Focus and Shortcuts", isOn: followsFocus)
            if model.settings.controlIQFollowsFocus {
                LabeledContent("Your Focus asks for", value: focusAsks)
            }
        } footer: {
            Text(model.settings.controlIQFollowsFocus ? Self.focusOnFooter : Self.focusOffFooter)
        }
    }

    /// Both switches on in one Focus is refused, and shown so.
    private var focusAsks: String {
        if model.controlIQFocusAsksBoth { return "Both, so neither" }
        return model.controlIQFocusAsksFor.map(ControlIQActivityCopy.name) ?? "Neither"
    }

    private static let focusOffFooter =
        "Off: neither a Focus nor a Shortcut changes anything on the pump. When on, a Focus with faBolus's filter "
        + "starts Exercise or Sleep, and faBolus's Shortcuts actions work: see Settings › Shortcuts & workouts."
    private static let focusOnFooter =
        "In iOS Settings › Focus, add faBolus's filter and turn on Control-IQ Sleep or Exercise. faBolus starts "
        + "it once the switch above could be used, never after the Focus ends, and stops it when the Focus ends "
        + "only if faBolus started it. A Focus with both on starts neither; turning this off leaves whatever runs "
        + "as it is."

    private var followsFocus: Binding<Bool> {
        Binding(
            get: { model.settings.controlIQFollowsFocus }, set: { model.settings.controlIQFollowsFocus = $0 })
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
