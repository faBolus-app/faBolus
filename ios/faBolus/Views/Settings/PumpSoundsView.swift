import PhoneApp
import SwiftUI
import faBolusCore

/// The pump's own sounds and its snooze, for a pump with no screen of its own, following Tandem's Mobi app's Pump
/// Sounds screen: a beep or vibrate for each kind of sound, the CGM alerts' sound, and the snooze, saved together.
/// The screen says that these are the pump's alone, apart from faBolus's alerts on the phone. What shows is what the
/// pump reports, read when the screen opens and again after each save.
struct PumpSoundsView: View {
    @Bindable var model: AppModel
    @State private var chosen: [PumpSoundCategory: Int] = [:]
    @State private var cgm: PumpCGMSound?
    @State private var snoozeMinutes: Int?
    @State private var message: String?
    @State private var working = false

    var body: some View {
        Form {
            Section {
                soundPicker(.bolus)
                soundPicker(.quickBolus)
            } footer: {
                if !read { Text(PumpSoundsCopy.notRead) }
            }
            Section(PumpSoundsCopy.alertsHeader) {
                Picker(
                    PumpSoundsCopy.snoozeTitle, selection: Binding(get: { shownSnooze }, set: { snoozeMinutes = $0 })
                ) {
                    ForEach(snoozeChoices, id: \.self) { Text(PumpSoundsCopy.snoozeText($0)).tag($0) }
                }
                soundPicker(.alarms)
                soundPicker(.alerts)
                Picker(PumpSoundsCopy.cgmTitle, selection: Binding(get: { shownCGM }, set: { cgm = $0 })) {
                    ForEach(cgmChoices, id: \.self) { Text(PumpSoundsCopy.cgmText($0)).tag($0) }
                }
                soundPicker(.reminders)
            }
            Section {
                Button(PumpSoundsCopy.save) { save() }
                    .disabled(working || !changed || !model.canEditPumpAlerts)
            } footer: {
                Text(PumpSoundsCopy.footer)
            }
            if let message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(PumpSoundsCopy.title)
        .task { await model.refreshPumpSounds() }
    }

    /// All three reads are in: Save needs them, as every sound is sent each time.
    private var read: Bool { model.pumpSounds != nil && model.pumpCGMSound != nil && model.pumpSnooze != nil }

    private func soundPicker(_ category: PumpSoundCategory) -> some View {
        Picker(
            PumpSoundsCopy.categoryTitle(category),
            selection: Binding(get: { shownSounds[category] }, set: { chosen[category] = $0 })
        ) {
            ForEach(
                withHeld(PumpSoundRules.soundChoices, model.pumpSounds?[category], shownSounds[category]), id: \.self
            ) {
                Text(PumpSoundsCopy.soundText($0)).tag($0)
            }
        }
    }

    /// The pump's sounds with the user's choices over them; a beep for each before the read.
    private var shownSounds: PumpSounds {
        let beep = PumpSoundOption.beep.rawValue
        var sounds =
            model.pumpSounds ?? PumpSounds(quickBolus: beep, bolus: beep, reminders: beep, alerts: beep, alarms: beep)
        for (category, sound) in chosen { sounds[category] = sound }
        return sounds
    }
    private var shownCGM: PumpCGMSound { cgm ?? model.pumpCGMSound ?? .normal }
    private var shownSnooze: Int { snoozeMinutes ?? model.pumpSnooze?.shownMinutes ?? 0 }

    /// Tandem's CGM sounds, and the pump's own if it is one the app doesn't offer, so it shows as it is.
    private var cgmChoices: [PumpCGMSound] {
        let held = [model.pumpCGMSound, shownCGM].compactMap { $0 }.filter { !PumpSoundRules.cgmChoices.contains($0) }
        return PumpSoundRules.cgmChoices + Array(Set(held)).sorted { $0.rawValue < $1.rawValue }
    }
    private var snoozeChoices: [Int] {
        withHeld(PumpSoundRules.snoozeChoices, model.pumpSnooze?.shownMinutes, shownSnooze)
    }

    private var changed: Bool {
        read
            && (PumpSnoozeChange(minutes: shownSnooze, current: model.pumpSnooze) != nil
                || PumpSoundsChange(
                    sounds: shownSounds, cgm: shownCGM, current: model.pumpSounds, currentCGM: model.pumpCGMSound)
                    != nil)
    }

    private func save() {
        working = true
        message = nil
        Task {
            let result = await model.savePumpSounds(snoozeMinutes: shownSnooze, sounds: shownSounds, cgm: shownCGM)
            message = result.message
            followPump(result.after)
            working = false
        }
    }

    /// The choices go back to the pump's own: those read after a save where it brought them, which the app's
    /// mirrored copy can lag, otherwise the last reported.
    private func followPump(_ after: PumpSoundsReport?) {
        chosen = [:]
        if let sounds = after?.sounds {
            for category in PumpSoundCategory.allCases { chosen[category] = sounds[category] }
        }
        cgm = after?.cgm
        snoozeMinutes = after?.snooze?.shownMinutes
    }
}

/// `choices`, with the pump's own values (its last report, and the read after a save) added in order when they
/// aren't among them, so a value the pump holds shows as it is.
private func withHeld(_ choices: [Int], _ held: Int?...) -> [Int] {
    let extra = Set(held.compactMap { $0 }).subtracting(choices)
    return extra.isEmpty ? choices : (choices + extra).sorted()
}
