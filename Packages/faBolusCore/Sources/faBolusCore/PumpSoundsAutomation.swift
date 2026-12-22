import Foundation

/// The pump's sounds and its CGM alerts' sound together, as each write carries them.
public struct PumpSoundsSetting: Sendable, Hashable {
    public var sounds: PumpSounds
    public var cgm: PumpCGMSound

    public init(sounds: PumpSounds, cgm: PumpCGMSound) {
        self.sounds = sounds
        self.cgm = cgm
    }
}

/// How a write of the sounds made with no tap went.
public enum PumpSoundsAutomationOutcome: Sendable, Hashable {
    /// Nothing was sent: the pump out of reach, a bolus, another sounds save, or no longer wanted.
    case notSent
    /// The pump's sounds couldn't be read first, so nothing was sent.
    case notRead
    /// The pump already had them so.
    case unchanged
    /// The pump refused, or kept something else.
    case refused
    case unconfirmed
    /// Taken, and read back as asked.
    case done
}

/// A write of the sounds made with no tap: how it went, and what the pump held before it, nil when not read.
public struct PumpSoundsAutomationResult: Sendable, Hashable {
    public let outcome: PumpSoundsAutomationOutcome
    public let read: PumpSoundsSetting?

    public init(_ outcome: PumpSoundsAutomationOutcome, read: PumpSoundsSetting? = nil) {
        self.outcome = outcome
        self.read = read
    }
}

/// What a Focus or a Shortcut asks of the pump's sounds, each kind on its own: one left out keeps the pump's own.
public struct PumpSoundsAsk: Sendable, Hashable, Codable {
    public var sounds: [PumpSoundCategory: PumpSoundOption]
    public var cgm: PumpCGMSound?

    public init(sounds: [PumpSoundCategory: PumpSoundOption] = [:], cgm: PumpCGMSound? = nil) {
        self.sounds = sounds
        self.cgm = cgm
    }

    public var isEmpty: Bool { sounds.isEmpty && cgm == nil }

    /// The kinds in which `chosen` differs from `read`: what a save on the sounds screen changed.
    public init(from read: PumpSoundsSetting, to chosen: PumpSoundsSetting) {
        self.init(cgm: chosen.cgm == read.cgm ? nil : chosen.cgm)
        for category in PumpSoundCategory.allCases where chosen.sounds[category] != read.sounds[category] {
            sounds[category] = PumpSoundOption(rawValue: chosen.sounds[category])
        }
    }

    /// `setting` with the kinds asked for set.
    public func applied(to setting: PumpSoundsSetting) -> PumpSoundsSetting {
        var next = setting
        for (category, option) in sounds { next.sounds[category] = option.rawValue }
        if let cgm { next.cgm = cgm }
        return next
    }

    /// Each kind asked for and its sound, in the sounds screen's order.
    public var summary: String {
        var parts = PumpSoundCategory.allCases.compactMap { category in
            sounds[category].map {
                "\(PumpSoundsCopy.categoryTitle(category)): \(PumpSoundsCopy.soundText($0.rawValue))"
            }
        }
        if let cgm { parts.append("\(PumpSoundsCopy.cgmTitle): \(PumpSoundsCopy.cgmText(cgm))") }
        return parts.joined(separator: ". ")
    }
}

/// The pump's sounds following an iPhone Focus, on a pump whose sounds are set from the phone. Tandem's Mobi app has
/// nothing like it. The write is the sounds screen's own; this decides when one goes and what it puts back.
///
/// The rules:
/// - A Focus turning on sets the kinds of sound its filter names, once, and leaves the rest.
/// - When it ends, each of those goes back to what it was before, unless it no longer holds what faBolus set: one
///   changed since is the user's. One Focus following another keeps the sounds from before the first.
/// - What was there before is saved before the write goes, so a relaunch can't lose it.
/// - A set goes only while iOS has lately said the Focus is on. Putting back waits for the pump as long as it takes:
///   a pump left quiet is the failure that matters.
/// - A write the pump doesn't confirm is tried once more, then given up and the user told.
/// - Turning the setting off puts back what a Focus changed, for the same reason.
public struct PumpSoundsFocusPlanner: Sendable, Hashable, Codable {
    /// One kind's sound before a Focus, and every sound faBolus has sent for it since: a write the pump never
    /// confirmed leaves it unsure which of them it holds.
    struct Hold<Sound: Sendable & Hashable & Codable>: Sendable, Hashable, Codable {
        var before: Sound
        var sent: Set<Sound>
    }

