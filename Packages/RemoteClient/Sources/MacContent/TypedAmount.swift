import Foundation
import RemoteClient
import faBolusCore

/// The amount as typed into the bolus screen's field, held against what the entry counts. The two can differ while
/// typing (over a limit, between the pump's steps, not a number); the dose isn't confirmed until they agree.
extension DoseDraft {
    /// The entry is grams of carbs; otherwise units, of insulin or of food's insulin.
    public func isInGrams(_ facts: ClientFacts) -> Bool { mode == .carbs && !facts.carbsOff }

    private func milliunits() -> Int { mode == .units ? unitsMilliunits : foodMilliunits }

    /// What counts, as the field shows it: empty at nothing entered.
    public func typedText(_ facts: ClientFacts) -> String {
        if isInGrams(facts) { return carbsGrams == 0 ? "" : "\(carbsGrams)" }
        return milliunits() == 0 ? "" : String(format: "%.2f", Double(milliunits()) / 1000)
    }

    /// Takes what is typed, held to the limits and the steps. Nothing typed, or no number, counts as nothing.
    public mutating func take(_ text: String, _ facts: ClientFacts) {
        // Taking the same amount again would forget the answers given for it.
        guard !agrees(text, facts) else { return }
        let value = Self.number(text) ?? 0
        if isInGrams(facts) {
            // Whole grams, never rounded up to more than was typed.
            setFood(Int(value), facts)
        } else if mode == .units {
            setUnits(Int((value * 1000).rounded()), facts)
        } else {
            setFood(Int((value * 1000).rounded()), facts)
        }
    }

    /// What is typed is exactly what counts.
    public func agrees(_ text: String, _ facts: ClientFacts) -> Bool {
        guard let value = text.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Self.number(text) else {
            return false
        }
        return isInGrams(facts) ? value == Double(carbsGrams) : (value * 1000).rounded() == Double(milliunits())
    }

    /// Beside the field while the two differ; `nil` once they agree.
    public func typedNote(_ text: String, _ facts: ClientFacts) -> String? {
        guard !agrees(text, facts) else { return nil }
        guard Self.number(text) != nil else { return "Enter a number" }
        let counted = isInGrams(facts) ? "\(carbsGrams) g" : formatUnits(Double(milliunits()) / 1000)
        return "This counts as \(counted). Press Return to use it."
    }

    /// "1.5" or "1,5". Nothing with a sign or a second separator, and nothing past what any dose can be, so a slip
    /// isn't read as another amount.
    static func number(_ text: String) -> Double? {
        let plain = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard plain.wholeMatch(of: /[0-9]{1,3}(\.[0-9]*)?|\.[0-9]+/) != nil else { return nil }
        return Double(plain.hasSuffix(".") ? String(plain.dropLast()) : plain)
    }
}
