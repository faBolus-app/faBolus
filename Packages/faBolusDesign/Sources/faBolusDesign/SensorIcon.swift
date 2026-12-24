import SwiftUI
import faBolusCore

/// Which CGM sensor to draw, seen from above as it's worn.
public enum SensorFigure: String, CaseIterable, Sendable {
    case dexcomG6 = "sensor.g6"
    case dexcomG7 = "sensor.g7"
    case libre2 = "sensor.libre"
    /// A sensor that isn't known, or a source that serves more than one, such as Dexcom Share.
    case generic = "sensor"

    /// The sensor the pump reports.
    public init(_ sensor: PumpCGMSession.Sensor?) {
        switch sensor {
        case .g6: self = .dexcomG6
        case .g7: self = .dexcomG7
        case .libre2: self = .libre2
        case .some(.none), .unknown, nil: self = .generic
        }
    }

    /// A sensor type offered on the phone.
    public init(_ choice: CGMSensorChoice) {
        switch choice {
        case .g6: self = .dexcomG6
        case .g7: self = .dexcomG7
        }
    }

    /// The sensor as a symbol. It takes the font's size and weight, the tint and Dynamic Type, as a system symbol does.
    public var symbol: Image { Image(rawValue, bundle: .module, label: Text(label)) }

    /// What VoiceOver says for the sensor.
    public var label: String {
        switch self {
        case .dexcomG6: return "Dexcom G6 sensor"
        case .dexcomG7: return "Dexcom G7 sensor"
        case .libre2: return "Libre 2 sensor"
        case .generic: return "CGM sensor"
        }
    }
}

/// A CGM sensor's symbol, named to VoiceOver. Beside text that already names the sensor, or in a `Label`, use
/// `SensorFigure(sensor).symbol`, whose title speaks for it.
public struct SensorIcon: View {
    let figure: SensorFigure

    // Nonisolated, as `PumpIcon`'s is: a widget's views may build it off the main actor.
    nonisolated public init(_ figure: SensorFigure) { self.figure = figure }

    public var body: some View {
        figure.symbol.accessibilityLabel(figure.label)
    }
}

#Preview {
    VStack(alignment: .leading, spacing: 20) {
        ForEach(SensorFigure.allCases, id: \.self) { figure in
            HStack(spacing: 16) {
                SensorIcon(figure).font(.caption)
                SensorIcon(figure).font(.title.weight(.light))
                SensorIcon(figure).font(.title.weight(.black))
                SensorIcon(figure).font(.largeTitle).symbolRenderingMode(.hierarchical)
                Label {
                    Text(figure.label)
                } icon: {
                    figure.symbol
                }
            }
        }
    }
    .foregroundStyle(AppTheme.insulin)
    .padding()
}
