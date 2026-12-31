import Foundation

enum ScenePostProcessing: String, Codable, CaseIterable, Sendable { case off = "disabled", standard = "enabled", ultra }

/// How much work goes into drawing scenes, with the steps the original has.
struct RenderQuality: Codable, Equatable, Sendable {
    enum Antialiasing: String, Codable, CaseIterable, Sendable {
        /// Four is the most OpenGL draws with on Apple silicon; one would already be rounded up to two.
        case none, x2, x4
        var samples: Int32 { switch self { case .none: 0; case .x2: 2; case .x4: 4 } }
    }
    enum Textures: String, Codable, CaseIterable, Sendable { case full, half, automatic }
    enum Level: String, Codable, CaseIterable, Sendable {
        case off, low, medium, high, ultra
        /// As the shaders count it.
        var step: Int { switch self { case .off: 0; case .low: 1; case .medium: 2; case .high: 3; case .ultra: 4 } }
    }

    var framesPerSecond = 30.0
    var processing = ScenePostProcessing.standard
    var antialiasing = Antialiasing.x4
    var textures = Textures.full
    var shadows = Level.ultra
    /// Edges of shadows that grow softer the further away what throws them is. Needs finely drawn shadows.
    var softShadows = false
    /// How finely corners that little light reaches are darkened; never low.
    var occlusion = Level.off
    var volumetrics = Level.ultra
    var reflections = true

    var softensShadows: Bool { softShadows && shadows.step >= Level.high.step }

    /// What the next scene is drawn with.
    @MainActor static var current = RenderQuality()

    /// Changes when a scene has to be loaded anew.
    var sceneKey: String { "\(processing)\(antialiasing)\(textures)\(shadows)\(softensShadows)\(occlusion)\(volumetrics)\(reflections)" }

    enum Preset: String, CaseIterable {
        case low, medium, high, ultra
        var quality: RenderQuality {
            switch self {
            case .low: RenderQuality(framesPerSecond: 10, processing: .off, antialiasing: .none, shadows: .low, volumetrics: .low, reflections: false)
            case .medium: RenderQuality(framesPerSecond: 15, processing: .standard, antialiasing: .none, shadows: .medium, volumetrics: .medium)
            case .high: RenderQuality(framesPerSecond: 25, processing: .standard, antialiasing: .x2, shadows: .high, occlusion: .high, volumetrics: .high)
            case .ultra: RenderQuality(framesPerSecond: 30, processing: .ultra, antialiasing: .x2, shadows: .ultra, softShadows: true, occlusion: .ultra, volumetrics: .ultra)
            }
        }
    }

    /// Half of the detail; "automatic" halves only what no display could show.
    func textureLimit(_ limit: Int, picture: Int) -> Int {
        switch textures {
        case .full: limit
        case .half: max(256, limit / 2)
        case .automatic: min(limit, max(1024, picture))
        }
    }
}

extension RenderQuality {
    /// Settings kept by an earlier version know nothing of what came later.
    init(from decoder: any Decoder) throws {
        let kept = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ value: inout Value) { if let found = try? kept.decodeIfPresent(Value.self, forKey: key) { value = found } }
        self.init()
        read(.framesPerSecond, &framesPerSecond); read(.processing, &processing); read(.antialiasing, &antialiasing); read(.textures, &textures)
        read(.shadows, &shadows); read(.softShadows, &softShadows); read(.occlusion, &occlusion); read(.volumetrics, &volumetrics); read(.reflections, &reflections)
    }
}
