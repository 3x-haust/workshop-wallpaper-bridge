import AppKit
import CoreImage
import WorkshopWallpaperCore

/// How one wallpaper is played, kept per wallpaper. 50 is the neutral position of every slider but speed.
struct WallpaperAdjustments: Codable, Equatable {
    var speed = 100.0
    var position = 50.0
    var horizontal = 50.0
    var vertical = 50.0
    var zoom = 100.0
    var isFlipped = false
    var filter = WallpaperImageFilter.none
    var showsColorOptions = false
    var brightness = 50.0
    var contrast = 50.0
    var saturation = 50.0
    var hue = 50.0
    var properties: [String: WallpaperPropertyValue] = [:]
    /// Nil while nobody has chosen one for this wallpaper.
    var displayMode: WallpaperDisplayMode?

    init() {}

    /// Settings saved by an older version keep working when a new one is added.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ keyPath: WritableKeyPath<Self, Value>) {
            if let value = try? values.decodeIfPresent(Value.self, forKey: key) { self[keyPath: keyPath] = value }
        }
        read(.speed, \.speed); read(.position, \.position)
        read(.horizontal, \.horizontal); read(.vertical, \.vertical); read(.zoom, \.zoom)
        read(.isFlipped, \.isFlipped); read(.filter, \.filter); read(.showsColorOptions, \.showsColorOptions)
        read(.brightness, \.brightness); read(.contrast, \.contrast); read(.saturation, \.saturation); read(.hue, \.hue)
        read(.properties, \.properties)
        displayMode = try? values.decodeIfPresent(WallpaperDisplayMode.self, forKey: .displayMode)
    }

    /// All of it as text, for passing on.
    var sharedText: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Nil for anything but such text. Values out of reach of the sliders are brought back into it.
    init?(sharedText: String) {
        guard sharedText.utf8.count <= 262_144, let data = sharedText.data(using: .utf8),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        for path in [\Self.position, \.horizontal, \.vertical, \.brightness, \.contrast, \.saturation, \.hue] {
            value[keyPath: path] = min(max(value[keyPath: path], 0), 100)
        }
        value.speed = min(max(value.speed, 0), 200)
        value.zoom = min(max(value.zoom, 0), 200)
        self = value
    }

    /// Flipping turns the whole picture over; the sliders still move it the way they point.
    var placement: WallpaperPlacement {
        WallpaperPlacement(position: position, horizontal: horizontal, vertical: vertical, zoom: zoom, isFlipped: isFlipped)
    }

    /// Turning the color options off keeps their values but stops applying them.
    @MainActor var coreImageFilters: [CIFilter] {
        var filters = filter.coreImageFilters
        guard showsColorOptions else { return filters }
        if brightness != 50 || contrast != 50 || saturation != 50 {
            filters.append(WallpaperImageFilter.make("CIColorControls", [
                kCIInputBrightnessKey: (brightness - 50) / 100, kCIInputContrastKey: 0.5 + contrast / 100,
                kCIInputSaturationKey: saturation / 50
            ]))
        }
        if hue != 50 {
            filters.append(WallpaperImageFilter.make("CIHueAdjust", [kCIInputAngleKey: (hue - 50) / 50 * Double.pi]))
        }
        return filters
    }
}

struct WallpaperPreset: Codable, Equatable, Identifiable {
    var name: String
    var adjustments: WallpaperAdjustments
    var id: String { name }
}

enum WallpaperImageFilter: String, Codable, CaseIterable {
    case none, vividContrast, vividDark, colorBoost, shadowBoost, moonlight, warm, cool, faded, sepia, mono, noir

