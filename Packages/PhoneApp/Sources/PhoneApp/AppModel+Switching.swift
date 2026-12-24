// The pump between this phone and the Pebble: which holds it, and moving it (`PumpSession+Switching`).

import Foundation
import PumpSession
import faBolusCore

extension AppModel {
    /// The pump is read through the watch, or both say they have it: this phone doesn't dose.
    public var watchHasPump: Bool { pumpHolder != .phone }

    /// There's a pump here to give, and a connected watch has said that it can hold one. Or both say they have it, and
    /// it may stay the watch's.
    public var offersGivingToWatch: Bool {
        guard pairing != nil, watchCanHoldPump else { return false }
        switch pumpHolder {
        case .phone, .both: return true
        case .watch: return false
        }
    }

    func pumpHolderChanged() async {
        let was = pairing
        let before = pumpHolder
        pumpHolder = await session.holder
        watchCanHoldPump = await session.watchCanHoldPump
        pairing = await session.pairing
        guard pumpHolder != before || pairing != was else { return }
        // The same pump, reached another way, keeps what's known of it.
        if let was, was.trustedSerial == nil || was.trustedSerial != pairing?.trustedSerial {
            let now = pairing
            await pumpGone()
            pairing = now
        }
        linkFailure = nil
        pump = await session.state
        recompute()
        await settingsChanged()
    }

    /// Lets go of the pump so that the watch can pair with it. Returns why not, or nil.
    public func giveToWatch() async -> String? { Self.words(await session.giveToWatch(), whose: "faBolus") }

    /// The watch lets go of the pump, to pair with it here. Returns why not, or nil. `withoutAnswer`: the user was told
    /// that the watch doesn't answer (`takeWithoutAnswerBody`) and goes on.
    public func takeFromWatch(withoutAnswer: Bool = false) async -> TakeRefusal? {
        let answer = await session.takeFromWatch(withoutAnswer: withoutAnswer)
        if answer == .noAnswer { return .noAnswer }
        return Self.words(answer, whose: "The watch").map(TakeRefusal.kept)
    }

    public enum TakeRefusal: Equatable, Sendable {
        case kept(String)
        /// The watch can't be asked. The user may go on without it.
        case noAnswer
    }

    static func words(_ answer: LetGoAnswer, whose: String) -> String? {
        switch answer {
        case .letGo: return nil
        case .keptForBolus: return "\(whose) keeps the pump while a bolus or another change is under way."
        case .keptForUnknownBolus: return "\(whose) keeps the pump until the last bolus's outcome is known."
        case .notDeleted: return "\(whose) couldn't delete its pairing. Try again."
        case .noAnswer: return "The watch doesn't answer."
        }
    }

    // MARK: What the screens say

    public var giveTitle: String {
        if case .both = pumpHolder { return "Leave the pump with the watch?" }
        return "Give the pump to the watch?"
    }
    /// What giving it away means, and what the watch needs next.
    public var giveBody: String {
        if case .both = pumpHolder {
            return "This iPhone deletes its own pairing and shows the pump through the watch. Nothing can bolus from "
                + "it or the watch while the watch has the pump. To bolus, use the pump."
        }
        let model = pairing?.model ?? .unknown
        let how =
            model.capabilities.repairNeedsChargingPad
            ? "The pump has to be on its charging pad, and the watch asks for its pairing code."
            : "The watch asks for a new pairing code: on the pump, Options → Device Settings → Bluetooth → Pair Device."
        return "faBolus lets go of the pump, and then the watch pairs with it. \(how) This iPhone goes on showing the "
            + "pump through the watch, but nothing can bolus from it or the watch while the watch has the pump. To bolus, "
            + "use the pump."
    }
    public static let takeTitle = "Use this iPhone with the pump?"
    public static let takeBody =
        "The watch lets go of the pump, and then you pair this iPhone with it. Until then nothing shows its alerts."
    public static let takeWithoutAnswerTitle = "The watch doesn't answer"
    public static let takeWithoutAnswerBody =
        "You can pair this iPhone with the pump anyway. That ends the watch's pairing."
}

/// Who holds the pump, in words.
public enum PumpHolderCopy {
    public static func give(_ holder: PumpHolder) -> String {
        if case .both = holder { return "Leave it with the watch" }
        return "Give the pump to the watch"
    }

    public static func held(_ holder: PumpHolder, paired: Bool) -> String {
        switch holder {
        case .phone: return paired ? "This iPhone" : "Nobody"
        case .watch(nil): return "Nobody"
        case .watch: return "The watch"
        case .both: return "Both say they do"
        }
    }

    /// The dashboard's card, while this iPhone doesn't have the pump to itself.
    public static func title(_ holder: PumpHolder) -> String {
        switch holder {
        case .phone, .watch(nil): return "No device has the pump"
        case .watch: return "The watch has the pump"
        case .both: return "Choose who has the pump"
        }
    }

    public static func explanation(_ holder: PumpHolder) -> String? {
        switch holder {
        case .phone: return nil
        case .watch(nil):
            return
                "This iPhone let go of the pump, and the watch hasn't paired with it yet. On the watch, open faBolus, "
                + "hold Select on the details page and choose Connect a pump."
        case .watch(let held?):
            let link: String
            switch held.link {
            case .ready: link = "It's connected to the pump."
            case .away: link = "It isn't connected to the pump now."
            case .refused: link = "The pump no longer takes its pairing. Pair one of the two again."
            }
            return "\(link) This iPhone shows the pump through the watch, and can't bolus or change anything on it."
        case .both:
            return "The watch paired with the pump, and this iPhone has a pairing of its own. Until you choose one, "
                + "this iPhone only shows the pump."
        }
    }
}
