// Why the watch gave no bolus, in faBolus's words: `PumpSession`'s own for the same step where it has some.

enum WatchedBolusReason {
    /// lead/'s lb_why, and ledger/'s own from 240.
    static func text(_ why: UInt8) -> String {
        switch why {
        case 1: "The pump's clock couldn't be read. Nothing was delivered."
        case 2: "Cancelled before the bolus was sent to the pump."
        case 3: "The pump took back the bolus permission, so nothing was delivered."
        case 4: "The pump refused bolus permission."
        case 5: "Bolus permission wasn't sent. Nothing was delivered."
        case 6: "No answer to bolus permission. Nothing was delivered."
        case 7: "The pump's active insulin couldn't be read again. Nothing was delivered."
        case 8:
            "Active insulin rose while the bolus was starting, so it wasn't started. Check the last bolus, then review "
                + "the dose again."
        case 9: "The bolus couldn't be recorded, so it wasn't started."
        case 10: "Too long passed since the bolus was confirmed, so it wasn't started."
        case 11: "The pump refused the bolus."
        case 12: "The bolus wasn't sent. Nothing was delivered."
        case 13: "Insulin is stopped, so nothing was delivered. Resume it before you bolus."
        case 240: "The watch stopped before sending the bolus to the pump."
        case 241: "Pump history shows this bolus was never delivered."
        case 242: "The pump shows this bolus never started, so nothing was delivered."
        default: "Nothing was delivered."
        }
    }
}
