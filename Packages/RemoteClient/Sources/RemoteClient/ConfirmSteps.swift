/// The deliberate confirmation: 1, then 2, then 3. A wrong one starts over.
public struct ConfirmSteps: Sendable, Hashable {
    public static let count = 3
    public private(set) var done = 0
    public init() {}

    /// True when this was the last one, in order.
    public mutating func tap(_ step: Int) -> Bool {
        done = step == done + 1 ? step : (step == 1 ? 1 : 0)
        guard done == Self.count else { return false }
        done = 0
        return true
    }
}
