import Foundation

/// Which of the iPhone's Macs something is about, decided apart from the radio so it can be tested. Every Mac shares one
/// Bluetooth central, whose callbacks name only a device or a service.
public struct MacPlace: Sendable, Equatable {
    public let slot: Int
    public let isPaired: Bool
    /// The service it looks for, while it isn't connected.
    public let looksFor: String?
    /// The device its Mac was last seen as.
    public let known: UUID?

    public init(slot: Int, isPaired: Bool, looksFor: String?, known: UUID?) {
        self.slot = slot
        self.isPaired = isPaired
        self.looksFor = looksFor
        self.known = known
    }

    /// The place a device found belongs to, by the services it says it has. The scan is for the services looked for
    /// alone, so with one place looking it is that one's, whatever the device says.
    public static func finding(_ said: [String], in places: [MacPlace]) -> Int? {
        let looking = places.filter { $0.looksFor != nil }
        return looking.first { said.contains($0.looksFor ?? "") }?.slot ?? (looking.count == 1 ? looking[0].slot : nil)
    }

    /// The places the Mac just paired in `slot` had before. A Mac has one iPhone, by its newest keys, so an earlier place
    /// of the same Mac would never connect again.
    public static func before(_ slot: Int, in places: [MacPlace]) -> [Int] {
        guard let known = places.first(where: { $0.slot == slot })?.known else { return [] }
        return places.filter { $0.slot != slot && $0.isPaired && $0.known == known }.map(\.slot)
    }
}
