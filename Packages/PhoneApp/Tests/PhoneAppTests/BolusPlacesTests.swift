import Foundation
import RemoteHost
import Testing
import faBolusCore

@testable import PhoneApp

/// Where you can bolus: what each place's one control shows is what a dose from it gets, and changing one changes no other.
@MainActor
@Suite struct BolusPlacesTests {
    static let places: [BolusPlace] = [.phone, .garmin, .appleWatch, .liveActivity, .mac(0), .mac(1)]

    /// Every combination of the stored permissions and read-only switches.
    private func eachCombination(_ body: (AppSettings, String) throws -> Void) throws {
        for bits in 0..<128 {
            let suite = "bolus-places-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let s = AppSettings(defaults: defaults)
            s.phoneReadOnly = bits & 1 != 0
            s.remotesReadOnly = bits & 2 != 0
            s.garminBolusEnabled = bits & 4 != 0
            s.liveActivityBolusEnabled = bits & 8 != 0
            s.macsMayBolus = Set([0, 1].filter { bits & (16 << $0) != 0 })
            s.appleWatchBolusEnabled = bits & 64 != 0
            try body(s, String(bits, radix: 2))
        }
    }

    /// The real gate's answer to a bolus from `place`.
    private func gate(_ s: AppSettings, _ place: BolusPlace) -> Bool {
        let context: AccessPolicy.AccessContext
        let surface: AccessPolicy.Surface
        switch place {
        case .phone: (context, surface) = (s.access(capabilities: .tslimX2), .phoneUI)
        case .liveActivity: (context, surface) = (s.access(capabilities: .tslimX2), .liveActivity)
        case .garmin:
            context = s.remoteSettings(for: .watch, capabilities: .tslimX2, freshness: .standard).access
            surface = .garmin
        case .appleWatch:
            context = s.remoteSettings(for: .appleWatch, capabilities: .tslimX2, freshness: .standard).access
            surface = .appleWatch
        case .mac(let slot):
            context = s.remoteSettings(for: .mac(slot), capabilities: .tslimX2, freshness: .standard).access
            surface = .mac
        }
        return AccessPolicy.evaluate(.deliverBolus, surface: surface, context: context).allowed
    }

    @Test func eachControlShowsWhatTheGateDoes() throws {
        try eachCombination { s, bits in
            for place in Self.places { #expect(s.mayBolus(from: place) == gate(s, place), "\(place), \(bits)") }
        }
    }

    @Test func changingOneChangesNoOther() throws {
        for place in Self.places {
            for allowed in [true, false] {
                try eachCombination { s, bits in
                    let before = Self.places.map { s.mayBolus(from: $0) }
                    let held = s.phoneReadOnly
                    s.setMayBolus(allowed, from: place)
                    for (other, was) in zip(Self.places, before) where other != place {
                        // The Live Activity goes with this iPhone's own view only.
                        if place == .phone, other == .liveActivity {
                            #expect(!s.mayBolus(from: other) || allowed, "\(bits)")
                            continue
                        }
                        #expect(s.mayBolus(from: other) == was, "\(place) \(allowed), \(other), \(bits)")
                        #expect(gate(s, other) == was)
                    }
                    let expected = place == .liveActivity ? allowed && !held : allowed
                    #expect(s.mayBolus(from: place) == expected, "\(place) \(allowed), \(bits)")
                    #expect(gate(s, place) == expected)
                }
            }
        }
    }

    /// The switch that held every remote is lifted by allowing one, and the permissions behind it go with it, so none comes
    /// back later either.
    @Test func allowingOneTakesAwayWhatWasHeldBack() throws {
        let suite = "bolus-places-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: defaults)
        s.garminBolusEnabled = true
        s.appleWatchBolusEnabled = true
        s.macsMayBolus = [0]
        s.remotesReadOnly = true
        s.setMayBolus(true, from: .mac(1))
        let again = AppSettings(defaults: defaults)
        #expect(!again.remotesReadOnly && !again.garminBolusEnabled && !again.appleWatchBolusEnabled)
        #expect(again.macsMayBolus == [1])
    }
}