    struct Holds: Sendable, Hashable, Codable {
        var sounds: [PumpSoundCategory: Hold<PumpSoundOption>] = [:]
        var cgm: Hold<PumpCGMSound>?
        var isEmpty: Bool { sounds.isEmpty && cgm == nil }

        /// These with `new` over them, keeping every sound sent.
        func adding(_ new: Holds) -> Holds {
            var next = self
            for (category, hold) in new.sounds {
                let sent = hold.sent.union(sounds[category]?.sent ?? [])
                next.sounds[category] = Hold(before: hold.before, sent: sent)
            }
            if let hold = new.cgm { next.cgm = Hold(before: hold.before, sent: hold.sent.union(cgm?.sent ?? [])) }
            return next
        }
    }

    public struct Conditions: Sendable, Hashable {
        /// The paired pump's sounds are set from the phone.
        public var offered: Bool
        /// The user turned on Focus and Shortcuts for the sounds.
        public var enabled: Bool
        /// A write could go now: connected, the phone not read-only, no bolus.
        public var ready: Bool
        /// When iOS last said which Focus is on.
        public var focusReadAt: Date?

        public init(offered: Bool, enabled: Bool, ready: Bool, focusReadAt: Date?) {
            self.offered = offered
            self.enabled = enabled
            self.ready = ready
            self.focusReadAt = focusReadAt
        }
    }

    /// A write to make now. It is dropped if the Focus changes before it goes.
    public struct Send: Sendable, Hashable {
        let ask: PumpSoundsAsk
        let holds: Holds
        let turn: Int

        /// What the pump's sounds should be, given what it holds now.
        public func target(from read: PumpSoundsSetting) -> PumpSoundsSetting { resolve(read).target }

        func resolve(_ read: PumpSoundsSetting) -> (target: PumpSoundsSetting, holds: Holds) {
            var target = read
            var next = Holds()
            for category in PumpSoundCategory.allCases {
                // A value past the pump's named sounds is left alone: it couldn't be put back.
                guard let current = PumpSoundOption(rawValue: read.sounds[category]) else { continue }
                let one = Self.one(current, hold: holds.sounds[category], ask: ask.sounds[category])
                target.sounds[category] = one.sound.rawValue
                next.sounds[category] = one.hold
            }
            let cgm = Self.one(read.cgm, hold: holds.cgm, ask: ask.cgm)
            target.cgm = cgm.sound
            next.cgm = cgm.hold
            return (target, next)
        }

        private static func one<Sound>(_ current: Sound, hold: Hold<Sound>?, ask: Sound?) -> (
            sound: Sound, hold: Hold<Sound>?
        ) {
            var own = current
            if let hold, hold.sent.contains(current) { own = hold.before }
            let sound = ask ?? own
            return (sound, sound == own ? nil : Hold(before: own, sent: [sound]))
        }
    }

    public enum Step: Sendable, Hashable {
        case nothing
        /// A set waits only for iOS to say again which Focus is on.
        case readFocus
        case send(Send)
    }

    /// What to tell: in the logbook always, and as a notice when it failed.
    public enum Report: Sendable, Hashable {
        case set(PumpSoundsAsk)
        case putBack
        case notSet(PumpSoundsAsk)
        case notPutBack

        public var isFailure: Bool {
            switch self {
            case .set, .putBack: return false
            case .notSet, .notPutBack: return true
            }
        }
    }

    public static let maxTries = 2
    /// How long before another try, so a pump that doesn't answer isn't asked on every event.
    public static let retryAfter: TimeInterval = 60

