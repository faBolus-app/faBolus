import SwiftUI
import Testing
import faBolusCore

@testable import faBolusDesign

@MainActor @Suite struct GlucoseArrowTests {
    /// Drawn beside the number as the screens draw it, every arrow's middle is the digits' middle.
    @Test(arguments: [
        GlucoseTrend.flat, .rising, .falling, .up, .down, .upUp, .downDown
    ])
    func theArrowIsLevelWithTheDigits(trend: GlucoseTrend) throws {
        for (digits, size) in [(56.0, 28.0), (40, 20), (28, 20)] {
            let row = HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: "120").font(.system(size: digits, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 1, green: 0, blue: 0))
                GlucoseArrow(trend.rawValue, size: size, beside: digits)
                    .foregroundStyle(Color(red: 0, green: 0, blue: 1))
            }
            let renderer = ImageRenderer(content: row.background(.black))
            renderer.scale = 4
            let image = try #require(renderer.cgImage)
            let number = try #require(middle(of: image, channel: 0))
            let arrow = try #require(middle(of: image, channel: 2))
            #expect(abs(number - arrow) / 4 < 0.75, "\(trend) at \(size) beside \(digits)")
        }
    }

    /// The middle row of what is drawn in one of the image's colors.
    private func middle(of image: CGImage, channel: Int) -> Double? {
        let width = image.width
        var pixels = [UInt8](repeating: 0, count: width * image.height * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard
                let context = CGContext(
                    data: bytes.baseAddress, width: width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        let rows = (0..<image.height).filter { y in
            (0..<width).contains { x in
                let at = (y * width + x) * 4
                return pixels[at + channel] > 128 && pixels[at + 2 - channel] < 100
            }
        }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        return Double(top + bottom) / 2
    }
}
