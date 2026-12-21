import PhoneApp
import SwiftUI
import faBolusCore
import faBolusDesign

/// The pump's own state, for a pump with no screen of its own (`hasOwnScreen == false`), as the first rows of the
/// dashboard's Details card: the phone is its display, so everything the pump would show is on the dashboard, here
/// or in a pill. A row a shown pill already says the same of is left out; with that pill removed, the row comes
/// back. Each value is the same `PumpDisplay` value the rest of the app shows, so a value past its window reads "—".
/// Pump time, always shown, is the last row; the card puts a divider after it when details rows follow.
struct ScreenlessPumpCard: View {
    let display: PumpDisplay
    @Environment(\.timeZone) private var timeZone
    /// The app, for the Control-IQ activity mark.
    var model: AppModel?
    /// The pills the dashboard shows, whose rows this card leaves out.
    var pills: Set<StatusPill> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !pills.contains(.reservoir) {
                cartridge
                Divider().padding(.leading, 14)
            }
            // Delivery says more than the basal pill only while a temp rate runs: its time left.
            if !pills.contains(.basal) || display.tempRateTimeLeft != nil {
                row("Delivery", delivery)
                Divider().padding(.leading, 14)
            }
            // The pill has no mark for a running Exercise or Sleep, so the row stays while one runs.
            if !pills.contains(.controlIQ) || model?.controlIQRunning != nil {
                controlIQRow
                Divider().padding(.leading, 14)
            }
            if !pills.contains(.iob) {
                row("Active insulin", activeInsulin)
                Divider().padding(.leading, 14)
            }
            if !pills.contains(.battery) {
                row("Pump battery", battery)
                Divider().padding(.leading, 14)
            }
            // The sensor session, where the CGM pill says how old the reading is.
            row("CGM", display.cgmSession ?? PumpDisplay.unknown)
            Divider().padding(.leading, 14)
            if !pills.contains(.lastBolus) {
                row("Last bolus", display.lastBolus.text)
                Divider().padding(.leading, 14)
            }
            row("Pump time", display.pumpClock(in: timeZone) ?? PumpDisplay.unknown)
        }
    }

    /// Control-IQ, with the mark for a running Exercise or Sleep, its wand for one a Focus or a Shortcut started.
    private var controlIQRow: some View {
        HStack {
            Text("Control-IQ").foregroundStyle(.secondary)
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
                Text("Cartridge").foregroundStyle(.secondary)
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

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .font(.subheadline).padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
