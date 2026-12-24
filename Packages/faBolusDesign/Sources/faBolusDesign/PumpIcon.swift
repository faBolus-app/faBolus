import SwiftUI
import faBolusCore

extension Bundle {
    /// Where the pump and sensor assets are, for the app's tests.
    static var faBolusDesign: Bundle { .module }
}

/// Which pump to draw. Apart from `PumpModel`, because a Mobi looks different with its tubeless cartridge, which no
/// pump message the app reads tells apart yet: `mobiTubeless` is drawn only where the caller asks for it.
public enum PumpFigure: String, CaseIterable, Sendable {
    case tslimX2 = "pump.tslim"
    case mobi = "pump.mobi"
    case mobiTubeless = "pump.mobi.tubeless"
    /// No pump paired, or one the app doesn't know.
    case neutral = "pump"

    public init(_ model: PumpModel) {
        switch model {
        case .tslimX2: self = .tslimX2
        case .mobi: self = .mobi
        case .unknown: self = .neutral
        }
    }

    /// The pump as a symbol. It takes the font's size and weight, the tint and Dynamic Type, as a system symbol does.
    public var symbol: Image { Image(rawValue, bundle: .module, label: Text(label)) }

    /// The pump in color, for 44 points and up. It changes with light and dark mode and takes no tint.
    public var picture: Image { Image(pictureName, bundle: .module, label: Text(label)) }

    var pictureName: String { rawValue + ".picture" }

    /// What VoiceOver says for the pump.
    public var label: String {
        switch self {
        case .tslimX2: return "\(PumpModel.tslimX2.displayName) pump"
        case .mobi: return "\(PumpModel.mobi.displayName) pump"
        case .mobiTubeless: return "Tubeless \(PumpModel.mobi.displayName) pump"
        case .neutral: return "Pump"
        }
    }
}

/// The paired pump's symbol, named to VoiceOver. Beside text that already names the pump, or in a tab or a `Label`, use
/// `PumpFigure(model).symbol`, whose title speaks for it.
public struct PumpIcon: View {
    let figure: PumpFigure

    // Nonisolated, as `ControlIQAutomationMark`'s is: a widget's views may build it off the main actor.
    nonisolated public init(_ figure: PumpFigure) { self.figure = figure }
    nonisolated public init(_ model: PumpModel) { self.init(PumpFigure(model)) }

    public var body: some View {
        figure.symbol.accessibilityLabel(figure.label)
    }
}

/// The paired pump's color picture, for a header card. It scales with Dynamic Type from `size`.
public struct PumpPicture: View {
    let figure: PumpFigure
    @ScaledMetric private var size: CGFloat

    public init(_ figure: PumpFigure, size: CGFloat = 72) {
        self.figure = figure
        _size = ScaledMetric(wrappedValue: size, relativeTo: .title)
    }
    public init(_ model: PumpModel, size: CGFloat = 72) { self.init(PumpFigure(model), size: size) }

    public var body: some View {
        figure.picture.resizable().scaledToFit().frame(width: size, height: size)
            .accessibilityLabel(figure.label)
    }
}

#Preview("Symbols") {
    VStack(alignment: .leading, spacing: 20) {
        ForEach(PumpFigure.allCases, id: \.self) { figure in
            HStack(spacing: 16) {
                PumpIcon(figure).font(.body)
                PumpIcon(figure).font(.title.weight(.light))
                PumpIcon(figure).font(.title.weight(.black))
                PumpIcon(figure).font(.largeTitle).symbolRenderingMode(.hierarchical)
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

#Preview("Pictures") {
    HStack { ForEach(PumpFigure.allCases, id: \.self) { PumpPicture($0) } }.padding()
}
