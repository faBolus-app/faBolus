#if DEBUG
import Foundation
import PumpScript

/// The practice pump: the scripted pump set up for someone to use the app with, in the simulator or without a pump.
/// Debug builds only.
extension MockPump {
    public enum PracticeModel: String, CaseIterable, Sendable {
        case tslim, mobi
        public var name: String { self == .mobi ? "Mobi" : "t:slim X2" }
    }

    /// Something for the practice pump to do, from the Debug menu or as the app opens.
    public enum Scenario: String, CaseIterable, Sendable {
        case lows, alarm, fillTubing, outOfReach, backInReach, clear

        public var name: String {
            switch self {
            case .lows: return "Raise three low alerts"
            case .alarm: return "Raise an occlusion alarm"
            case .fillTubing: return "Hold its button at the next tubing fill"
            case .outOfReach: return "Go out of reach"
            case .backInReach: return "Come back in reach"
            case .clear: return "Clear its alerts"
            }
        }
    }

    /// A pump with three hours of readings, from past the chart's top to an urgent low, so every color and both edges show,
    /// ending near its current reading. A Mobi also has Control-IQ on and a G7 running, which its own screens need.
    public convenience init(practising model: PracticeModel, origin: Date = Date()) {
        self.init(origin: origin, profile: model == .mobi ? .mobi() : .tslimX2())
        pump.raisesNotices = true
        // The pump's clock is local time from 2008, as the phone's is now.
        let local = origin.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: origin))
        pump.wallClockAtStart = UInt32(local - 1_199_145_600)
        for i in 0..<36 {
            let mgdl = 182 + Int(138 * sin(Double(i) / 6))
            _ = pump.appendHistory(
                typeId: 256, at: pump.wallClockAtStart - 60 - UInt32((35 - i) * 300),
                body: [UInt8](repeating: 0, count: 6) + [UInt8(mgdl & 0xff), UInt8(mgdl >> 8)])
        }
        guard model == .mobi else { return }
        pump.controlIQEnabled = true
        pump.controlIQWeight = 154
        pump.controlIQTotalDailyInsulin = 40
        pump.cgmSensorType = 3
        pump.cgmSessionSecondsLeft = 400_000
        pump.reservoirUnits = 35
    }

    public func run(_ scenario: Scenario) {
        switch scenario {
        case .lows:
            // Control-IQ low, then the pump's fixed low and low glucose: what one low can raise.
            pump.glucose = (52, 60)
            pump.alertBitmap |= 1 << 51
            pump.cgmAlertBitmap |= 1 << 1 | 1 << 3
        case .alarm: pump.alarmBitmap |= 1 << 2
        case .fillTubing:
            // Pressed from here, as the tubing step waits for the pump's own button and covers this menu. It waits up
            // to ten minutes for a fill to start, then holds the button for 6 seconds.
            Task { @MainActor in
                for _ in 0..<600 where pump.fillTubingStatus == nil { try? await Task.sleep(for: .seconds(1)) }
                guard pump.fillTubingStatus != nil else { return }
                try? await Task.sleep(for: .seconds(8))
                pump.holdPumpButton(true)
                try? await Task.sleep(for: .seconds(6))
                pump.holdPumpButton(false)
            }
        case .outOfReach: transport.pumpWalksAway()
        case .backInReach: transport.pumpComesBack()
        case .clear:
            pump.alertBitmap = 0
            pump.alarmBitmap = 0
            pump.cgmAlertBitmap = 0
            pump.glucose = (120, 60)
        }
    }
}
#endif