    /// What the Focus asks for, as last seen.
    private var asked = PumpSoundsAsk()
    /// What of it is still faBolus's to set: less the kinds the user has changed since.
    private var ask = PumpSoundsAsk()
    private var holds = Holds()
    /// The last change of Focus hasn't reached the pump yet.
    public private(set) var isPending = false
    /// The `turn` of the write that is out; nil with none.
    private var sendingTurn: Int?
    private var tries = 0
    private var retryAt: Date?
    /// Counts changes of what is wanted, so an answer to an older write isn't taken for the current one's.
    private var turn = 0

    public init() {}

    public var isSending: Bool { sendingTurn != nil }

    /// A Focus's sounds are on the pump, or may be.
    public var holdsChanges: Bool { !holds.isEmpty }

    /// After a relaunch no write is out; one that was is settled by the read before the next.
    public func relaunched() -> PumpSoundsFocusPlanner {
        var next = self
        next.sendingTurn = nil
        next.retryAt = nil
        return next
    }

    /// Another pump, or none: what was held was the last one's. A Focus already on sets nothing on the new one.
    public func forgettingThePump() -> PumpSoundsFocusPlanner {
        var next = PumpSoundsFocusPlanner()
        next.asked = asked
        next.turn = turn + 1
        return next
    }

    /// The Focus, the pump or the settings changed.
    public mutating func update(asks: PumpSoundsAsk, conditions: Conditions, now: Date) -> Step {
        let wanted = conditions.enabled ? asks : PumpSoundsAsk()
        if wanted != asked {
            asked = wanted
            ask = wanted
            turn += 1
            tries = 0
            retryAt = nil
            // Whatever the pump: a launch hears of the Focus before it knows what the pump offers, and an end
            // dropped then would leave the pump quiet.
            isPending = !(ask.isEmpty && holds.isEmpty)
        }
        guard isPending, !isSending, conditions.offered, conditions.ready else { return .nothing }
        if let retryAt, now < retryAt { return .nothing }
        if !ask.isEmpty {
            let recent = conditions.focusReadAt.map {
                now.timeIntervalSince($0) <= ControlIQFocusPlanner.focusReadFor
            }
            guard recent == true else { return .readFocus }
        }
        sendingTurn = turn
        return .send(Send(ask: ask, holds: holds, turn: turn))
    }

    /// Just before `send` goes, having read `read`: whether it is still wanted. If so what it is about to change is
    /// held first, to be saved before the pump can take it.
    public mutating func willSend(_ send: Send, over read: PumpSoundsSetting) -> Bool {
        guard isPending, sendingTurn == send.turn, send.turn == turn else { return false }
        holds = holds.adding(send.resolve(read).holds)
        return true
    }

    /// `send` ended with `result`.
    public mutating func sent(_ send: Send, result: PumpSoundsAutomationResult, now: Date) -> Report? {
        // Another pump since: nothing of this one's is held.
        guard sendingTurn == send.turn else { return nil }
        sendingTurn = nil
        let settled = result.outcome == .done || result.outcome == .unchanged
        if settled, let read = result.read { holds = send.resolve(read).holds }
        guard send.turn == turn else {
            // The Focus changed while it was out: what it set may be all there is left to undo.
            isPending = !(ask.isEmpty && holds.isEmpty)
            return nil
        }
        switch result.outcome {
        case .done:
            isPending = false
            return ask.isEmpty ? .putBack : .set(ask)
        case .unchanged:
            isPending = false
            return nil
        case .notSent:
            retryAt = now.addingTimeInterval(Self.retryAfter)
            return nil
        case .notRead, .unconfirmed:
            tries += 1
            retryAt = now.addingTimeInterval(Self.retryAfter)
            guard tries >= Self.maxTries else { return nil }
        case .refused: break
        }
        // Given up, with what was held kept: the end of the next Focus tries again to put it back.
        isPending = false
        return ask.isEmpty ? .notPutBack : .notSet(ask)
    }

