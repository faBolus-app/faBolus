import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The pump's own state, for a pump with no screen of its own (`hasOwnScreen == false`): the phone is its
/// display, so everything the pump would show is on the dashboard, here or in a pill. A row a shown pill already
/// says the same of is left out; with that pill removed, the row comes back. Each value is the same `PumpDisplay`
/// value the rest of the app shows, so a value past its window reads "—".
struct ScreenlessPumpCard: View {
    let display: PumpDisplay
    @Environment(\.timeZone) private var timeZone
    let pumpName: String
    let wording: PumpWording
    /// The app, for the settings screens that change the pump; nil shows them read-only.
    var model: AppModel?
    /// The pills the dashboard shows, whose rows this card leaves out.
    var pills: Set<StatusPill> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(pumpName).font(.headline).padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
            if !pills.contains(.reservoir) {
                cartridge
                Divider().padding(.leading, 14)
            }
            // Delivery says more than the basal pill: a temp rate's time left.
            row("Delivery", delivery, systemImage: display.isSuspended ? "pause.circle.fill" : "waveform.path.ecg")
            Divider().padding(.leading, 14)
            // The pill has no mark for a running Exercise or Sleep, so the row stays while one runs.
            if !pills.contains(.controlIQ) || model?.controlIQRunning != nil {
                controlIQRow
                Divider().padding(.leading, 14)
            }
            if !pills.contains(.iob) {
                row("Active insulin", activeInsulin, systemImage: "drop.fill")
                Divider().padding(.leading, 14)
            }
            if !pills.contains(.battery) {
                row("Pump battery", battery, systemImage: "battery.75percent")
                Divider().padding(.leading, 14)
            }
            // The sensor session, where the CGM pill says how old the reading is.
            row("CGM", display.cgmSession ?? PumpDisplay.unknown, systemImage: "sensor.tag.radiowaves.forward")
            Divider().padding(.leading, 14)
            if !pills.contains(.lastBolus) {
                row("Last bolus", display.lastBolus.text, systemImage: "drop.triangle")
                Divider().padding(.leading, 14)
            }
            row("Pump time", display.pumpClock(in: timeZone) ?? PumpDisplay.unknown, systemImage: "clock")
            Divider().padding(.leading, 14)
            NavigationLink {
                if let model {
                    PumpSettingsView(model: model)
                } else {
                    PumpSettingsReadOnlyView(display: display)
                }
            } label: {
                Label("Pump settings", systemImage: "slider.horizontal.3").font(.subheadline)
                    .padding(.horizontal, 14).padding(.vertical, 12)
            }
        }
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
    }

    /// Control-IQ, with the mark for a running Exercise or Sleep, its wand for one a Focus or a Shortcut started.
    private var controlIQRow: some View {
        HStack {
            Label("Control-IQ", systemImage: "circle.hexagongrid").foregroundStyle(.secondary)
            Spacer()
            if let running = model?.controlIQRunning {
                ControlIQAutomationMark(activity: running, automated: model?.controlIQAutomated == running)
            }
            Text(display.controlIQText.text).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private var delivery: String {
        if display.isSuspended { return "Suspended" }
        if let temp = display.tempRate {
            return [display.basal.text, temp, display.tempRateTimeLeft].compactMap { $0 }.joined(separator: " · ")
        }
        return display.basal.text
    }

    private var activeInsulin: String {
        [display.insulinOnBoard.text, display.insulinActionLeft].compactMap { $0 }.joined(separator: " · ")
    }

    private var battery: String {
        guard let battery = display.battery else { return PumpDisplay.unknown }
        return "\(battery.percent)%" + (battery.isCharging == true ? " · charging" : "")
    }

    /// The cartridge with a gauge drawn on the model's full scale; low and empty come from the pump.
    private var cartridge: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Cartridge", systemImage: "cross.vial").foregroundStyle(.secondary)
                Spacer()
                Text([display.reservoir.text, display.cartridgeStatus].compactMap { $0 }.joined(separator: " · "))
                    .fontWeight(.medium).foregroundStyle(display.reservoirIsLow ? AppTheme.low : .primary)
            }
            if let fill = display.cartridgeFill {
                ProgressView(value: fill).tint(display.reservoirIsLow ? AppTheme.low : .teal)
                    .accessibilityLabel("Cartridge level")
            }
        }
        .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: String, systemImage: String) -> some View {
        HStack {
            Label(label, systemImage: systemImage).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
