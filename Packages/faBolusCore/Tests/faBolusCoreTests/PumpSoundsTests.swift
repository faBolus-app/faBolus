import Foundation
import Testing
@testable import faBolusCore

/// The pump sounds screen's rules: the choices offered for each kind, and the mask it marks for what changed.
@Suite struct PumpSoundsTests {
    private static let read = PumpSounds(quickBolus: 0, bolus: 0, reminders: 3, alerts: 0, alarms: 0)

    private func sounds(
        _ edit: (inout PumpSounds) -> Void = { _ in }, cgm: PumpCGMSound = .normal,
        current: PumpSounds? = PumpSoundsTests.read, currentCGM: PumpCGMSound? = .normal
    ) -> PumpSoundsChange? {
        var chosen = current ?? Self.read
        edit(&chosen)
        return PumpSoundsChange(sounds: chosen, cgm: cgm, current: current, currentCGM: currentCGM)
    }

    /// The pump's three beep volumes and vibrate for every kind, and every CGM profile the pump has.
    @Test func everyLevelIsOffered() {
        #expect(PumpSoundRules.soundChoices == [0, 1, 2, 3])
        #expect(PumpSoundRules.cgmChoices == [.normal, .vibrate, .repeatingLows, .soft])
        #expect(PumpSoundRules.snoozeChoices == [0, 10, 20, 30])
        // The pump's values for the CGM sound.
        #expect(PumpCGMSound.allCases.map(\.rawValue) == [0, 1, 2, 3])
    }

    /// Each kind marks its own bit, as Tandem's Mobi app numbers them; the CGM sound bit 7, never pumpX2's 0x40.
    @Test func eachChangeMarksItsOwnBit() {
        #expect(sounds { $0.quickBolus = 3 }?.changes == 0x02)
        #expect(sounds { $0.bolus = 3 }?.changes == 0x04)
        #expect(sounds { $0.reminders = 0 }?.changes == 0x08)
        #expect(sounds { $0.alerts = 3 }?.changes == 0x10)
        #expect(sounds { $0.alarms = 3 }?.changes == 0x20)
        #expect(sounds(cgm: .repeatingLows)?.changes == 0x80)
        let several = sounds(
            {
                $0.alerts = 3
                $0.alarms = 3
            }, cgm: .vibrate)
        #expect(several?.changes == 0xB0)
        #expect(sounds() == nil, "nothing changed")
    }

    /// Every sound is sent, so the sounds and the CGM sound must both have been read.
    @Test func bothReadsAreNeeded() {
        #expect(sounds({ $0.bolus = 3 }, current: nil) == nil)
        #expect(sounds({ $0.bolus = 3 }, currentCGM: nil) == nil)
    }

    /// A quieter beep marks its kind as any other change does.
    @Test func aQuieterBeepIsSent() {
        #expect(sounds { $0.alerts = 1 }?.changes == 0x10)
        let low = sounds { $0.reminders = 2 }
        #expect(low?.changes == 0x08 && low?.sounds.reminders == 2)
        #expect(sounds { $0.alarms = 2 }?.changes == 0x20)
        #expect(sounds(cgm: .soft)?.changes == 0x80)
    }

    /// A value past the pump's own isn't sent; one the pump already holds goes back as it is, unmarked.
    @Test func onlyOfferedChoicesAreSent() {
        #expect(sounds { $0.alarms = 4 } == nil)
        #expect(sounds { $0.alerts = 7 } == nil)
        let held = PumpSounds(quickBolus: 2, bolus: 0, reminders: 3, alerts: 4, alarms: 1)
        let change = sounds({ $0.bolus = 3 }, current: held)
        #expect(change?.changes == 0x04 && change?.sounds.quickBolus == 2 && change?.sounds.alerts == 4)
        #expect(change?.sounds.alarms == 1)
        #expect(sounds({ $0.bolus = 3 }, cgm: .soft, currentCGM: .soft)?.changes == 0x04)
    }

    /// The snooze goes only when it changed; off goes as off with no minutes.
    @Test func theSnoozeGoesWhenItChanged() {
        let on = PumpAlertSnooze(enabled: true, minutes: 20)
        #expect(PumpSnoozeChange(minutes: 20, current: on) == nil, "nothing changed")
        let off = PumpSnoozeChange(minutes: 0, current: on)
        #expect(off?.enabled == false && off?.minutes == 0)
        let ten = PumpSnoozeChange(minutes: 10, current: on)
        #expect(ten?.enabled == true && ten?.minutes == 10)
        #expect(PumpSnoozeChange(minutes: 15, current: on) == nil)
        // A snooze that is off shows off, whatever length it keeps.
        let wasOff = PumpAlertSnooze(enabled: false, minutes: 10)
        #expect(wasOff.shownMinutes == 0)
        #expect(PumpSnoozeChange(minutes: 0, current: wasOff) == nil)
        #expect(PumpSnoozeChange(minutes: 10, current: wasOff) != nil)
        #expect(PumpSnoozeChange(minutes: 30, current: nil) != nil)
    }

    @Test func theWordsNameEachSound() {
        #expect((0...2).map(PumpSoundsCopy.soundText) == ["Loud beep", "Medium beep", "Low beep"])
        #expect(PumpSoundsCopy.soundText(3) == "Vibrate")
        #expect(PumpSoundsCopy.soundText(4) == "Not known")
        #expect(PumpSoundsCopy.snoozeText(0) == "Off")
        #expect(PumpSoundsCopy.snoozeText(20) == "20 min")
    }

    /// The saved words name the snooze the read after the save found, not the one asked for.
    @Test func theSavedWordsComeFromTheReadAfter() {
        func saved(_ snooze: PumpAlertSnooze?) -> String {
            PumpSoundsCopy.saved(PumpSoundsReport(snooze: snooze, sounds: nil, cgm: nil))
        }
        #expect(saved(PumpAlertSnooze(enabled: true, minutes: 20)).contains("at 20 min"))
        #expect(saved(PumpAlertSnooze(enabled: false, minutes: 20)).contains("snooze off"))
        #expect(!saved(nil).contains("snooze"))
    }
}
