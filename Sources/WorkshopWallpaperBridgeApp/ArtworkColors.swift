import CoreGraphics
import Foundation
import ImageIO

/// The colors wallpapers get with the cover of the playing song.
struct ArtworkColors: Equatable, Sendable {
    typealias Color = SIMD3<Double>
    var primary = Color.zero, secondary = Color.zero, tertiary = Color.zero, text = Color.zero, highContrast = Color.zero

    var all: [Color] { [primary, secondary, tertiary, text, highContrast] }
    static func hex(_ color: Color) -> String {
        "#" + [color.x, color.y, color.z].map { String(format: "%02X", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    init() {}

    /// The most common color comes first, then the most common ones that differ from it; text is what reads best on it.
    init(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return }
        var sums: [Int: (count: Double, color: Color)] = [:]
        for start in stride(from: 0, to: pixels.count, by: 4) where pixels[start + 3] > 127 {
            let red = Int(pixels[start]), green = Int(pixels[start + 1]), blue = Int(pixels[start + 2])
            let key = (red >> 4) << 8 | (green >> 4) << 4 | blue >> 4
            sums[key, default: (0, .zero)].count += 1
            sums[key]!.color += Color(Double(red), Double(green), Double(blue)) / 255
        }
        let colors = sums.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }.map { $0.value.color / $0.value.count }
        guard let first = colors.first else { return }
        func distance(_ left: Color, _ right: Color) -> Double { let d = left - right; return (d * d).sum().squareRoot() }
        primary = first
        secondary = colors.first { distance($0, first) > 0.3 } ?? colors.max { distance($0, first) < distance($1, first) } ?? first
        tertiary = colors.first { distance($0, first) > 0.25 && distance($0, secondary) > 0.25 } ?? secondary
        func light(_ color: Color) -> Double {
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.x) + 0.7152 * linear(color.y) + 0.0722 * linear(color.z)
        }
        func contrast(_ left: Color, _ right: Color) -> Double { (max(light(left), light(right)) + 0.05) / (min(light(left), light(right)) + 0.05) }
        highContrast = contrast(Color(repeating: 1), first) >= contrast(.zero, first) ? Color(repeating: 1) : .zero
        text = [secondary, tertiary].first { contrast($0, first) >= 4.5 } ?? highContrast
    }
}