    @MainActor var coreImageFilters: [CIFilter] {
        switch self {
        case .none: []
        case .vividContrast: [Self.controls(contrast: 1.18, saturation: 1.3)]
        case .vividDark: [Self.controls(brightness: -0.08, contrast: 1.2, saturation: 1.25)]
        case .colorBoost: [Self.make("CIVibrance", ["inputAmount": 1.0])]
        case .shadowBoost: [Self.make("CIGammaAdjust", ["inputPower": 0.75])]
        case .moonlight:
            [Self.controls(brightness: -0.08, contrast: 1.05, saturation: 0.55), Self.tint(red: 0.78, green: 0.9, blue: 1.2)]
        case .warm: [Self.tint(red: 1.1, green: 1, blue: 0.84)]
        case .cool: [Self.tint(red: 0.86, green: 0.98, blue: 1.12)]
        case .faded: [Self.controls(brightness: 0.05, contrast: 0.82, saturation: 0.75)]
        case .sepia: [Self.make("CISepiaTone", [kCIInputIntensityKey: 0.85])]
        case .mono: [Self.controls(saturation: 0)]
        case .noir: [Self.controls(brightness: -0.04, contrast: 1.4, saturation: 0)]
        }
    }

    static func make(_ name: String, _ parameters: [String: Any]) -> CIFilter {
        CIFilter(name: name, parameters: parameters)!
    }

    private static func controls(brightness: Double = 0, contrast: Double = 1, saturation: Double = 1) -> CIFilter {
        make("CIColorControls", [
            kCIInputBrightnessKey: brightness, kCIInputContrastKey: contrast, kCIInputSaturationKey: saturation
        ])
    }

    private static func tint(red: CGFloat, green: CGFloat, blue: CGFloat) -> CIFilter {
        make("CIColorMatrix", [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0)
        ])
    }
}

@MainActor
protocol AdjustableWallpaperContent: AnyObject {
    func applyAdjustments(_ adjustments: WallpaperAdjustments)
}

/// Mirrors and recolors whatever the wallpaper draws.
@MainActor
final class WallpaperAdjustmentView: NSView {
    let content: NSView
    private var isFlippedHorizontally = false

    init(content: NSView) {
        self.content = content
        super.init(frame: content.frame)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ adjustments: WallpaperAdjustments) {
        isFlippedHorizontally = adjustments.isFlipped
        updateMirroring()
        contentFilters = adjustments.coreImageFilters
        (content as? AdjustableWallpaperContent)?.applyAdjustments(adjustments)
    }

    override func layout() {
        super.layout()
        updateMirroring()
    }

    /// AppKit anchors view layers at a corner, so mirroring must also move the content back into view.
    private func updateMirroring() {
        guard let layer else { return }
        let offset = (1 - 2 * layer.anchorPoint.x) * bounds.width
        layer.sublayerTransform = isFlippedHorizontally
            ? CATransform3DTranslate(CATransform3DMakeScale(-1, 1, 1), -offset, 0, 0)
            : CATransform3DIdentity
    }
}

/// Property values the user changed, readable from the scene and web loaders on any thread.
final class WallpaperPropertyOverrides: @unchecked Sendable {
    static let shared = WallpaperPropertyOverrides()
    private let lock = NSLock()
    private var values: [String: [String: WallpaperPropertyValue]] = [:]

    func set(_ properties: [String: WallpaperPropertyValue], projectDirectory: String) {
        lock.withLock { values[Self.key(URL(filePath: projectDirectory))] = properties.isEmpty ? nil : properties }
    }

    func properties(projectDirectory: URL) -> [String: WallpaperPropertyValue] {
        lock.withLock { values[Self.key(projectDirectory)] ?? [:] }
    }

    static func cacheSuffix(of asset: WallpaperAsset) -> String {
        shared.properties(projectDirectory: URL(filePath: asset.projectDirectory)).cacheSuffix
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}

extension Dictionary where Key == String, Value == WallpaperPropertyValue {
    /// Distinguishes rendered videos of the same scene made with different values.
    var cacheSuffix: String {
        guard !isEmpty else { return "" }
        var hash: UInt64 = 0xcbf29ce484222325
        for (key, value) in sorted(by: { $0.key < $1.key }) {
            for byte in "\(key)=\(value.argument)\n".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        }
        return "-p" + String(hash, radix: 16)
    }
}
