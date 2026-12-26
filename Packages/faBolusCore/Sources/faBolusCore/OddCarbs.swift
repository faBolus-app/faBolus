import Foundation

/// Tia mode: every carb amount is an odd number of grams, on the phone, the Live Activity and the watch. Zero
/// stays zero (no carbs: a correction only). An even amount moves one gram the way the user chose, so a 5 g
/// step dials 5, 9, 15, 19 rounding down, or 5, 11, 15, 21 rounding up. The composer refuses an even amount,
/// so a remote that hasn't heard of the setting yet can't dose one.
public struct OddCarbs: Sendable, Hashable {
    public enum Rounding: String, Codable, Sendable, CaseIterable {
        case down, up
    }

    public var rounding: Rounding

    public init(rounding: Rounding) { self.rounding = rounding }

    /// Whether Tia mode takes `grams` as they are: zero, or a whole odd number.
    public static func accepts(_ grams: Double) -> Bool {
        guard grams.isFinite, grams >= 0 else { return false }
        if grams == 0 { return true }
        guard grams == grams.rounded(), grams < Double(Int.max) else { return false }
        return Int(grams) % 2 == 1
    }

    /// `grams` as Tia mode takes them: zero and odd amounts unchanged, an even one a gram down or up. Never
    /// below 1 (2 rounds down to 1, not to no carbs) and never above `max`: an even amount at `max` rounds down
    /// whatever the setting.
    public func apply(_ grams: Int, max: Int = .max) -> Int {
        guard grams > 0, grams % 2 == 0 else { return grams }
        if rounding == .up, grams < max { return grams + 1 }
        return grams - 1
    }

    /// The amount a step of `step` grams up or down from `grams` comes to: the step's multiples, each made odd
    /// by `apply`, so stepping never drifts off them. Stepping down from the smallest reaches zero; stepping up
    /// stops at the largest odd amount within `max`.
    public func step(from grams: Int, by step: Int, up: Bool, max: Int) -> Int {
        let step = Swift.max(1, step)
        let top = max % 2 == 0 ? max - 1 : max
        if up {
            var k = Swift.max(0, grams / step)
            while k * step <= max {
                let candidate = apply(k * step, max: max)
                if candidate > grams { return candidate }
                k += 1
            }
            return Swift.max(grams, top)
        }
        var k = Swift.max(0, grams / step + 1)
        while k > 0 {
            k -= 1
            let candidate = apply(Swift.min(k * step, max), max: max)
            if candidate < grams { return candidate }
        }
        return 0
    }
}