    /// The user set these kinds another way (the sounds screen, a Shortcut): they are the user's now, neither set
    /// again nor put back for this Focus.
    public mutating func userChanged(_ changed: PumpSoundsAsk) {
        guard !changed.isEmpty else { return }
        for category in changed.sounds.keys {
            ask.sounds[category] = nil
            holds.sounds[category] = nil
        }
        if changed.cgm != nil {
            ask.cgm = nil
            holds.cgm = nil
        }
        turn += 1
        if ask.isEmpty, holds.isEmpty { isPending = false }
    }
}

/// faBolus's words for the pump's sounds set by a Focus or a Shortcut.
public enum PumpSoundsAutomationCopy {
    public static let toggle = "Focus and Shortcuts"
    public static let offFooter =
        "Off: neither a Focus nor a Shortcut changes the pump's sounds. When on, a Focus with faBolus's filter can set "
        + "each kind of sound while it lasts, and the Set Pump Sounds action works in Shortcuts."
    public static let onFooter =
        "In iOS Settings › Focus, add faBolus's filter and choose a sound for each kind you want changed. When the "
        + "Focus ends, faBolus puts back what was there before, unless you changed it since. A Shortcut's sounds stay "
        + "until something changes them. Turning this off puts back what a Focus changed."

    /// The sounds screen's line on what a Focus has changed or still has to.
    public static func status(pending: Bool, holdsChanges: Bool) -> String? {
        if pending { return "Waiting to change the pump's sounds for your Focus" }
        return holdsChanges ? "Your Focus has changed some of these sounds" : nil
    }

    public static func title(_ report: PumpSoundsFocusPlanner.Report) -> String {
        switch report {
        case .set: return "Pump sounds set for your Focus"
        case .putBack: return "Pump sounds put back"
        case .notSet: return "Pump sounds not set"
        case .notPutBack: return "Pump sounds not put back"
        }
    }

    public static func body(_ report: PumpSoundsFocusPlanner.Report) -> String {
        switch report {
        case .set(let ask): return "\(ask.summary). faBolus puts back what was there when the Focus ends."
        case .putBack: return "Your Focus no longer asks for them, so the pump has its own sounds again."
        case .notSet(let ask):
            return
                "The pump didn't confirm the sounds your Focus asks for (\(ask.summary)). Check Pump sounds & volume."
        case .notPutBack:
            return "Your Focus no longer asks for them, but the pump didn't confirm its own sounds. It may still be "
                + "quieter than you expect: check Pump sounds & volume."
        }
    }

    // MARK: A Shortcut's answer

    public static let nothingAsked = "Every sound was left at No Change, so nothing was sent."
    public static let notOffered = "faBolus sets the sounds only of a pump with no screen of its own. Nothing was sent."
    public static let noPump = "faBolus has no pump paired. Nothing was sent."
    public static let off = "Nothing was sent: Focus and Shortcuts is off in faBolus's Pump sounds & volume."
    public static let notConnected = "Nothing was sent: faBolus isn't connected to the pump."
    public static let notAllowed = "Nothing was sent: faBolus is read-only on this phone."
    public static let cancelled = "Nothing was sent: the run was stopped before it could send."

    public static func shortcutTitle(succeeded: Bool) -> String {
        succeeded ? "Pump sounds set by a Shortcut" : "Pump sounds not set by a Shortcut"
    }

    public static func answer(_ outcome: PumpSoundsAutomationOutcome, ask: PumpSoundsAsk) -> String {
        switch outcome {
        case .done: return "The pump's sounds are set. \(ask.summary)."
        case .unchanged: return "The pump already had these sounds. \(ask.summary)."
        case .notSent: return "Nothing was sent: the pump is out of reach, or busy with a bolus or another change."
        case .notRead: return "Nothing was sent: the pump didn't answer a read of its sounds."
        case .refused: return "The pump didn't take the change. Check Pump sounds & volume in faBolus."
        case .unconfirmed: return "The pump didn't confirm the change. Check Pump sounds & volume in faBolus."
        }
    }
}
