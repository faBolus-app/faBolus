import Foundation
import faBolusCore

/// Where the Debug menu's sound test is.
public enum PumpSoundTestStep: Sendable, Hashable {
    case idle
    case setting
    case playing
    case puttingBack

    public var isRunning: Bool { self != .idle }
}

#if DEBUG
/// The kinds of sound the test sets: one, or all at once.
public enum PumpSoundTestKind: Sendable, Hashable, CaseIterable {
    case all
    case category(PumpSoundCategory)
    case cgm

    public static let allCases: [Self] = [.all] + PumpSoundCategory.allCases.map(Self.category) + [.cgm]

    public var title: String {
        switch self {
        case .all: return "Every kind"
        case .category(let category): return PumpSoundsCopy.categoryTitle(category)
        case .cgm: return PumpSoundsCopy.cgmTitle
        }
    }

    /// The sounds it can be set to, loudest first, each with what it asks of the pump. Every kind at once gives the
    /// CGM alerts their nearest: the pump keeps one quieter beep for them.
    public var choices: [PumpSoundTestChoice] {
        switch self {
        case .cgm:
            return PumpSoundRules.cgmChoices.map {
                PumpSoundTestChoice(title: PumpSoundsCopy.cgmText($0), ask: PumpSoundsAsk(cgm: $0))
            }
        case .category(let category):
            return PumpSoundOption.allCases.map {
                PumpSoundTestChoice(
                    title: PumpSoundsCopy.soundText($0.rawValue), ask: PumpSoundsAsk(sounds: [category: $0]))
            }
        case .all:
            return PumpSoundOption.allCases.map { option in
                let cgm: PumpCGMSound =
                    switch option {
                    case .beep: .normal
                    case .mediumBeep, .lowBeep: .soft
                    case .vibrate: .vibrate
                    }
                let sounds = Dictionary(uniqueKeysWithValues: PumpSoundCategory.allCases.map { ($0, option) })
                return PumpSoundTestChoice(
                    title: PumpSoundsCopy.soundText(option.rawValue), ask: PumpSoundsAsk(sounds: sounds, cgm: cgm))
            }
        }
    }
}

public struct PumpSoundTestChoice: Sendable, Hashable, Identifiable {
    public let title: String
    public let ask: PumpSoundsAsk
    public var id: String { title }
}

public enum PumpSoundTestCopy {
    public static let title = "Pump sound test"
    public static let button = "Set it, beep the pump, put it back"
    public static let footer =
        "The pump can't be told to play an alarm, an alert or any other kind: its one command is Find My Pump's beep, "
        + "and whether that beep follows any of these settings isn't known. Start with every kind, loud then low. If "
        + "they sound the same, it follows none, and only a real alert will tell. If they differ, try one kind at a "
        + "time to find which it follows.\n\nEach test takes about 15 seconds. A real alarm meanwhile uses the test's "
        + "sound, and an alert on this phone doesn't change. Keep faBolus open until your own sounds are back."

    public static func step(_ step: PumpSoundTestStep) -> String? {
        switch step {
        case .idle: return nil
        case .setting: return "Setting the pump's sounds…"
        case .playing: return "The pump should be making its sound now."
        case .puttingBack: return "Putting your own sounds back…"
        }
    }

    public static let unavailable = "Connect a Mobi first. A t:slim's sounds are set on the pump."
    public static let busy = "Nothing was sent: the pump is out of reach, or busy with a bolus or another change."
    public static let notSet = "The pump didn't take that sound, so nothing was played."
    public static let notPlayed = "The pump took the sound but not the beep command."
    public static let played = "The pump took the sound and the beep command."
    public static let back = "Your own sounds are back."
    public static let notBack =
        "Your own sounds may not be back yet, so the pump may be quieter than you expect. Check Pump sounds & "
        + "volume."
}

extension AppModel {
    /// How long each wait for the pump to take the sounds may last: longer than a new connection holds back writes
    /// no Mobi is on record taking.
    private static let pumpSoundTestWait: Double = 45

    /// Sets what `ask` names, makes the pump beep (Find My Pump) and puts the pump's own sounds back. The setting and
    /// the putting back are a Focus's, so what was there is saved before anything is sent, and goes back after a
    /// drop or a relaunch too, with a notice if it can't. Returns what to say.
    public func testPumpSound(_ ask: PumpSoundsAsk) async -> String {
        guard offersPumpSounds, offersFindMyPump, pump.link == .connected else { return PumpSoundTestCopy.unavailable }
        guard !pumpSoundTestStep.isRunning, !pumpSoundsShortcutRunning, !pumpSoundsFocusPlanner.isSending,
            !pumpSoundsFocusPlanner.isPending, !findMyPumpSending, !ask.isEmpty,
            AccessPolicy.evaluate(.findMyPump, surface: .phoneUI, context: access).allowed
        else { return PumpSoundTestCopy.busy }
        pumpSoundTestStep = .setting
        defer { pumpSoundTestStep = .idle }
        environment.settingsDefaults.set(true, forKey: Self.pumpSoundsTestedKey)
        pumpSoundTestOutcome = nil
        pumpSoundTestStartedAt = now
        pumpSoundTestAsk = ask
        pumpSoundsFocusChanged()
        await waitForPumpSounds()
        let set = pumpSoundTestOutcome
        var said = set == nil || set == .notSent ? PumpSoundTestCopy.busy : PumpSoundTestCopy.notSet
        if set == .done || set == .unchanged {
            pumpSoundTestStep = .playing
            if await session.findMyPump() == .accepted {
                said = PumpSoundTestCopy.played
                // Tandem's app keeps its button locked this long for the beep.
                await environment.wait(Self.findMyPumpLock)
            } else {
                said = PumpSoundTestCopy.notPlayed
            }
        }
        pumpSoundTestStep = .puttingBack
        // Whatever happened: a set that wasn't confirmed may still have reached the pump.
        pumpSoundTestAsk = nil
        pumpSoundsFocusChanged()
        await waitForPumpSounds()
        // With a Focus on, what goes back is the Focus's sounds, which the planner then holds.
        let left =
            pumpSoundsFocusPlanner.isPending || pumpSoundsFocusPlanner.isSending
            || (pumpSoundsSource == .test && pumpSoundsFocusPlanner.holdsChanges)
        forgetSettledSoundTest()
        return "\(said) \(left ? PumpSoundTestCopy.notBack : PumpSoundTestCopy.back)"
    }

    private func waitForPumpSounds() async {
        let until = now.addingTimeInterval(Self.pumpSoundTestWait)
        while pumpSoundsFocusPlanner.isPending || pumpSoundsFocusPlanner.isSending, now < until {
            await environment.wait(0.5)
        }
    }
}
#endif
