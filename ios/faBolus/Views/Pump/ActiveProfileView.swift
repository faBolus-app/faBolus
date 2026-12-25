import PhoneApp
import SwiftUI
import faBolusCore

/// The active profile as the pump last reported it, read-only, for a pump whose profiles aren't edited from the
/// phone.
struct ActiveProfileView: View {
    let display: PumpDisplay

    var body: some View {
        Form {
            Section {
                ForEach(profileRows, id: \.0) { row in LabeledContent(row.0, value: row.1) }
                if let profile {
                    ForEach(Array(profile.segments.enumerated()), id: \.offset) { _, segment in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(time(segment.startMinute)).font(.subheadline.weight(.semibold))
                            Text(segmentText(segment, carbEntry: profile.carbEntryEnabled)).font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                if profile == nil { Text("Read from the pump once it connects.") }
            }
        }
        .navigationTitle("Active profile")
    }

    private var profile: InsulinDeliveryProfile? { display.pump.profile?.value }

    private var profileRows: [(String, String)] {
        guard let profile else { return [] }
        return [
            ("Name", profile.name.isEmpty ? "—" : profile.name),
            ("Insulin duration", "\(profile.insulinDurationMinutes / 60) h \(profile.insulinDurationMinutes % 60) m"),
            ("Carbs", profile.carbEntryEnabled ? "On" : "Off")
        ]
    }

    private func time(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }

    private func segmentText(_ s: InsulinDeliveryProfile.Segment, carbEntry: Bool) -> String {
        var parts: [String] = []
        if let basal = s.basalUnitsPerHour { parts.append(String(format: "Basal %.2f U/hr", basal)) }
        if carbEntry, let ratio = s.carbRatio { parts.append(String(format: "1 U : %.0f g", ratio)) }
        if let isf = s.insulinSensitivity { parts.append("Correction factor \(display.unit.format(mgdl: isf))") }
        if let target = s.targetMgdl { parts.append("Target \(display.unit.format(mgdl: target))") }
        return parts.joined(separator: " · ")
    }
}
