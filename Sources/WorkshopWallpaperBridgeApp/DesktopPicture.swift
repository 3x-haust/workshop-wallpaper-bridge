import AppKit
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// A still of the playing wallpaper for macOS itself. macOS never looks at the app's window: it takes the color of
/// Stage Manager's windows, the tint of ordinary ones and the look of the menu bar from its own desktop picture.
enum DesktopPicture {
    static let folderName = "DesktopPictures"
    /// As bright as the menu bar's surroundings may be before macOS turns it into dark text on a pale band.
    static let brightestMenuBar = 130.0

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "WorkshopWallpaperBridge/\(folderName)", directoryHint: .isDirectory)
    }

    /// Where Stage Manager keeps its small windows.
    enum Strip: String { case left, right }
    /// Points from the edge of the screen: plain up to the first, the wallpaper from the second.
    static let stripWidths = (plain: 190.0, faded: 330.0)
    static let stripLevel = 0.15

    /// Stage Manager colors its small windows by the picture behind them, and keeps those colors when the picture
    /// changes until the desktop is entered again. Behind a plain dark edge they keep their own colors with any wallpaper.
    static func strip(stageManager: [String: Any]? = UserDefaults.standard.persistentDomain(forName: "com.apple.WindowManager"),
                      dock: [String: Any]? = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")) -> Strip? {
        guard stageManager?["GloballyEnabled"] as? Bool == true, stageManager?["AutoHide"] as? Bool != true else { return nil }
        return dock?["orientation"] as? String == "left" ? .right : .left
    }

    /// Another wallpaper, display or set of properties gives another name, as macOS keeps what it once read from a file.
    static func fileName(assetID: String, propertySuffix: String, displayID: String, size: CGSize, strip: Strip?) -> String {
        SystemWallpaperExtensionLibrary.choiceID(
            forAssetID: "\(assetID)\(propertySuffix)|\(displayID)|\(Int(size.width))x\(Int(size.height))|\(strip?.rawValue ?? "")"
        ) + ".jpg"
    }

    static func shaded(_ image: CGImage, strip: Strip?, width points: Double) -> CGImage? {
        guard let strip, points > 0 else { return image }
        let width = Double(image.width), height = Double(image.height), scale = width / points
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gradient = CGGradient(colorSpace: space, colorComponents: [stripLevel, stripLevel, stripLevel, 1, stripLevel, stripLevel, stripLevel, 0],
                                        locations: [0, 1], count: 2) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let plain = stripWidths.plain * scale, faded = stripWidths.faded * scale
        context.drawLinearGradient(gradient, start: CGPoint(x: strip == .left ? plain : width - plain, y: 0),
                                   end: CGPoint(x: strip == .left ? faded : width - faded, y: 0), options: .drawsBeforeStartLocation)
        return context.makeImage()
    }

    /// `menuBar` is the part of the height, from the top, that the menu bar takes.
    static func shaded(_ image: CGImage, menuBar: Double) -> CGImage? {
        let width = image.width, height = image.height, bar = max(1, Int((Double(height) * menuBar).rounded(.up)))
        guard menuBar > 0, bar < height, let strip = image.cropping(to: CGRect(x: 0, y: 0, width: width, height: bar)),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        let columns = 8, info = CGImageAlphaInfo.noneSkipLast.rawValue
        var pixels = [UInt8](repeating: 0, count: columns * 4)
        let isMeasured = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: columns, height: 1, bitsPerComponent: 8, bytesPerRow: columns * 4, space: space, bitmapInfo: info)
            else { return false }
            context.interpolationQuality = .high
            context.draw(strip, in: CGRect(x: 0, y: 0, width: columns, height: 1))
            return true
        }
        guard isMeasured else { return nil }
        var brightest = 0.0
        for column in stride(from: 0, to: columns * 4, by: 4) {
            let red = Double(pixels[column]), green = Double(pixels[column + 1]), blue = Double(pixels[column + 2])
            brightest = max(brightest, 0.2126 * red + 0.7152 * green + 0.0722 * blue)
        }
        guard brightest > brightestMenuBar else { return image }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info),
              let gradient = CGGradient(colorSpace: space, colorComponents: [0, 0, 0, 1 - brightestMenuBar / brightest, 0, 0, 0, 0], locations: [0, 1], count: 2)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height - bar), end: CGPoint(x: 0, y: height - bar * 3), options: .drawsBeforeStartLocation)
        return context.makeImage()
    }

    static func write(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        try (data as Data).write(to: url, options: .atomic)
    }

    /// Filming its own windows needs no permission.
    @MainActor
    static func film(windowNumber: Int, size: CGSize, scale: CGFloat) async -> CGImage? {
        guard #available(macOS 14.4, *), let content = try? await SCShareableContent.currentProcess,
              let window = content.windows.first(where: { Int($0.windowID) == windowNumber }) else { return nil }
        let settings = SCStreamConfiguration()
        settings.width = max(1, Int(size.width * scale))
        settings.height = max(1, Int(size.height * scale))
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
    }
}
