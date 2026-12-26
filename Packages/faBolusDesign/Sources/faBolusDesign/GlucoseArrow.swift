import CoreText
import SwiftUI

/// A trend arrow beside a larger glucose number, level with the middle of its digits. On the number's own baseline it
/// would sit low, as smaller text does. For a row aligned on `.firstTextBaseline`, where whatever else is beside the
/// number stays on the baseline. An arrow in the same text as the number needs none of this: the font centers it.
public struct GlucoseArrow: View {
    private let arrow: String
    private let digits: CGFloat
    @ScaledMetric private var size: CGFloat

    /// `size` grows with `style`, as text of that style does. `digits` is the number's size as it is drawn.
    public init(_ arrow: String, size: CGFloat, relativeTo style: Font.TextStyle = .body, beside digits: CGFloat) {
        self.arrow = arrow
        self.digits = digits
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    public var body: some View {
        Text(arrow).font(.system(size: size)).alignmentGuide(.firstTextBaseline) {
            $0[.firstTextBaseline] + Self.middle("0") * digits - Self.middle(arrow) * size
        }
    }

    /// How far over the baseline the middle of `text` is drawn in the system's font, as a part of its size. Measured,
    /// since the double arrows come from another font and sit lower than the rest.
    private static func middle(_ text: String) -> CGFloat {
        guard let font = CTFontCreateUIFontForLanguage(.system, 100, nil) else { return 0 }
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
        return CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).midY / 100
    }
}
