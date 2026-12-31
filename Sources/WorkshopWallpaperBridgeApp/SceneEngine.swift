import CoreText
import Foundation
import IOSurface
import OpenGL.GL3
import simd
import WorkshopWallpaperCore

/// Everything that changes from picture to picture.
struct SceneEngineFrame: @unchecked Sendable {
    var time = 0.0
    var delta = 1.0 / 60
    /// How many pictures a second there may be.
    var rate = 60.0
    /// The pixels of the screen and the part of the canvas they show, seen from its lower left corner; nil draws all of the canvas.
    var screen: (width: Int, height: Int, part: CGRect)?
    /// 0...1 over the picture, y downwards; nil when the pointer is elsewhere.
    var pointer: SIMD2<Double>?
    var isPressed = false
    var audioLeft = [Float](repeating: 0, count: 64), audioRight = [Float](repeating: 0, count: 64)
    /// Values scripts have changed, by layer and by effect.
    var layers: [Int: [String: Any]] = [:]
    var objects: [String: [String: Any]] = [:]
    /// Layers scripts have added since the start, and the order in which everything is drawn.
    var created: [[String: Any]] = []
    var order: [Int]?
    var artwork: CGImage?, previousArtwork: CGImage?
    var artworkRevision = 0
    var videoRate = 1.0
    /// Where a script put the camera of a 3D scene: eye, centre and the direction upwards.
    var camera: [String: Any]?
    /// What scripts have started and stopped, from the beginning on.
    var commands: [[String: Any]] = []
    /// Settings of the scene itself that scripts have changed.
    var scene: [String: Any] = [:]
    /// Shapes that scripts have built, by name; the number grows when one changes.
    var meshes: [String: (revision: Int, shapes: [[String: Any]])] = [:]

    /// Takes over what a script session reported.
    mutating func merge(layers changes: [[String: Any]]) {
        for change in changes {
            guard let id = change["id"] as? Int, let values = change["values"] as? [String: Any] else { continue }
            Self.take(values, into: &layers[id, default: [:]])
        }
    }

    mutating func merge(objects changes: [[String: Any]]) {
        for change in changes {
            guard let id = change["id"] as? String, let values = change["values"] as? [String: Any] else { continue }
            Self.take(values, into: &objects[id, default: [:]])
        }
    }

    mutating func merge(meshes changes: [[String: Any]]) {
        for change in changes {
            guard let name = change["token"] as? String else { continue }
            meshes[name] = (change["shapes"] as? [[String: Any]]).map { ((meshes[name]?.revision ?? 0) + 1, $0) }
        }
    }

    /// Nothing in place of a value means that the scene's own counts again.
    private static func take(_ values: [String: Any], into known: inout [String: Any]) {
        for (key, value) in values { if value is NSNull { known[key] = nil } else { known[key] = value } }
    }
}

/// Draws a scene package live.
/// An instance belongs to one queue, on which its OpenGL context is used.
final class SceneEngine {
    struct Sound {
        /// How it goes on after a file ends: with the next one, with one after a pause of some seconds, or not at all.
        enum Mode: Equatable { case forever, sometimes(ClosedRange<Double>), once }
        let id: Int, tracks: [Data], volume: Double, mode: Mode, silent: Bool
        /// Whether it comes from where its layer is, how fast it fades with the distance, and from where on.
        var isPlaced = false, falloff = 1.0, nearest = 1.0

        static func mode(_ name: Any?, from first: Double, to second: Double) -> Mode {
            func seconds(_ value: Double) -> Double { value.isFinite ? min(86_400, max(0, value)) : 0 }
            return switch name as? String {
            case "single": .once
            case "random": .sometimes(min(seconds(first), seconds(second))...max(seconds(first), seconds(second)))
            default: .forever
            }
        }
    }

    private indirect enum Source {
        case texture(SceneEngineTexture)
        /// The cover of what is playing, or what stands there while there is none.
        case artwork(previous: Bool, fallback: Source?)
        /// A buffer of the engine: the scene so far, an effect's own buffer or another layer's picture.
        case buffer(String)

        /// The buffer it may read.
        var buffer: String? {
            switch self { case .buffer(let name): name; case .artwork(_, let fallback): fallback?.buffer; case .texture: nil }
        }

        /// The same with another name for its buffer.
        func reading(_ name: String) -> Source {
            switch self { case .buffer: .buffer(name); case .artwork(let previous, let fallback): .artwork(previous: previous, fallback: fallback?.reading(name)); case .texture: self }
        }
    }
    private struct Constant { let value: SceneEngineValue; let scriptKey: String? }
    private struct Pass {
        /// What scripts know its material by.
        var key: String?
        let program: SceneEngineProgram
        var textures: [Int: Source]
        let constants: [String: Constant]
        var blending: String
        var testsDepth = false, writesDepth = false, hidesBack = false
        var target: String?
        var copies: String?
        /// The steps after it go on with what it made.
        var composes = false
        /// Two buffers of an effect that change places.
        var swaps: (String, String)?
        /// Draws, rather than handing one picture to another.
        var isDrawn: Bool { copies == nil && swaps == nil }
        var readsMirror: Bool { textures.values.contains { if case .buffer("_rt_Reflection") = $0 { true } else { false } } }
    }
    private struct Buffer {
        let name: String; let scale: Double; let isKept: Bool
        /// The longest side in pixels, or sides of its own.
        var fit: Double?, own: (width: Double?, height: Double?) = (nil, nil)
        var storage: SceneEngineTexture.Storage?, repeats = false, clear = SIMD4<Double>()
        /// Not one of the pictures that every effect can borrow.
        var isPeculiar: Bool { fit != nil || own.width != nil || own.height != nil || storage != nil || repeats }
    }
    private struct Effect {
        let key: String; var visible: Bool; let passes: [Pass]; let buffers: [Buffer]
        /// What scripts can have it do: buffers to empty, by the name of the function.
        let functions: [String: [String]]
    }
    /// A mesh with one pass for each look the model can have.
    private struct Part { let mesh: SceneEngineMesh; let looks: [Pass]; var path: String? }
    private struct Model { let rig: SceneEngineRig; let parts: [Part]; let look: Int; let isClose: Bool }
    /// A picture that joints bend: how it is drawn bent, and flat for its effects.
    private struct Puppet {
        let rig: SceneEngineRig; let mesh: SceneEngineMesh; let bent: Pass; let flat: Pass; let isLit: Bool
        /// For pieces that only show where others are: the shape of each clip, and the picture and the finished layer inside it.
        var masks: [Pass] = [], bentInside: Pass?, finishedInside: Pass?
        /// Parts painted into the picture before anything else happens to it.
        var channels: (mesh: SceneEngineMesh, pass: Pass, isUpright: Bool, picture: Source)?
        /// Whether its shader knows of shadows.
        var isModern = false
        var shape: SceneModel.Mesh? { mesh.shape }
    }
    /// A layer that stands on a path instead of beside its parent.
    private struct Follow { var isOn: Bool, isAligned: Bool; let progress: SceneEngineValue; let source: Int? }
    /// A picture or text that lies along a path, and how its finished picture is drawn there.
    private struct Bending {
        var isOn: Bool
        let source: Int?, values: [String: SceneEngineValue]
        var finished: Pass?, flat: Pass?
    }
    /// What another layer lends to particles.
    private struct Link {
        enum Kind: String { case picture = "emitterimage", path, sticks = "collisionmodel", ground = "collisionmodelstatic" }
        let kind: Kind, index: Int, target: Int, mask: SceneEngineTexture?
    }
    /// The dots of a picture that can be seen, when they were looked for, and where they were in the last picture.
    private struct Dots { var spots: [SceneEngineCutout.Spot], size: SIMD2<Double>, time: Double, matrices: [double4x4] }
    private struct Camera { let fieldOfView: SceneEngineValue; let zoom: SceneEngineValue; let paths: SceneEngineCameraPaths? }
    private struct ParticlePart { let system: SceneEngineParticles; let pass: Pass; let texture: SceneEngineTexture? }
    private enum Content {
        case picture(Pass)
        case compose(Pass)
        case text(SceneEngineText, String, Pass)
        case particles(SceneEngineParticles, [ParticlePart])
        case model(Model)
        case light(SceneEngineLighting.Light)
        case camera(Camera)
        /// A plain shape that is nothing but what its effects draw on the scene.
        case shape
        case group
    }
    /// What the shader of a text's letters has to do.
    private enum LetterLook: Hashable {
        case ground, plain, colorful, field(outline: Bool, blur: Bool, shadow: Bool, isShadowAlone: Bool)
    }

    private final class Layer {
        let id: Int, name: String, parent: Int?
        var content: Content = .group
        var size = SIMD2<Double>(1, 1), anchor = SIMD2<Double>()
        var origin, scale, angles, color, alpha: SceneEngineValue
        var brightness = SceneEngineValue(nil, user: [:], fallback: [1]), visible = true, depth = SIMD2<Double>()
        var blendMode = 0
        var effects: [Effect] = []
        var composite: Pass?
        /// Drawn flat for its effects while the light falls on it where it really is.
        var flat: Pass?
        var puppet: Puppet?
        var attachment: String?
        /// Covers the whole picture instead of standing in the scene.
        /// Covers the screen whatever part of the canvas it shows.
        var isScreen = false, isSolid = false
        var isClose = false
        /// Where a path has carried a camera, with what its lens shows there and what scripts last said about its place.
        var flown: (eye: SIMD3<Double>, angles: SIMD3<Double>, zoom: Double, fieldOfView: Double)?
        var saidPlace: [[Double]] = [[], []]
        var isReflected = true, isOpen = false, sortOrder = 0
        /// Whether its picture ends at its sides, across and down, instead of starting over, and is smoothed.
        var edges = (across: true, down: true, smooth: true)
        /// The layer whose picture it is drawn into instead of the scene, and whether that one has any.
        var host: Layer?, hasGuests = false
        /// The size of its picture, which its effects are drawn in.
        var grain: SIMD2<Double>?
        var kept: SceneEngineTexture?
        var isReferenced = false, castsShadow = true
        /// Whether its animations carry it along, how far they have, how far in the last picture, and where it was put before that.
        var walks = false, walked = (move: SIMD3<Double>.zero, turn: 0.0), stride = (move: SIMD3<Double>.zero, turn: 0.0), start = [Double]()
        /// The path it is, the path it stands on and the one it is bent along.
        var way: SceneEnginePath?, follow: Follow?, bending: Bending?
        /// What other layers lend its particles, and what was found out about their pictures.
        var links: [Link] = [], dots: [Int: Dots] = [:], waits: [Int: Int] = [:]
        /// For particles that meet it: a box around what each joint holds, and all its triangles.
        var ground: SceneEngineGround?
        /// Of a sound: whether it is heard from where it is, and how.
        var hearing: (isPlaced: Bool, falloff: Double, nearest: Double)?
        var text: (key: String, drawing: SceneEngineText.Drawing)?
        /// The letters of a text on the graphics card, how they are drawn, what copies the scene behind them, and what makes a picture of letters alone fit for effects.
        var sheets: [(sheet: SceneEngineLetterSheet, version: Int, texture: SceneEngineTexture)] = [], letters: [LetterLook: Pass] = [:], behind: Pass?, lifted: Pass?
        func forget() { for sheet in sheets { sheet.texture.delete() }; sheets = []; text = nil; kept?.delete() }
        /// What the scene says about a text, and how it looks with what scripts have changed.
        var source: [String: Any] = [:], style: (key: String, look: SceneEngineText)?
        /// For scripts: its effects, materials, animations and particles.
        var parts: [String: Any] = [:]
        init(id: Int, name: String, parent: Int?, origin: SceneEngineValue, scale: SceneEngineValue, angles: SceneEngineValue,
             color: SceneEngineValue, alpha: SceneEngineValue) {
            self.id = id; self.name = name; self.parent = parent
            self.origin = origin; self.scale = scale; self.angles = angles; self.color = color; self.alpha = alpha
        }

        var modelRig: SceneEngineRig? { if case .model(let model) = content { model.rig } else { nil } }
        /// Whether something here hides what lies behind it.
        var needsDepth: Bool {
            switch content {
            case .model: true
            case .picture(let pass): pass.writesDepth
            default: false
            }
        }
    }
    private struct Context {
        var mvp = matrix_identity_double4x4, model = matrix_identity_double4x4, effect = matrix_identity_double4x4
        /// Where the picture an effect works on stands in the scene, and where its layer does.
        var place: double4x4?, layerPlace: double4x4?
        var color = SIMD3<Double>(1, 1, 1), alpha = 1.0, brightness = 1.0
        var input: SceneEngineTexture?
        var texel = SIMD2<Double>(1, 1)
        var renderVar0: [Float] = [0, 0, 0, 0], renderVar1: [Float] = [0, 0, 0, 0]
        var renderVar2: [Float]?, renderVar3: [Float]?, renderVar4: [Float]?
        /// Where the shape around a lamp stands, and how the lamp sees the scene.
        var shape: double4x4?, lampView: double4x4?
        var targets: [String: SceneEngineTexture] = [:]
        var view = SceneEngineView()
        var rig: SceneEngineRig?, mesh: SceneEngineMesh?
        /// Which triangles of the mesh to draw; all of them if nil.
        var pieces: [Range<Int>]?
        /// How many ever smaller copies each picture has, and the part of a sheet that shows.
        var levels: [Int: Int] = [:], sheets: [Int: (translation: [Float], rotation: [Float])] = [:]
        /// Newer shaders take the number of shapes by itself, older ones in front of the list.
        var countsApart = false
        var sheetTime: Double?
        var looksFromWorld = false
        /// How many corners of a strip to draw, and how much of it is to be seen.
        var corners = 4, reveal: [Float] = [-1, 0]
    }

    private(set) var canvas: SIMD2<Double>
    private(set) var width: Int, height: Int
    /// The part of the canvas in the picture.
    private var part: CGRect
    /// Seen through a camera instead of laid flat.
    let isPerspective: Bool
    let sounds: [Sound]
    /// Makes a small copy of a picture, whole or with a mask over it.
    private var quarter: (plain: Pass, masked: Pass)?
    /// The first message for the script worker, or nil when nothing in the scene is scripted.
    private(set) var scriptConfiguration: [String: Any]?
    /// Parts of the scene that could not be prepared, in plain technical words for the log.
    private(set) var issues: [String] = []
    /// Whether the scene listens to the computer's sound or shows what is playing.
    private(set) var usesAudio = false, usesMedia = false
    var hasVideo: Bool { textures.values.contains(where: \.isVideo) }
    var isReady: Bool { textures.values.allSatisfy(\.isVideoReady) }

    /// The scene's files; let go once everything is loaded.
    private var resources: SceneEngineResources!
    private let user: SceneEngineUser
    private var rebased = Rebased(), scriptCount = 0
    /// Sounds whose loudness the user can set.
    private let loudness: [(id: Int, object: [String: Any])]
    /// The version of the scene's file.
    private let version: Int
    private let context: CGLContextObj
    /// One pixel of the screen. Shaders measure in it whatever they draw on.
    private var screenTexel: SIMD2<Double> { 1 / SIMD2(Double(width), Double(height)) }
    private let clear: SceneEngineValue, clears: Bool
    private var parallaxSettings: (isOn: Bool, amount: SceneEngineValue, influence: SceneEngineValue, delay: SceneEngineValue)?
    /// How far layers move with the pointer at this moment; nil when they do not.
    private var parallax: Double?
    private var parallaxPosition = SIMD2<Double>()
    /// How far the camera of a flat scene stands from the middle.
    private var cameraShift = SIMD2<Double>()
    private var layers: [Layer] = []
    private var layersByID: [Int: Layer] = [:]
    private var textures: [String: SceneEngineTexture] = [:]
    private var programs: [String: SceneEngineProgram] = [:]
    private var pool: [String: [SceneEngineTexture]] = [:]
    private var kept: [String: SceneEngineTexture] = [:]
    private var scene: SceneEngineTexture!, sceneCopy: SceneEngineTexture!, output: SceneEngineTexture!
    private var bloom: [Pass] = []
    /// Whether bright parts shine; scripts can switch it.
    private var glows = false
    private var bloomSettings: (strength: SceneEngineValue, threshold: SceneEngineValue, tint: SceneEngineValue)?
    private let quality: RenderQuality
    /// Whether light may be brighter than white until the picture is finished.
    private let isDeep: Bool
    private var deepBloom: (first: Pass, down: Pass, up: Pass, last: Pass, count: Int, scatter: SceneEngineValue, feather: SceneEngineValue)?
    private var brights: [SceneEngineTexture] = []
    private var lighting = SceneEngineLighting()
    /// The lamps at this moment whose light shows in the air, and what it is drawn with.
    private var glowing: [SceneEngineLighting.Shining] = []
    private var shadows: SceneEngineShadows?
    private var occlusion: (map: SceneEngineOcclusion, find: Pass, smooth: Pass)?
    private var glow: SceneEngineGlow?, glowPasses: [String: Pass] = [:]
    private var ambient = SceneEngineValue(nil, user: [:], fallback: [0.3, 0.3, 0.3]), skylight = SceneEngineValue(nil, user: [:], fallback: [0.3, 0.3, 0.3])
    private var fog: [String: [Float]] = [:]
    private var fogSettings: [(kind: String, name: String, color: SceneEngineValue, start: SceneEngineValue, end: SceneEngineValue, first: SceneEngineValue, last: SceneEngineValue)] = []
    /// Where the camera is at this moment, for scripts.
    private var seen: [String: Any]?
    private var view = SceneEngineView(), flatView = SceneEngineView(), closeView = SceneEngineView()
    private var camera: (eye: SceneEngineValue, center: SceneEngineValue, up: SceneEngineValue, lens: Camera, near: SceneEngineValue, far: SceneEngineValue)!
    private var shake: (isOn: Bool, amplitude: SceneEngineValue, roughness: SceneEngineValue, speed: SceneEngineValue)?
    private var closeAngle = SceneEngineValue(nil, user: [:], fallback: [95])
    /// The picture that is drawn on at the moment.
    private var attached: SceneEngineTexture?
    private var flights: SceneEngineCameraFlights?, clocks: [Int: [String: Any]] = [:], darkening: Pass?
    /// Puts one clip inside another, and a picture into a buffer as it is.
    private var unclip: Pass?, plainCopy: Pass?
    /// The layer whose picture is drawn on at the moment instead of the scene; an open one starts out see-through.
    private var inside: (layer: Layer, isOpen: Bool)?
    /// Whether the shaders weigh their colours themselves before they are mixed.
    private var weighsColors = false
    private var sorting = (byDepth: false, byNumber: false), stage: Stage?, wasPressed = false
    private enum Stage { case solid, clear }
    private var meshes: [SceneEngineMesh] = []
    private var models: [String: SceneModel] = [:]
    /// Depth and smooth edges; only there when something in the scene has a body.
    private var solid: (framebuffer: GLuint, color: GLuint, depth: GLuint, isNewer: Bool)?
    /// The scene as a floor would show it, for the shaders that ask for it.
    private var mirror: (scene: SceneEngineTexture, solid: (framebuffer: GLuint, color: GLuint, depth: GLuint, isNewer: Bool)?)?
    private var isMirroring = false
    /// The last picture in ever smaller and softer copies.
    private var softened: SceneEngineTexture?
    private var usedBuffers: Set<String> = []
    private var framebuffer: GLuint = 0, readFramebuffer: GLuint = 0, vertexArray: GLuint = 0, vertexBuffer: GLuint = 0, indexBuffer: GLuint = 0
    private var indexCapacity = 0
    private var artwork: (revision: Int, current: SceneEngineTexture?, previous: SceneEngineTexture?) = (-1, nil, nil)
    private var frame = SceneEngineFrame()
    private var lastPointer = SIMD2<Double>(0.5, 0.5)
    private var surfaces: [IOSurfaceID: (texture: GLuint, framebuffer: GLuint)] = [:]
    /// Whether any script runs in the scene, and what the materials it can reach look like.
    private var isScripted = false, materials: [String: [String: Any]] = [:]
    private var lateScripts: [[String: Any]] = []
    private var fonts: [String: CGFont] = [:]
    /// What scripts want to know of the picture last drawn.
    private var asksForJoints = false, asksForFilms = false
    private var commandCount = 0, meshRevisions: [String: Int] = [:]
    private var createdCount = 0, drawnOrder: [Int]?
    private var closed = false
    /// Chance falls differently each time a scene is opened.
    private let seed: UInt64

    // MARK: Loading

    init(sceneURL: URL, assetsDirectory: URL, properties: [String: Any], maximumSize: CGSize, quality: RenderQuality = RenderQuality(),
         seed: UInt64 = .random(in: 0 ... .max)) throws {
        self.seed = seed
        let resources = try SceneEngineResources(sceneURL: sceneURL, assetsDirectory: assetsDirectory)
        self.resources = resources
        // A wallpaper without a colour of its own counts as grey.
        user = SceneEngineUser(properties.merging(["schemecolor": "0.5 0.5 0.5"]) { own, _ in own })
        user.isLoading = true
        let properties = user
        guard let written = resources.json("scene.json"), written["objects"] is [[String: Any]] else {
            throw SceneEngineError.unsupported("scene.json is missing or damaged.")
        }
        clocks = SceneEngineTimeline.shared(written["globalanimations"])
        let file = SceneEngineTimeline.linked(written, shared: clocks)
        guard let found = file["objects"] as? [[String: Any]], found.count <= 16_384 else {
            throw SceneEngineError.unsupported("scene.json is missing or damaged.")
        }
        version = Int(SceneEngineValue.number(file["version"]) ?? 0)
        // Scenes that the engine made itself leave out what only an editor needs.
        let taken = found.compactMap { $0["id"] as? Int }.max() ?? 0
        var objects = found.enumerated().map { index, object in object["id"] is Int ? object : object.merging(["id": taken + 1 + index]) { $1 } }
        let general = file["general"] as? [String: Any] ?? [:]
        isScripted = Self.isScripted(objects + [general])
        self.quality = quality
        // Decided before any setting of the wallpaper is known, so what the file itself says counts.
        func isSet(_ key: String) -> Bool {
            let value: Any? = (general[key] as? [String: Any])?["value"] ?? general[key]
            guard let number = value as? NSNumber else { return key == "bloom" && general[key] == nil }
            return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
        }
        isDeep = quality.processing == .ultra && isSet("bloom") && isSet("hdr")
        func setting(_ key: String, _ fallback: [Double]) -> SceneEngineValue { SceneEngineValue(general[key], user: properties, fallback: fallback) }
        let projection = general["orthogonalprojection"] as? [String: Any]
        isPerspective = projection == nil
        if projection == nil {
            // A camera has no size of its own; it fills the screen it is shown on.
            let scale = min(1, 4096 / max(1, maximumSize.width, maximumSize.height))
            canvas = SIMD2(max(16, (maximumSize.width * scale).rounded()), max(16, (maximumSize.height * scale).rounded()))
        } else if let projection, let w = SceneEngineValue.number(projection["width"]),
                  let h = SceneEngineValue.number(projection["height"]), w > 0, h > 0 {
            canvas = SIMD2(min(16_384, w), min(16_384, h))
        } else if SceneEngineValue.bool(projection?["auto"], user: [:], fallback: false), let size = Self.pictureSize(objects, resources) {
            // As large as its picture, and seen from the middle.
            canvas = SIMD2(min(16_384, max(1, size.x)), min(16_384, max(1, size.y)))
            for index in objects.indices where objects[index]["parent"] == nil {
                let place = SceneEngineValue(objects[index]["origin"], user: [:], fallback: [0, 0, 0]).base
                objects[index]["origin"] = "\(place[0] + canvas.x / 2) \(place[1] + canvas.y / 2) \(place[2])"
            }
        } else {
            let size = try SceneRenderPlanBuilder().canvasSize(url: sceneURL)
            canvas = SIMD2(size.width, size.height)
        }
        let renderScale = min(1, max(maximumSize.width / canvas.x, maximumSize.height / canvas.y), 4096 / max(canvas.x, canvas.y))
        // Even numbers, which films need as well.
        width = max(16, Int((canvas.x * renderScale / 2).rounded()) * 2); height = max(16, Int((canvas.y * renderScale / 2).rounded()) * 2)
        part = CGRect(x: 0, y: 0, width: canvas.x, height: canvas.y)
        clear = setting("clearcolor", [0, 0, 0]); clears = SceneEngineValue.bool(general["clearenabled"], user: properties, fallback: true)
        sounds = Self.sounds(objects, resources: resources, user: properties)
        loudness = objects.compactMap { object in (object["id"] as? Int).flatMap { SceneEngineUser.name(in: object["volume"]) == nil ? nil : ($0, object) } }

        var format: CGLPixelFormatObj?, count: GLint = 0
        // A Mac without a graphics card, as a virtual one, draws with its processor.
        for speed in [[kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers], []] where format == nil {
            let attributes = [kCGLPFAOpenGLProfile, CGLPixelFormatAttribute(kCGLOGLPVersion_3_2_Core.rawValue)] + speed + [CGLPixelFormatAttribute(0)]
            if CGLChoosePixelFormat(attributes, &format, &count) != kCGLNoError { format = nil }
        }
        guard let format else { throw SceneEngineError.graphics("OpenGL is not available.") }
        defer { CGLDestroyPixelFormat(format) }
        var created: CGLContextObj?
        guard CGLCreateContext(format, nil, &created) == kCGLNoError, let created else { throw SceneEngineError.graphics("OpenGL is not available.") }
        context = created
        CGLSetCurrentContext(context)
        defer { CGLSetCurrentContext(nil) }
        do {
            glGenFramebuffers(1, &framebuffer); glGenFramebuffers(1, &readFramebuffer)
            glGenVertexArrays(1, &vertexArray); glGenBuffers(1, &vertexBuffer); glGenBuffers(1, &indexBuffer)
            glPixelStorei(GLenum(GL_UNPACK_ALIGNMENT), 1)
            scene = buffer(width, height); sceneCopy = buffer(width, height); output = buffer(width, height)
            let moves = followed(general["cameraparallax"]) { [weak self] in self?.parallaxSettings?.isOn = $0 }
            if moves || SceneEngineUser.name(in: general["cameraparallax"]) != nil || Self.mentions("cameraparallax", in: objects) {
                parallaxSettings = (moves, setting("cameraparallaxamount", [0.5]), setting("cameraparallaxmouseinfluence", [0.5]), setting("cameraparallaxdelay", [0.1]))
            }
            weighsColors = resources.shaderSource("genericimage4.frag", effect: nil)?.contains("NATIVEBLENDPREP") == true
            sorting.byDepth = followed(general["transparentsorting"]) { [weak self] in self?.sorting.byDepth = $0 }
            sorting.byNumber = followed(general["customsortorder"]) { [weak self] in self?.sorting.byNumber = $0 }
            try prepareWorld(file, general, objects, setting)
            try load(objects)
            if layers.contains(where: \.needsDepth) { solid = try makeSolid() }
            glows = followed(general["bloom"], fallback: true) { [weak self] in self?.glows = $0 }
            if quality.processing != .off, glows || SceneEngineUser.name(in: general["bloom"]) != nil || Self.mentions(".bloom", in: objects) {
                do { try loadBloom(setting) } catch {
                    glows = false
                    // Only what the scene asks for by name is missed.
                    if general["bloom"] != nil { issues.append("bloom: \(error.localizedDescription)") }
                }
            }
            if lighting.hasShadows {
                shadows = SceneEngineShadows(lamps: layers.reduce(0) { sum, layer in
                    if case .light(let light) = layer.content, light.castsShadow { sum + (light.kind == .directional ? 3 : 1) } else { sum }
                }, face: quality.shadows.step > 2 ? 512 : 256)
            }
            try loadGlow()
            user.isLoading = false
            configureScripts(objects, general)
            findInputs()
            if usedBuffers.contains("_rt_ssao") {
                // Without it corners are as bright as the rest, which is no reason to show nothing.
                let steps = ["SSAOQUALITY": quality.occlusion.step]
                do {
                    let find = try pass(["shader": "ssao"], binds: [1: "_rt_ssaoNormals"], key: "ssao", extraCombos: steps)
                    let smooth = try pass(["shader": "ssao"], key: "ssao", extraCombos: steps.merging(["SSAOBLUR": 1]) { $1 })
                    occlusion = (SceneEngineOcclusion(width: width, height: height), find, smooth)
                } catch { issues.append("occlusion: \(error.localizedDescription)") }
            }
            if !needsFiles { self.resources = nil }
        } catch {
            release()
            throw error
        }
    }

    private let letterShapes = SceneEngineLetterShapes()
    private var scriptSources: [String] {
        func sources(_ raw: Any?) -> [String] {
            if let list = raw as? [Any] { return list.flatMap(sources) }
            guard let object = raw as? [String: Any] else { return [] }
            if let source = object["source"] as? String, object["property"] != nil { return [source] }
            return ["scripts", "effects", "materials", "tracks", "instance", "scene", "layers"].flatMap { sources(object[$0]) }
        }
        return sources(scriptConfiguration)
    }

    /// Scripts that add layers or change fonts need the scene's files for as long as it runs.
    private var needsFiles: Bool { scriptSources.contains { source in ["createLayer", "duplicateLayer", ".font", "createModelData"].contains { source.contains($0) } } }

    private func findInputs() {
        let sources = scriptSources
        usesMedia = sources.contains { source in
            ["mediaPropertiesChanged", "mediaPlaybackChanged", "mediaTimelineChanged", "mediaThumbnailChanged", "mediaStatusChanged"].contains { source.contains($0) }
        }
        usesAudio = sources.contains { $0.contains("registerAudioBuffers") }
            || programs.values.contains { $0.uniforms.contains { $0.name.hasPrefix("g_AudioSpectrum") } }
        for layer in layers {
            if case .particles(let system, _) = layer.content, system.usesAudio { usesAudio = true }
            let own: [Pass] = if case .picture(let pass) = layer.content { [pass] } else { [] }
            for case .artwork in (own + layer.effects.flatMap(\.passes)).flatMap(\.textures.values) { usesMedia = true }
        }
    }

    /// Holds films until the next picture is drawn.
    func suspend() {
        for texture in textures.values where texture.isVideo { texture.suspendVideo() }
    }

    /// Frees everything on the graphics card. Nothing may be drawn afterwards.
    func close() {
        guard !closed else { return }
        CGLSetCurrentContext(context)
        release()
    }

    private func release() {
        closed = true
        // What follows them holds on to the engine.
        user.forget()
        for texture in textures.values { texture.delete() }
        for texture in pool.values.flatMap({ $0 }) + Array(kept.values) { texture.delete() }
        for layer in layers { layer.forget() }
        for mesh in meshes { mesh.delete() }
        glow?.delete(); glow = nil
        shadows?.delete(); shadows = nil
        occlusion?.map.delete(); occlusion = nil
        brights.forEach { $0.delete() }; brights = []
        for solid in [solid, mirror?.solid] {
            if var solid { glDeleteFramebuffers(1, &solid.framebuffer); glDeleteRenderbuffers(1, &solid.color); glDeleteRenderbuffers(1, &solid.depth) }
        }
        for texture in [mirror?.scene, softened, scene, sceneCopy, output, artwork.current, artwork.previous] { texture?.delete() }
        for program in programs.values { glDeleteProgram(program.id) }
        for surface in surfaces.values { var (texture, framebuffer) = surface; glDeleteTextures(1, &texture); glDeleteFramebuffers(1, &framebuffer) }
        glDeleteFramebuffers(1, &framebuffer); glDeleteFramebuffers(1, &readFramebuffer)
        glDeleteVertexArrays(1, &vertexArray); glDeleteBuffers(1, &vertexBuffer); glDeleteBuffers(1, &indexBuffer)
        textures = [:]; pool = [:]; kept = [:]; programs = [:]; surfaces = [:]; layers = []; layersByID = [:]; meshes = []; models = [:]; solid = nil; mirror = nil; softened = nil
        CGLSetCurrentContext(nil)
        CGLDestroyContext(context)
    }

    private func buffer(_ width: Int, _ height: Int) -> SceneEngineTexture { .empty(width: max(1, width), height: max(1, height), isDeep: isDeep) }

    private static func sounds(_ objects: [[String: Any]], resources: SceneEngineResources, user: SceneEngineUser) -> [Sound] {
        objects.filter { $0["sound"] != nil }.prefix(256).compactMap { object in
            guard let names = object["sound"] as? [String] ?? (object["sound"] as? String).map({ [$0] }), SceneEngineValue.bool(object["visible"], user: user, fallback: true) else { return nil }
            var room = 128 * 1024 * 1024
            let tracks = names.prefix(64).compactMap { name -> Data? in
                guard let data = resources.data(name, limit: room) else { return nil }
                room -= data.count
                return data
            }
            guard !tracks.isEmpty else { return nil }
            func number(_ name: String, _ fallback: Double) -> Double { SceneEngineValue(object[name], user: user, fallback: [fallback]).base[0] }
            return Sound(id: object["id"] as? Int ?? 0, tracks: tracks, volume: volume(of: object, user),
                         mode: Sound.mode(object["playbackmode"], from: number("mintime", 1), to: number("maxtime", 5)), silent: object["startsilent"] as? Bool ?? false,
                         isPlaced: SceneEngineValue.bool(object["spatialization"], user: user, fallback: false), falloff: number("attenuation", 1), nearest: number("mindistance", 1))
        }
    }

    private static func pictureSize(_ objects: [[String: Any]], _ resources: SceneEngineResources) -> SIMD2<Double>? {
        for object in objects {
            guard let model = (object["image"] as? String).flatMap(resources.json), let material = (model["material"] as? String).flatMap(resources.json),
                  let name = ((material["passes"] as? [[String: Any]])?.first?["textures"] as? [Any])?.first as? String,
                  let size = resources.texture(name).flatMap(SceneEngineTexture.size) else { continue }
            return size
        }
        return nil
    }

    private static func volume(of object: [String: Any], _ user: SceneEngineUser) -> Double {
        user.quietly { SceneEngineValue.numbers(SceneEngineValue.resolve(object["volume"], user: user)).first ?? 1 }
    }

    // MARK: Settings of the user

    /// What the scripts still have to hear about changed settings.
    private struct Rebased {
        var layers: [Int: [String: Any]] = [:], objects: [String: [String: Any]] = [:], scene: [String: Any] = [:], scripts: [Int: [String: Any]] = [:]
    }

    /// A yes or no that stays what the user's setting says.
    private func followed(_ raw: Any?, fallback: Bool = false, _ change: @escaping (Bool) -> Void) -> Bool {
        let user = user
        func read() -> Bool { user.quietly { SceneEngineValue.bool(raw, user: user, fallback: fallback) } }
        user.follow([raw]) { change(read()) }
        return read()
    }

    /// The values that can be told in plain words.
    private func plain(_ object: [String: Any]) -> [String: Any] {
        user.quietly { object.compactMapValues { raw -> Any? in SceneEngineValue.resolve(raw, user: user).flatMap { $0 is NSNumber || $0 is String ? $0 : nil } } }
    }

    /// Scripts hear of new values of a layer as if someone had set them.
    private func followSettings(_ layer: Layer, _ object: [String: Any]) {
        let id = layer.id
        for (name, raw) in object where SceneEngineUser.name(in: raw) != nil {
            user.follow([raw]) { [weak self] in
                guard let self, var value = plain([name: raw])[name] else { return }
                if name == "angles" { value = SceneEngineValue.numbers(value).map { $0 * 180 / .pi } }
                if name == "visible" { value = SceneEngineValue.bool(value, user: [:], fallback: true) }
                rebased.layers[id, default: [:]][name] = value
            }
        }
        for (name, raw) in object["instanceoverride"] as? [String: Any] ?? [:] {
            user.follow([raw]) { [weak self] in
                guard let self, let value = plain([name: raw])[name] else { return }
                rebased.layers[id, default: [:]]["instance:" + name] = value
            }
        }
    }

    /// Takes over changed settings while the scene goes on. Returns what scripts and sounds have to hear, or nil if the scene has to be loaded again.
    func change(_ properties: [String: Any]) -> [String: Any]? {
        rebased = Rebased()
        CGLSetCurrentContext(context)
        defer { CGLSetCurrentContext(nil) }
        guard let names = user.change(to: properties) else { return nil }
        return ["changed": properties.filter { names.contains($0.key) }, "volumes": loudness.map { ["id": $0.id, "volume": Self.volume(of: $0.object, user)] as [String: Any] },
                "rebased": ["layers": rebased.layers.map { ["id": $0, "values": $1] as [String: Any] }, "objects": rebased.objects.map { ["id": $0, "values": $1] as [String: Any] },
                            "scene": rebased.scene, "scripts": rebased.scripts.map { ["key": $0, "properties": $1] as [String: Any] }] as [String: Any]]
    }

    /// Light, fog and the camera, which every shader of the scene is built around.
    private func prepareWorld(_ file: [String: Any], _ general: [String: Any], _ objects: [[String: Any]], _ setting: (String, [Double]) -> SceneEngineValue) throws {
        ambient = setting("ambientcolor", [0, 0, 0]); skylight = setting("skylightcolor", [0, 0, 0])
        for object in objects {
            if let kind = (object["light"] as? String).flatMap(SceneEngineLighting.Kind.init) { lighting.counts[kind] = min(32, (lighting.counts[kind] ?? 0) + 1) }
        }
        // Only models stand in the way of light.
        lighting.shadowSteps = quality.shadows.step; lighting.softensShadows = quality.softensShadows
        lighting.hasShadows = quality.shadows != .off && objects.contains { ($0["image"] != nil || isPerspective && $0["model"] != nil) && SceneEngineValue.bool($0["castshadow"], user: user, fallback: $0["model"] != nil) } && objects.contains { object in
            (object["light"] as? String).flatMap(SceneEngineLighting.Kind.init).map { SceneEngineLighting.Light.castsShadow(object, kind: $0, user: user) } ?? false
        }
        lighting.update([])
        for (kind, combo, name) in [("fogdistance", "FOG_DIST", "g_FogDistance"), ("fogheight", "FOG_HEIGHT", "g_FogHeight")]
        where SceneEngineValue.bool(general[kind], user: user, fallback: false) {
            fog[combo] = []
            fogSettings.append((kind, name, setting(kind + "color", [0, 0, 0]), setting(kind + "start", [1]), setting(kind + "end", [kind == "fogheight" ? -3 : 5]), setting(kind + "startdensity", [0]), setting(kind + "enddensity", [1])))
        }
        let place = file["camera"] as? [String: Any] ?? [:]
        flights = SceneEngineCameraFlights(files: (place["paths"] as? [String] ?? []).prefix(64).compactMap { resources.json($0) })
        // A flat scene is looked at from the middle, wherever its editor left the camera.
        let isLevel = !isPerspective && flights == nil
        func vector(_ key: String, _ fallback: [Double], level: [Double]) -> SceneEngineValue {
            isLevel ? SceneEngineValue(level, user: user, fallback: level) : SceneEngineValue(place[key], user: user, fallback: fallback)
        }
        camera = (vector("eye", [2, 2, 2], level: [0, 0, 0]), vector("center", [0, 0, 0], level: [0, 0, -1]), vector("up", [0, 1, 0], level: [0, 1, 0]),
                  Camera(fieldOfView: setting("fov", [50]), zoom: setting("zoom", [1]), paths: nil), setting("nearz", [0.1]), setting("farz", [10_000]))
        let trembles = followed(general["camerashake"]) { [weak self] in self?.shake?.isOn = $0 }
        if trembles || SceneEngineUser.name(in: general["camerashake"]) != nil || Self.mentions("camerashake", in: objects) {
            shake = (trembles, setting("camerashakeamplitude", [0.5]), setting("camerashakeroughness", [1]), setting("camerashakespeed", [3]))
        }
        if flights != nil, SceneEngineValue.bool(general["camerafade"], user: user, fallback: true) { darkening = try pass(["shader": "passthrough"], key: "fade") }
        flatView = .flat(part)
        closeAngle = setting("perspectiveoverridefov", [95])
        closeView = .overlooking(part, fieldOfView: closeAngle.base[0])
        view = isPerspective ? .camera(eye: SIMD3(0, 0, 1), center: .zero, up: SIMD3(0, 1, 0), fieldOfView: 50, aspect: Double(width) / Double(height), near: 0.01, far: 100) : flatView
    }

    private func makeSolid() throws -> (GLuint, GLuint, GLuint, Bool) {
        var made: (framebuffer: GLuint, color: GLuint, depth: GLuint) = (0, 0, 0), most: GLint = 0
        glGetIntegerv(GLenum(GL_MAX_SAMPLES), &most)
        let samples = GLsizei(min(quality.antialiasing.samples, most))
        glGenFramebuffers(1, &made.framebuffer); glGenRenderbuffers(1, &made.color); glGenRenderbuffers(1, &made.depth)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), made.framebuffer)
        for (buffer, format, point) in [(made.color, isDeep ? GL_RGBA16F : GL_RGBA8, GL_COLOR_ATTACHMENT0), (made.depth, GL_DEPTH_COMPONENT24, GL_DEPTH_ATTACHMENT)] {
            glBindRenderbuffer(GLenum(GL_RENDERBUFFER), buffer)
            glRenderbufferStorageMultisample(GLenum(GL_RENDERBUFFER), samples, GLenum(format), GLsizei(width), GLsizei(height))
            glFramebufferRenderbuffer(GLenum(GL_FRAMEBUFFER), GLenum(point), GLenum(GL_RENDERBUFFER), buffer)
        }
        let isComplete = glCheckFramebufferStatus(GLenum(GL_FRAMEBUFFER)) == GLenum(GL_FRAMEBUFFER_COMPLETE)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        guard isComplete else {
            glDeleteFramebuffers(1, &made.framebuffer); glDeleteRenderbuffers(1, &made.color); glDeleteRenderbuffers(1, &made.depth)
            throw SceneEngineError.graphics("The depth buffer could not be made.")
        }
        return (made.framebuffer, made.color, made.depth, false)
    }

    private func load(_ objects: [[String: Any]]) throws {
        // Hidden layers whose picture another layer shows.
        var borrowed: Set<Int> = []
        for object in objects {
            for effect in object["effects"] as? [[String: Any]] ?? [] {
                for pass in effect["passes"] as? [[String: Any]] ?? [] {
                    for texture in pass["textures"] as? [Any] ?? [] {
                        if let name = texture as? String, let id = Self.referencedLayer(name) { borrowed.insert(id) }
                    }
                }
            }
            for link in object["dependencies"] as? [[String: Any]] ?? [] where Link.Kind(rawValue: link["type"] as? String ?? "") != nil {
                if let id = link["id"] as? Int { borrowed.insert(id) }
            }
        }
        for object in objects {
            guard let id = object["id"] as? Int else { continue }
            func value(_ key: String, _ fallback: [Double]) -> SceneEngineValue { SceneEngineValue(object[key], user: user, fallback: fallback) }
            let layer = Layer(id: id, name: object["name"] as? String ?? String(id), parent: object["parent"] as? Int,
                              origin: value("origin", [0, 0, 0]),
                              scale: value("scale", [1, 1, 1]), angles: value("angles", [0, 0, 0]),
                              color: value("color", [1, 1, 1]), alpha: value("alpha", [1]))
            layer.visible = followed(object["visible"], fallback: true) { [weak layer] in layer?.visible = $0 }
            layer.brightness = value("brightness", [1])
            if object["sound"] != nil {
                layer.hearing = (SceneEngineValue.bool(object["spatialization"], user: user, fallback: false), value("attenuation", [1]).base[0], value("mindistance", [1]).base[0])
            }
            let depth = value("parallaxDepth", [1, 1]).base
            layer.depth = SIMD2(depth[0], depth[1])
            layer.blendMode = Int(SceneEngineValue.number(object["colorBlendMode"]) ?? 0)
            layer.attachment = object["attachment"] as? String
            layer.castsShadow = SceneEngineValue.bool(object["castshadow"], user: user, fallback: object["model"] != nil)
            layer.isReflected = SceneEngineValue.bool(object["reflected"], user: user, fallback: true)
            func isOn(_ key: String, _ fallback: Bool = false) -> Bool { SceneEngineValue.bool(object[key], user: user, fallback: fallback) }
            layer.edges = (isOn("clampuvs", true) || isOn("clampu"), isOn("clampuvs", true) || isOn("clampv"), !isOn("nointerpolation"))
            layer.sortOrder = Int(SceneEngineValue.number(object["sortorder"]) ?? 0)
            layer.isClose = !isPerspective && object["perspective"] as? Bool == true
            if let path = object["path"], object["camera"] == nil { layer.way = SceneEnginePath(path, quality: Int(SceneEngineValue.number(SceneEngineValue.resolve(object["pathquality"], user: user)) ?? 1), user: user) }
            if object["pathfollow"] != nil || object["pathsource"] != nil {
                let source = SceneEngineValue.number(object["pathsource"]).map { Int($0) }
                layer.follow = Follow(isOn: followed(object["pathfollow"]) { [weak layer] in layer?.follow?.isOn = $0 }, isAligned: followed(object["pathalign"]) { [weak layer] in layer?.follow?.isAligned = $0 },
                                      progress: value("pathprogress", [0]), source: source == 0 ? nil : source)
            }
            // A layer that is hidden and has nothing that could show it costs nothing.
            let canAppear = layer.visible || (object["visible"] as? [String: Any])?["script"] != nil || isScripted || borrowed.contains(id)
            do {
                if !canAppear {
                    // Shown for the first time, it has to be loaded.
                    if let name = SceneEngineUser.name(in: object["visible"]) { user.read(name) }
                    layer.content = .group
                }
                else if let path = object["image"] as? String { try loadImage(layer, object, path) }
                else if object["text"] != nil { try loadText(layer, object) }
                else if object["shape"] as? String == "quad" {
                    let size = SceneEngineValue(object["size"], user: user, fallback: [0, 0]).base
                    layer.content = .shape; layer.size = size[0] > 0 && size[1] > 0 ? SIMD2(size[0], size[1]) : SIMD2(canvas.y, canvas.y)
                }
                else if let path = object["particle"] as? String { try loadParticles(layer, object, path) }
                else if let path = object["model"] as? String { if path.hasPrefix("$mesh") { try loadShape(layer, path) } else { try loadModel(layer, object, path) } }
                else if let light = SceneEngineLighting.Light(object, user: user) { layer.content = .light(light) }
                else if object["camera"] != nil {
                    let path = (object["path"] as? String).flatMap { resources.json($0) }
                    layer.content = .camera(Camera(fieldOfView: value("fov", [50]), zoom: value("zoom", [1]), paths: path.flatMap { SceneEngineCameraPaths($0, of: object, clocks: clocks) }))
                }
                if canAppear, object["image"] != nil || object["text"] != nil || object["shape"] != nil { try loadEffects(layer, object) }
                if canAppear, object["pathdeform"] != nil || object["pathdeformsource"] != nil { try loadBending(layer, object) }
            } catch {
                // One broken layer never takes the others away.
                if layer.visible || borrowed.contains(id) { issues.append("\(layer.name): \(error.localizedDescription)") }
                layer.content = .group; layer.effects = []
            }
            layers.append(layer); layersByID[id] = layer
        }
        for layer in layers { layer.host = nil; layer.hasGuests = false }
        for layer in layers {
            var next = layer.parent.flatMap { layersByID[$0] }, steps = 0
            while let above = next, steps < 64 {
                if case .compose = above.content { layer.host = above; above.hasGuests = true; break }
                next = above.parent.flatMap { layersByID[$0] }; steps += 1
            }
        }
        for layer in layers {
            for name in layer.effects.flatMap(\.passes).flatMap(\.textures.values).compactMap(\.buffer) {
                if let id = Self.referencedLayer(name) { layersByID[id]?.isReferenced = true }
            }
            for link in layer.links where link.kind == .picture { layersByID[link.target]?.isReferenced = true }
        }
    }

    /// Whether a script speaks of something that the scene itself leaves out.
    private static func mentions(_ word: String, in value: Any) -> Bool {
        if let list = value as? [Any] { return list.contains { mentions(word, in: $0) } }
        guard let object = value as? [String: Any] else { return false }
        return (object["script"] as? String)?.contains(word) == true || object.values.contains { mentions(word, in: $0) }
    }

    private static func isScripted(_ value: Any) -> Bool {
        if let list = value as? [Any] { return list.contains(where: isScripted) }
        guard let object = value as? [String: Any] else { return false }
        return object["script"] is String || object.values.contains(where: isScripted)
    }

    private static func referencedLayer(_ name: String) -> Int? {
        guard name.hasPrefix("_rt_imageLayerComposite_") else { return nil }
        return name.dropFirst("_rt_imageLayerComposite_".count).split(separator: "_").first.flatMap { Int($0) }
    }

    private func loadImage(_ layer: Layer, _ object: [String: Any], _ path: String) throws {
        guard let model = resources.json(path), let materialPath = model["material"] as? String,
              let material = (resources.json(materialPath)?["passes"] as? [[String: Any]])?.first else {
            throw SceneEngineError.unsupported("The picture's description is missing.")
        }
        let isCompose = model["passthrough"] as? Bool == true
        if isCompose {
            let isScreen = model["fullscreen"] as? Bool == true, whole = isScreen || model["projectlayer"] as? Bool == true
            // One that does not copy what lies behind it starts out see-through.
            let isCopy = SceneEngineValue.bool(object["copybackground"], user: user, fallback: true)
            let pass = try pass(["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"], "combos": ["CLEARALPHA": isCopy ? 0 : 1]], key: "\(layer.id)")
            layer.content = .compose(pass)
            layer.isScreen = isScreen
            if whole {
                layer.size = canvas
                layer.origin = SceneEngineValue([canvas.x / 2, canvas.y / 2, 0], user: [:], fallback: [0, 0, 0])
            }
        } else {
            layer.content = .picture(try pass(Self.complete(material), key: "\(layer.id)/material", layerID: layer.id))
            layer.isScreen = model["fullscreen"] as? Bool == true
            layer.isSolid = model["solidlayer"] as? Bool == true
        }
        if !isCompose || model["fullscreen"] == nil && model["projectlayer"] == nil {
            var size = SceneEngineValue(object["size"], user: user, fallback: [0, 0]).base
            // A plain area that was given no size only carries scripts.
            let isEmpty = object["size"] != nil && size == [0, 0] && path.hasSuffix("util/solidlayer.json")
            let isGiven = size[0] > 0 && size[1] > 0
            var picture: SceneEngineTexture?
            if case .picture(let pass) = layer.content, case .texture(let texture)? = pass.textures[0] { picture = texture }
            if model["autosize"] as? Bool == true, let picture, !picture.isVideo || !isGiven {
                size = [picture.animation?.width ?? picture.logicalWidth, picture.animation?.height ?? picture.logicalHeight]
            } else if let width = SceneEngineValue.number(model["width"]), let height = SceneEngineValue.number(model["height"]), width > 0, height > 0 {
                size = [width, height]
            } else if !isGiven {
                // Nothing says how large it is.
                size = [1, 1]
            }
            if let picture, model["solidlayer"] as? Bool != true, !picture.isVideo { layer.grain = SIMD2(picture.animation?.width ?? picture.logicalWidth, picture.animation?.height ?? picture.logicalHeight) }
            // Pictures are whole units large; what is less than one on a side has no area.
            let units = SIMD2(size[0], size[1]).rounded(.towardZero)
            layer.size = isEmpty || units.min() < 1 ? .zero : simd_min(units, SIMD2(repeating: 16_384))
        }
        layer.anchor = Self.anchor(object["alignment"] as? String ?? "center", size: layer.size)
        let isOpen = isCompose && !SceneEngineValue.bool(object["copybackground"], user: user, fallback: true)
        let blending = isOpen ? "translucent" : material["blending"] as? String ?? (isCompose ? "translucent" : "normal")
        layer.composite = try compositePass(layer, blending: blending)
        layer.isOpen = isOpen
        guard !isCompose else { return }
        let whole = Self.complete(material)
        let key = "\(layer.id)/material", isLit = Self.combo("LIGHTING", of: whole) != 0
        if let path = model["puppet"] as? String {
            let puppet = try self.model(path)
            guard let shape = puppet.meshes.first, puppet.joints.isEmpty || shape.layout.isSuperset(of: [.joints, .weights]) else { throw SceneModelDecoder.Failure.unsupported }
            let rig = try rig(puppet, layer, object), mesh = mesh(shape), joints = Self.joints(puppet).merging(Self.extras(shape)) { $1 }
            let morphs = shape.morphs.map { SceneEngineTexture.morphs($0, isStream: false) }
            if let morphs { textures["$morph/\(layer.id)"] = morphs }
            func own(_ pass: Pass) -> Pass { var pass = pass; if let morphs { pass.textures[5] = .texture(morphs) }; return pass }
            // Its effects are painted on the flat picture; the joints bend the result.
            var made = Puppet(rig: rig, mesh: mesh, bent: own(try pass(whole, key: key, extraCombos: joints, layerID: layer.id)),
                              flat: isLit ? own(try pass(whole, key: key, extraCombos: joints.merging(["PRELIGHTING": 1]) { $1 }, layerID: layer.id)) : try pass(whole, key: key, layerID: layer.id),
                              isLit: isLit)
            let shader = material["shader"] as? String == "genericimage4" ? "genericimage4" : "genericimage2"
            layer.composite = own(try compositePass(layer, blending: blending, extraCombos: joints, shader: shader))
            if !shape.clips.isEmpty {
                let inside = ["CLIPPINGTARGET": 1, "CLIPPINGUVS": 1]
                func clipped(_ pass: Pass) -> Pass { var pass = own(pass); pass.textures[8] = .buffer("_rt_clip"); return pass }
                made.bentInside = clipped(try pass(whole, key: key, extraCombos: joints.merging(inside) { $1 }, layerID: layer.id))
                made.finishedInside = clipped(try compositePass(layer, blending: blending, extraCombos: joints.merging(inside) { $1 }, shader: shader))
                made.masks = try shape.clips.map { clip in
                    var combos = joints
                    if Self.combo("SPRITESHEET", of: material) != 0 { combos["SPRITESHEET"] = 1 }
                    return own(try pass(["shader": "clippingmaskimage4", "blending": "translucent", "textures": ["", clip.mask.isEmpty ? "util/white" : clip.mask]], key: "clip", extraCombos: combos))
                }
                if unclip == nil { unclip = try pass(["shader": "passthrough"], key: "clip") }
            }
            if let painted = puppet.meshes.dropFirst().first(where: \.isChannel), let path = painted.materials.first, let look = (resources.json(path)?["passes"] as? [[String: Any]])?.first,
               let picture = made.bent.textures[0], layer.grain != nil {
                made.channels = (self.mesh(painted), try pass(look, key: "\(layer.id)/\(path)", extraCombos: ["BLENDROWCOUNT": max(1, painted.channelRows)], layerID: layer.id), Self.isUpright(painted), picture)
                if plainCopy == nil { plainCopy = try pass(["shader": "passthrough"], key: "copy") }
            }
            made.isModern = material["shader"] as? String == "genericimage4"
            layer.puppet = made
        } else if isLit {
            layer.flat = try pass(whole, key: key, extraCombos: ["PRELIGHTING": 1], layerID: layer.id)
        }
    }

    /// A picture's material with what it leaves unsaid.
    private static func complete(_ material: [String: Any]) -> [String: Any] { ["depthtest": "enabled", "depthwrite": "enabled", "cullmode": "normal"].merging(material) { $1 } }

    private static func combo(_ name: String, of material: [String: Any]) -> Int {
        (material["combos"] as? [String: Any])?.first { $0.key.uppercased() == name }.flatMap { SceneEngineValue.number($0.value) }.map { Int($0) } ?? 0
    }

    // MARK: Models

    /// What else the shaders have to do for a mesh whose pieces fade or change their shape.
    private static func extras(_ mesh: SceneModel.Mesh) -> [String: Int] {
        var combos: [String: Int] = [:]
        if mesh.marks & 4 != 0 { combos["SKINNING_ALPHA"] = 1 }
        if mesh.morphs != nil { combos["MORPHING"] = 1; if mesh.marks & 0x2000 != 0 { combos["MORPHING_MODIFIERS"] = 1 } }
        return combos
    }

    /// Whether the picture's rows and the mesh's heights go opposite ways.
    private static func isUpright(_ mesh: SceneModel.Mesh) -> Bool {
        guard let place = mesh.layout.offset(of: SceneModel.Layout(rawValue: 0x20)) else { return true }
        let points = mesh.positions(), rows = mesh.vertices.withUnsafeBytes { bytes in points.indices.map { Double(bytes.loadUnaligned(fromByteOffset: $0 * mesh.layout.stride + place + 12, as: Float.self)) } }
        let middle = points.reduce(0) { $0 + $1.y } / Double(max(1, points.count)), row = rows.reduce(0, +) / Double(max(1, rows.count))
        var sum = 0.0
        for (point, own) in zip(points, rows) { sum += (point.y - middle) * (own - row) }
        return sum < 0
    }

    private static func joints(_ model: SceneModel) -> [String: Int] { model.joints.isEmpty ? [:] : ["SKINNING": 1, "BONECOUNT": model.joints.count] }

    private func model(_ path: String) throws -> SceneModel {
        if let known = models[path] { return known }
        guard models.count < 4096, let data = resources.data(path, limit: 256 * 1024 * 1024) else { throw SceneEngineError.unsupported("missing model") }
        let model = try SceneModelDecoder().decode(data)
        // As many as a shader has room for beside its other values.
        guard model.joints.count <= 240 else { throw SceneEngineError.unsupported("The model has too many joints.") }
        models[path] = model
        return model
    }

    private func mesh(_ shape: SceneModel.Mesh) -> SceneEngineMesh {
        let made = SceneEngineMesh(shape)
        meshes.append(made)
        glBindVertexArray(vertexArray)
        return made
    }

    private func rig(_ model: SceneModel, _ layer: Layer, _ object: [String: Any]) throws -> SceneEngineRig {
        var notes: [[String: Any]] = []
        let tracks = (object["animationlayers"] as? [[String: Any]] ?? []).prefix(64).enumerated().compactMap { index, item -> SceneEngineRig.Track? in
            guard let animation = SceneEngineValue.number(item["animation"]).map({ Int($0) }) else { return nil }
            let key = "\(layer.id)/animation/\(item["id"] as? Int ?? index)"
            func value(_ name: String) -> SceneEngineValue { SceneEngineValue(item[name], user: user, fallback: [1]) }
            let track = SceneEngineRig.Track(name: item["name"] as? String ?? "", key: key, animation: animation, isAdditive: item["additive"] as? Bool ?? false,
                                             rate: value("rate"), blend: value("blend"), visible: SceneEngineValue.bool(item["visible"], user: user, fallback: true),
                                             comesSoftly: SceneEngineValue.bool(item["blendin"], user: user, fallback: false), goesSoftly: SceneEngineValue.bool(item["blendout"], user: user, fallback: false),
                                             blendTime: SceneEngineValue(item["blendtime"], user: user, fallback: [0.5]).base[0])
            notes.append(["id": key, "name": track.name, "animation": track.animation, "rate": track.rate.base[0], "blend": track.blend.base[0], "visible": track.visible, "additive": track.isAdditive, "blendin": track.comesSoftly, "blendout": track.goesSoftly, "blendtime": track.blendTime,
                          "scripts": ["rate", "blend", "visible"].flatMap { scripts(item[$0], as: $0) }])
            return track
        }
        layer.parts["tracks"] = notes
        layer.parts["clips"] = model.animations.map { clip in
            ["id": clip.id, "name": clip.name, "frames": max(1, clip.length), "fps": clip.framesPerSecond, "mode": clip.mode.rawValue, "events": Self.notes(clip)] as [String: Any]
        }
        layer.parts["shapes"] = model.meshes.first?.morphs?.targets.map(\.name) ?? []
        layer.parts["bones"] = model.joints.map { ["name": $0.name, "parent": $0.parent] as [String: Any] }
        layer.parts["attachments"] = model.attachments.map { ["name": $0.name, "joint": $0.joint, "matrix": Self.floats($0.transform).map(Double.init)] as [String: Any] }
        return SceneEngineRig(model: model, tracks: tracks)
    }

    /// The names its author put on moments of an animation; those of the editor's own machinery stay inside.
    private static func notes(_ clip: SceneModel.Animation) -> [[String: Any]] {
        clip.events.filter { event in
            guard event.name.hasPrefix("{"), let note = try? JSONSerialization.jsonObject(with: Data(event.name.utf8)) as? [String: Any] else { return true }
            return SceneEngineValue.number(note["type"]) != 1 || note["name"] == nil
        }.map { ["name": $0.name, "frame": $0.time * clip.framesPerSecond] }
    }

    private func loadModel(_ layer: Layer, _ object: [String: Any], _ path: String) throws {
        let model = try model(path), joints = Self.joints(model)
        var passes: [String: Pass] = [:]
        let parts = try model.meshes.enumerated().filter { !$1.indices.isEmpty }.map { index, shape in
            // Only the first mesh can change its shape.
            let morphs = index == 0 ? shape.morphs : nil, isStream = !shape.layout.contains(.wide)
            let looks = try shape.materials.map { path -> Pass in
                if morphs == nil, let known = passes[path] { return known }
                guard let material = (resources.json(path)?["passes"] as? [[String: Any]])?.first else { throw SceneEngineError.unsupported("missing material") }
                var combos = shape.layout.contains(.joints) ? joints : [:]
                if let morphs { combos["MORPHING"] = 1; if isStream, morphs.targets.contains(where: { !$0.normals.isEmpty }) { combos["MORPHING_NORMALS"] = 1 } }
                var made = try pass(material, key: "\(layer.id)/\(path)", extraCombos: combos, layerID: layer.id, isSolid: true)
                if let morphs {
                    let picture = textures["$morph/\(layer.id)"] ?? .morphs(morphs, isStream: isStream)
                    textures["$morph/\(layer.id)"] = picture; made.textures[5] = .texture(picture)
                    return made
                }
                passes[path] = made
                return made
            }
            return Part(mesh: mesh(shape), looks: looks)
        }
        // What can be looked through is painted over the rest of the model.
        let isClear = parts.map { SceneEngineRules.blending[$0.looks[0].blending] != nil }
        let sorted = zip(parts, isClear).filter { !$1 }.map(\.0) + zip(parts, isClear).filter { $1 }.map(\.0)
        layer.walks = SceneEngineValue.bool(object["rootmotion"], user: user, fallback: false)
        layer.content = .model(Model(rig: try rig(model, layer, object), parts: sorted, look: Int(SceneEngineValue.number(object["skin"]) ?? 0), isClose: layer.isClose))
    }

    /// A shape that a script has built, once more whenever it changes.
    private func loadShape(_ layer: Layer, _ name: String) throws {
        var looks: [String: Pass] = [:]
        if case .model(let old) = layer.content {
            for part in old.parts {
                part.mesh.delete()
                meshes.removeAll { $0 === part.mesh }
                if let key = part.path { looks[key] = part.looks[0] }
            }
        }
        layer.source["model"] = name
        let sizes = ["position": ("a_Position", 3), "normal": ("a_Normal", 3), "tangentSigned": ("a_Tangent4", 4), "uv": ("a_TexCoord", 2), "uvVec4": ("a_TexCoordVec4", 4), "color": ("a_Color", 4)]
        let parts = try (frame.meshes[name]?.shapes ?? []).compactMap { shape -> Part? in
            guard let path = shape["material"] as? String, let vertices = (shape["vertices"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let indices = (shape["indices"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return nil }
            var offset = 0
            let format = (shape["format"] as? [String] ?? []).compactMap { sizes[$0] }.map { name, size -> SceneEngineMesh.Part in
                defer { offset += size * 4 }
                return SceneEngineMesh.Part(name: name, size: size, offset: offset)
            }
            guard offset > 0, !indices.isEmpty else { return nil }
            let count = UInt32(vertices.count / offset), numbers = indices.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            guard numbers.allSatisfy({ $0 < count }) else { return nil }
            var look = looks[path]
            if look == nil {
                guard let material = (resources?.json(path)?["passes"] as? [[String: Any]])?.first else { throw SceneEngineError.unsupported("missing material") }
                look = try pass(material, key: "\(layer.id)/\(path)", layerID: layer.id, isSolid: isPerspective)
                looks[path] = look
            }
            let mesh = SceneEngineMesh(parts: format, stride: offset, vertices: vertices, indices: numbers)
            meshes.append(mesh)
            return Part(mesh: mesh, looks: [look!], path: path)
        }
        glBindVertexArray(vertexArray)
        layer.content = .model(Model(rig: SceneEngineRig(model: SceneModel(), tracks: []), parts: parts, look: 0, isClose: layer.isClose))
    }

    /// Where the middle of a layer lies when the named side of it is at its origin.
    private static func anchor(_ alignment: String, size: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(alignment.contains("left") ? size.x / 2 : alignment.contains("right") ? -size.x / 2 : 0,
              alignment.contains("top") ? -size.y / 2 : alignment.contains("bottom") ? size.y / 2 : 0)
    }

    /// What was found in the files of layers that scripts made, once each.
    func takeLateScripts() -> [[String: Any]] {
        defer { lateScripts = [] }
        return lateScripts
    }

    /// A sound a script added.
    func sound(of object: [String: Any]) -> Sound? {
        guard let resources else { return nil }
        return Self.sounds([object], resources: resources, user: user).first
    }

    /// Adds layers that scripts made since the last picture and follows their order.
    private func followScripts() {
        if frame.created.count > createdCount {
            for item in frame.created[createdCount...].prefix(4096) {
                guard let id = item["id"] as? Int, layersByID[id] == nil, var object = item["object"] as? [String: Any] else { continue }
                object["id"] = id
                object["visible"] = true
                let count = layers.count
                user.isLoading = true
                defer { user.isLoading = false }
                do {
                    try load([object])
                    if let layer = layersByID[id], let note = describe(layer, object) { lateScripts.append(note) }
                } catch { layers = Array(layers.prefix(count)); issues.append("Created layer: \(error.localizedDescription)") }
            }
            createdCount = frame.created.count
            if solid == nil, layers.contains(where: \.needsDepth) { solid = try? makeSolid() }
        }
        for command in frame.commands.dropFirst(commandCount) {
            if command["action"] as? String == "effect", let id = command["id"] as? Int, let key = command["effect"] as? String,
               let effect = layersByID[id]?.effects.first(where: { $0.key == key }) {
                for name in (command["function"] as? String).flatMap({ effect.functions[$0] }) ?? [] {
                    if let texture = kept[key + name] { wipe(texture, effect.buffers.first { $0.name == name }?.clear ?? .zero) }
                }
                continue
            }
            guard let id = command["id"] as? Int else { continue }
            if command["action"] as? String == "destroy" {
                layers.removeAll { $0.id == id }
                if let layer = layersByID.removeValue(forKey: id) { layer.forget() }
                continue
            }
            if let layer = layersByID[id], let rig = layer.puppet?.rig ?? layer.modelRig {
                func three(_ key: String) -> SIMD3<Double> {
                    let numbers: [Double] = (command[key] as? [Any] ?? []).map { SceneEngineValue.number($0) ?? 0 } + [0, 0, 0]
                    return SIMD3(numbers[0], numbers[1], numbers[2])
                }
                if command["action"] as? String == "push" { rig.push(command["bone"], move: three("move"), turn: three("turn")) }
                if command["action"] as? String == "rest" { rig.rest(command["bone"]) }
                continue
            }
            guard case .particles(let system, _)? = layersByID[id]?.content else { continue }
            switch command["action"] as? String {
            case "play": system.play()
            case "stop": system.stop()
            case "emit": system.burst(Int(SceneEngineValue.number(command["count"]) ?? 1))
            default: system.isStopped = true
            }
        }
        commandCount = frame.commands.count
        for (name, mesh) in frame.meshes where meshRevisions[name] != mesh.revision {
            meshRevisions[name] = mesh.revision
            for layer in layers where layer.source["model"] as? String == name { try? loadShape(layer, name) }
        }
        guard let order = frame.order, order != drawnOrder else { return }
        drawnOrder = order
        let position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Layers the scripts do not know keep their place at the front.
        layers = layers.enumerated().sorted { left, right in
            let a = position[left.element.id] ?? Int.max, b = position[right.element.id] ?? Int.max
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
        layersByID = Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Puts a finished layer on the scene; blend modes other than normal mix with what is already there.
    private func compositePass(_ layer: Layer, blending: String, extraCombos: [String: Int] = [:], testsDepth: Bool? = nil, shader: String = "genericimage2") throws -> Pass {
        // The last of the ways to mix is the one the graphics card knows itself.
        let isAdded = layer.blendMode == 31
        var made = try pass(["shader": shader, "blending": isAdded ? "additive" : blending, "combos": ["VERSION": 2, "BLENDMODE": isAdded ? 0 : layer.blendMode]], key: "composite", extraCombos: extraCombos)
        if case .picture(let own) = layer.content { made.testsDepth = own.testsDepth; made.writesDepth = own.writesDepth && SceneEngineRules.blending[made.blending] == nil }
        if let testsDepth { made.testsDepth = testsDepth }
        return made
    }

    /// How a picture lies on a path. Puppets and pictures of the whole screen cannot.
    private func loadBending(_ layer: Layer, _ object: [String: Any]) throws {
        let isText: Bool, blending: String
        switch layer.content {
        case .text: isText = true; blending = "translucent"
        case .picture where layer.puppet == nil && !layer.isScreen: isText = false; blending = layer.composite?.blending ?? "translucent"
        default: return
        }
        let defaults = ["pathdeformmode": 0.0, "pathdeformorientation": 0, "pathdeformprogress": 1, "pathdeformwidth": 0, "pathdeformlength": 0, "pathdeformfeather": 0, "pathdeformalignstart": 1, "pathdeformalignend": 1, "pathdeformalign": 1]
        var bending = Bending(isOn: followed(object["pathdeform"]) { [weak layer] in layer?.bending?.isOn = $0 }, source: SceneEngineValue.number(object["pathdeformsource"]).map { Int($0) },
                              values: Dictionary(uniqueKeysWithValues: defaults.map { ($0, SceneEngineValue(object[$0], user: user, fallback: [$1])) }))
        let bent = ["PATHDEFORMATION": 1]
        bending.finished = try compositePass(layer, blending: blending, extraCombos: bent, testsDepth: isText ? layer.composite?.testsDepth : nil, shader: "genericimage4")
        if let path = object["image"] as? String, let file = resources.json(path)?["material"] as? String, let material = (resources.json(file)?["passes"] as? [[String: Any]])?.first {
            let whole = Self.complete(material)
            if Self.combo("LIGHTING", of: whole) != 0 { bending.flat = try pass(whole, key: "\(layer.id)/material", extraCombos: ["PRELIGHTING": 1, "PATHDEFORMATION": 1], layerID: layer.id) }
        }
        layer.bending = bending
    }

    /// Where the edge of the screen has moved a text that holds on to it.
    private func hold(_ side: String) -> SIMD3<Double> {
        let left = part.minX, right = canvas.x - part.maxX, bottom = part.minY, top = canvas.y - part.maxY
        return SIMD3(side.contains("left") ? left : side.contains("right") ? -right : (left - right) / 2,
                     side.contains("bottom") ? bottom : side.contains("top") ? -top : (bottom - top) / 2, 0)
    }

    private func loadText(_ layer: Layer, _ object: [String: Any]) throws {
        func read() -> (SceneEngineText, String) {
            layer.source = user.quietly { object.compactMapValues { SceneEngineValue.resolve($0, user: user) } }
            let style = SceneEngineText(values: layer.source, isDeep: isDeep, shapes: letterShapes, packed: font)
            return (style, SceneEngineValue.text(ofLetters: layer.source["text"]))
        }
        let (style, value) = read()
        var look = try pass(["shader": "genericimage2", "blending": "translucent", "combos": ["VERSION": 2]], key: "text")
        look.testsDepth = isPerspective && object["depthtest"] as? String == "enabled"
        let composite = try compositePass(layer, blending: "translucent", testsDepth: look.testsDepth)
        func letters(_ look: LetterLook, _ shader: String, _ combos: [String: Int]) throws {
            var made = try pass(["shader": shader, "blending": "translucent"], key: "text", extraCombos: combos)
            made.testsDepth = composite.testsDepth
            layer.letters[look] = made
        }
        try letters(.ground, "flat", [:]); try letters(.plain, SceneEngineLetterShader.name, [:]); try letters(.colorful, SceneEngineLetterShader.name, ["COLORFONT": 1])
        // Scripts and settings may still ask for any of them.
        let mayChange = !scriptSources.isEmpty || ["msdf", "outline", "blur", "dropshadow"].contains { object[$0] is [String: Any] }, isOnPath = object["pathdeform"] != nil
        for outline in [false, true] where mayChange || outline == (style.outline != nil) {
            for blur in [false, true] where mayChange || blur == (style.blur > 0) {
                for shadow in [false, true] where mayChange || isOnPath || shadow == (style.shadow != nil) {
                    guard mayChange || style.staysSharp else { continue }
                    let combos = ["MSDF": 1, "OUTLINE_ENABLED": outline ? 1 : 0, "BLUR_ENABLED": blur ? 1 : 0, "DROP_SHADOW_ENABLED": shadow ? 1 : 0]
                    try letters(.field(outline: outline, blur: blur, shadow: shadow, isShadowAlone: false), SceneEngineLetterShader.name, combos)
                    if shadow, isOnPath { try letters(.field(outline: outline, blur: blur, shadow: true, isShadowAlone: true), SceneEngineLetterShader.name, combos.merging(["SHADOW_ONLY": 1]) { $1 }) }
                }
            }
        }
        if object["pathdeform"] != nil { layer.lifted = try? pass(["shader": "passthrough"], key: "text", extraCombos: ["UNPREMULTIPLY": 1]) }
        layer.behind = try? pass(["shader": "composelayer", "textures": ["_rt_FullFrameBuffer"]], key: "text")
        layer.content = .text(style, value, look)
        layer.composite = composite
        user.follow(object.map(\.value)) { [weak layer] in
            guard let layer else { return }
            let (style, value) = read()
            layer.content = .text(style, value, look)
            layer.style = nil; layer.text?.key = ""
        }
    }

    private func font(_ path: String) -> CGFont? {
        if let known = fonts[path] { return known }
        guard !path.isEmpty, !path.hasPrefix("systemfont_"), let data = resources?.data(path, limit: 64 * 1024 * 1024), let provider = CGDataProvider(data: data as CFData), let font = CGFont(provider) else { return nil }
        fonts[path] = font
        return font
    }

    private func loadParticles(_ layer: Layer, _ object: [String: Any], _ path: String) throws {
        guard let settings = resources.json(path) else { throw SceneEngineError.unsupported("The particle description is missing.") }
        let system = SceneEngineParticles(settings: settings, override: object["instanceoverride"] as? [String: Any] ?? [:], user: user, version: version, isFlat: !isPerspective, isDeep: isDeep,
                                          seed: seed &+ UInt64(truncatingIfNeeded: layer.id) &* 104_729 &+ 1) { [resources] in resources?.json($0) }
        if !system.missing.isEmpty { issues.append("\(layer.name): particle parts not supported: \(system.missing.sorted().joined(separator: ", "))") }
        var parts: [ParticlePart] = []
        func add(_ system: SceneEngineParticles) throws {
            if system.isDrawn, let path = system.settings["material"] as? String, let material = (resources.json(path)?["passes"] as? [[String: Any]])?.first {
                var combos = ["THICKFORMAT": 1, "TRAILRENDERER": system.trail != nil || system.isTrailing ? 1 : 0], material = material
                if system.ribbon != nil, material["shader"] as? String == "genericparticle" { material["shader"] = "genericropeparticle" }
                if let name = (material["textures"] as? [Any])?.first as? String, try texture(name).animation != nil { combos["SPRITESHEET"] = 1 }
                var pass = try pass(material, key: "\(layer.id)", extraCombos: combos)
                // They always turn to the viewer, so they have no back.
                // Being see-through, they leave no depth behind either.
                pass.hidesBack = false; pass.writesDepth = false
                var picture: SceneEngineTexture?
                if case .texture(let texture)? = pass.textures[0] { picture = texture }
                parts.append(ParticlePart(system: system, pass: pass, texture: picture))
            }
            for child in system.children { try add(child) }
        }
        try add(system)
        layer.content = .particles(system, parts)
        layer.links = (object["dependencies"] as? [[String: Any]] ?? []).compactMap { item in
            guard let kind = Link.Kind(rawValue: item["type"] as? String ?? ""), let target = SceneEngineValue.number(item["id"]) else { return nil }
            return Link(kind: kind, index: Int(SceneEngineValue.number(item["index"]) ?? 0), target: Int(target), mask: (item["mask"] as? String).flatMap { $0.isEmpty ? nil : try? texture($0) })
        }
        if quarter == nil, layer.links.contains(where: { $0.kind == .picture }) {
            func made(_ hasMask: Bool) throws -> Pass { try pass(["shader": "downsample_quarter", "combos": hasMask ? ["WRITEALPHA": 1, "OPACITYMASK": 1] : ["WRITEALPHA": 1]], key: "quarter") }
            quarter = (try made(false), try made(true))
        }
        guard isScripted else { return }
        let given = object["instanceoverride"] as? [String: Any] ?? [:]
        layer.parts["instance"] = ["values": plain(given),
                                   "animations": given.compactMap { name, raw in animation(raw, of: name) }, "scripts": given.sorted { $0.key < $1.key }.flatMap { scripts($0.value, as: $0.key) }]
    }

    private func loadEffects(_ layer: Layer, _ object: [String: Any]) throws {
        let isShape = if case .shape = layer.content { true } else { false }
        var notes: [[String: Any]] = []
        for (index, item) in (object["effects"] as? [[String: Any]] ?? []).prefix(256).enumerated() {
            guard let file = item["file"] as? String else { continue }
            let key = "\(layer.id)/effect/\(item["id"] as? Int ?? index)"
            let visible = followed(item["visible"], fallback: true) { [weak self, weak layer] isOn in
                guard let self, let layer else { return }
                for index in layer.effects.indices where layer.effects[index].key == key { layer.effects[index].visible = isOn }
                if isScripted { rebased.objects[key, default: [:]]["visible"] = isOn }
            }
            // Scripts can bring back any effect.
            guard visible || isScripted else {
                if let name = SceneEngineUser.name(in: item["visible"]) { user.read(name) }
                continue
            }
            do {
                guard let definition = resources.json(file), let descriptors = definition["passes"] as? [[String: Any]], descriptors.count <= 32 else {
                    throw SceneEngineError.unsupported("missing effect file")
                }
                let folder = (file as NSString).deletingLastPathComponent
                let overrides = item["passes"] as? [[String: Any]] ?? []
                let materials = descriptors.filter { $0["command"] == nil }.count
                let hasConditions = descriptors.contains { $0["conditions"] != nil || ($0["bind"] as? [[String: Any]] ?? []).contains { $0["conditions"] != nil } }
                    || (definition["fbos"] as? [[String: Any]] ?? []).contains { $0["conditions"] != nil }
                let switches = hasConditions ? switches(descriptors, overrides, folder) : [:]
                func applies(_ item: [String: Any]) -> Bool { SceneEngineRules.holds(item["conditions"], switches) }
                var passes: [Pass] = [], next = 0, own: [[String: Any]] = []
                for descriptor in descriptors {
                    let command = descriptor["command"] as? String
                    // The scene's own settings are listed for the materials alone.
                    let number = next
                    if command == nil { next += 1 }
                    guard applies(descriptor) else { continue }
                    if let command {
                        guard ["copy", "swap"].contains(command) else { throw SceneEngineError.unsupported("unknown command \(command)") }
                        var made = try pass(["shader": "passthrough"], key: key)
                        let source = descriptor["source"] as? String ?? "previous", target = descriptor["target"] as? String
                        if command == "swap" {
                            guard let target else { throw SceneEngineError.unsupported("a swap without a target") }
                            made.swaps = (source, target)
                        } else { made.copies = source; made.target = target }
                        passes.append(made)
                        continue
                    }
                    guard let path = descriptor["material"] as? String,
                          let material = (resources.json(path, effect: folder)?["passes"] as? [[String: Any]])?.first else {
                        throw SceneEngineError.unsupported("missing effect material")
                    }
                    var binds: [Int: String] = [:]
                    for bind in descriptor["bind"] as? [[String: Any]] ?? [] where applies(bind) {
                        if let slot = bind["index"] as? Int, let name = bind["name"] as? String { binds[slot] = name }
                    }
                    let name = materials == 1 ? key : key + "/pass/\(number)"
                    var pass = try pass(material, override: number < overrides.count ? overrides[number] : [:], binds: binds, key: name, effect: folder, extraCombos: isShape ? ["DIRECTDRAW": 1] : [:], layerID: layer.id)
                    pass.target = descriptor["target"] as? String
                    pass.composes = descriptor["compose"] as? Bool == true
                    passes.append(pass)
                    if var note = self.materials[name] { note["file"] = path; note["name"] = ((path as NSString).lastPathComponent as NSString).deletingPathExtension; own.append(note) }
                }
                // Scenes made long ago name an effect's buffer with the layer's number behind it.
                let names = (definition["fbos"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                for index in passes.indices {
                    for (slot, source) in passes[index].textures {
                        guard let name = source.buffer, Self.referencedLayer(name) == nil, !names.contains(name),
                              let own = names.first(where: { name.hasPrefix($0 + "_") }) else { continue }
                        passes[index].textures[slot] = source.reading(own)
                    }
                }
                // A buffer that is read before it is written carries something over from the last picture.
                var written: Set<String> = [], carried: Set<String> = []
                for pass in passes {
                    if let (first, second) = pass.swaps { carried.formUnion([first, second]); continue }
                    for name in pass.textures.values.compactMap(\.buffer) where !written.contains(name) { carried.insert(name) }
                    if let source = pass.copies, !written.contains(source) { carried.insert(source) }
                    if let target = pass.target { written.insert(target) }
                }
                let buffers = (definition["fbos"] as? [[String: Any]] ?? []).prefix(16).compactMap { item -> Buffer? in
                    guard let name = item["name"] as? String, applies(item) else { return nil }
                    var made = Buffer(name: name, scale: max(1, SceneEngineValue.number(item["scale"]) ?? 1), isKept: carried.contains(name))
                    func side(_ key: String) -> Double? { SceneEngineValue.number(item[key]).flatMap { $0 > 0 && $0 <= 4096 ? $0.rounded(.down) : nil } }
                    made.fit = side("fit"); made.own = (side("width"), side("height"))
                    made.repeats = item["uvs"] as? String == "repeat"
                    // Without a word about it, a buffer is like the picture it helps to make.
                    if let storage = (item["format"] as? String).flatMap(SceneEngineTexture.Storage.init), storage != (isDeep ? .deep : .plain) { made.storage = storage }
                    let clear = SceneEngineValue(item["clear"], user: [:], fallback: [0, 0, 0, 0]).base
                    made.clear = SIMD4(clear[0], clear[1], clear[2], clear[3])
                    return made
                }
                let functions = (definition["functions"] as? [String: [String: Any]] ?? [:]).filter { $0.value["action"] as? String == "clear" }
                    .compactMapValues { $0["fbos"] as? [String] }
                layer.effects.append(Effect(key: key, visible: visible, passes: passes, buffers: Array(buffers), functions: functions))
                notes.append(["id": key, "name": item["name"] as? String ?? "", "visible": visible, "materials": own, "scripts": scripts(item["visible"], as: "visible")])
            } catch {
                issues.append("\(layer.name) – \((file as NSString).deletingLastPathComponent): \(error.localizedDescription)")
            }
        }
        if isScripted { layer.parts["effects"] = notes }
    }

    /// The switches of a whole effect, which decide what some of its steps are there for.
    private func switches(_ descriptors: [[String: Any]], _ overrides: [[String: Any]], _ folder: String) -> [String: Int] {
        var result: [String: Int] = [:]
        func take(_ list: Any?) {
            for (name, value) in list as? [String: Any] ?? [:] { if let value = SceneEngineValue.number(value) { result[name.uppercased()] = Int(value) } }
        }
        let materials = descriptors.compactMap { $0["material"] as? String }.compactMap { (resources.json($0, effect: folder)?["passes"] as? [[String: Any]])?.first }
        for shader in Set(materials.compactMap { $0["shader"] as? String }) {
            for stage in [".vert", ".frag"] { result.merge(SceneEngineShaderSource.defaultCombos(resources.shaderSource(shader + stage, effect: folder) ?? "")) { max($0, $1) } }
        }
        for material in materials { take(material["combos"]) }
        for item in overrides { take(item["combos"]) }
        return result
    }

    /// Light that shows in the air.
    private func loadGlow() throws {
        let kinds = Set(layers.compactMap { layer in if case .light(let light) = layer.content, light.glow != nil { light.kind } else { nil } })
        guard !kinds.isEmpty, quality.volumetrics != .off else { return }
        do {
            for kind in kinds {
                for (isAround, isShaded) in [(false, false), (true, false)] + (lighting.hasShadows ? [(false, true), (true, true)] : []) {
                    var combos = ["QUALITY": quality.volumetrics.step]
                    if isShaded { combos["SHADOW"] = 1 }
                    if kind == .point { combos["POINTLIGHT"] = 1 }
                    if isAround { combos["FULLSCREEN"] = 1 }
                    glowPasses["\(kind)\(isAround)\(isShaded)"] = try pass(["shader": "volumetricsfront", "blending": "additive"], key: "glow", extraCombos: combos)
                }
            }
            if resources.shaderSource("volumetricscombine.frag", effect: nil) != nil {
                // Newer engine files keep the light from running over edges, and let it hide what lies behind.
                let depth: [Any] = ["", "_rt_volumetricsBack"]
                glowPasses["softenfalse"] = try pass(["shader": "blur_k3", "textures": depth], key: "glow", extraCombos: ["DEPTHAWARE": 1])
                glowPasses["add"] = try pass(["shader": "volumetricscombine", "blending": "translucent", "textures": depth], key: "glow")
            } else {
                for isVertical in [false, true] { glowPasses["soften\(isVertical)"] = try pass(["shader": "blur_k3"], key: "glow", extraCombos: ["VERTICAL": isVertical ? 1 : 0]) }
                glowPasses["add"] = try pass(["shader": "passthrough", "blending": "additive"], key: "glow")
            }
            glow = try SceneEngineGlow(width: width, height: height, isDeep: isDeep)
        } catch {
            // The scene is whole without it.
            glowPasses = [:]
            issues.append("light in the air: \(error.localizedDescription)")
        }
    }

    private func loadBloom(_ setting: (String, [Double]) -> SceneEngineValue) throws {
        let tint = setting("bloomtint", [1, 1, 1])
        if isDeep {
            bloomSettings = (setting("bloomhdrstrength", [2]), setting("bloomhdrthreshold", [1]), tint)
            let count = min(12, max(1, Int(setting("bloomhdriterations", [8]).base[0])))
            deepBloom = (try pass(["shader": "hdr_downsample"], key: "bloom", extraCombos: ["BLOOM": 1]), try pass(["shader": "hdr_downsample"], key: "bloom"),
                         try pass(["shader": "hdr_downsample", "blending": "additive"], key: "bloom", extraCombos: ["UPSAMPLE": 1]),
                         try pass(["shader": "combine_hdr"], key: "bloom", extraCombos: ["LINEAR": 1]), count, setting("bloomhdrscatter", [1.619]), setting("bloomhdrfeather", [0.1]))
            makeBrights(count)
            return
        }
        bloomSettings = (setting("bloomstrength", [2]), setting("bloomthreshold", [0.65]), tint)
        bloom = try ["downsample_quarter_bloom", "downsample_eighth_blur_v", "blur_h_bloom", "combine"].map {
            try pass(["shader": $0], key: "bloom")
        }
    }

    private func texture(_ name: String, effect: String? = nil) throws -> SceneEngineTexture {
        if let loaded = textures[name] { return loaded }
        guard textures.count < 8192, let data = resources.texture(name, effect: effect) else { throw SceneEngineError.unsupported("missing picture \(name)") }
        let limit = quality.textureLimit(max(width, height) > 2048 ? 4096 : 2048, picture: max(width, height))
        let loaded = try SceneEngineTexture.load(data, maximumDimension: limit)
        textures[name] = loaded
        return loaded
    }

    /// The picture that the user has chosen for a setting; without one the scene's own stays.
    private func userPicture(_ name: String, effect: String?) -> SceneEngineTexture? {
        user.read(name)
        guard let path = user[name] as? String, !path.isEmpty else { return nil }
        if let own = try? texture((path as NSString).deletingPathExtension, effect: effect) { return own }
        let key = "$user/" + path, limit = 256 * 1024 * 1024
        if let known = textures[key] { return known }
        let isChosen = path.hasPrefix("/"), size = isChosen ? (try? URL(filePath: path).resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max : 0
        guard size <= limit, let data = isChosen ? try? Data(contentsOf: URL(filePath: path), options: .mappedIfSafe) : resources.data(path, limit: limit),
              let made = try? SceneEngineTexture.file(data, maximumDimension: quality.textureLimit(4096, picture: max(width, height))) else { return nil }
        textures[key] = made
        return made
    }

    private func pass(_ material: [String: Any], override: [String: Any] = [:], binds: [Int: String] = [:], key: String,
                      effect: String? = nil, extraCombos: [String: Int] = [:], layerID: Int? = nil, isSolid: Bool = false) throws -> Pass {
        guard let shader = material["shader"] as? String,
              let vertexSource = SceneEngineLetterShader.source(shader + ".vert", resources) ?? resources.shaderSource(shader + ".vert", effect: effect),
              let fragmentSource = SceneEngineLetterShader.source(shader + ".frag", resources) ?? resources.shaderSource(shader + ".frag", effect: effect) else { throw SceneEngineError.unsupported("missing shader") }
        let include: (String) -> String? = { [resources] in resources?.shaderSource($0, effect: effect) }
        let fragment = try SceneEngineShaderSource.expand(fragmentSource, include: include)
        let vertex = SceneEngineShaderSource.parted(vertex: try SceneEngineShaderSource.expand(vertexSource, include: include), from: fragment)
        let metadata = SceneEngineShaderSource.metadata(vertex + "\n" + fragment)
        var sources: [Int: Source] = [:]
        func assign(_ list: Any?) throws {
            for (slot, item) in (list as? [Any] ?? []).prefix(16).enumerated() {
                guard let name = item as? String, !name.isEmpty else { continue }
                sources[slot] = name.hasPrefix("_rt_") || name.hasPrefix("_alias_") ? .buffer(name) : .texture(try texture(name, effect: effect))
            }
        }
        func assignUser(_ list: Any?) throws {
            for (slot, item) in (list as? [Any] ?? []).prefix(16).enumerated() {
                guard let item = item as? [String: Any], let name = item["name"] as? String else { continue }
                guard item["type"] as? String == "system" else {
                    if let picture = userPicture(name, effect: effect) { sources[slot] = .texture(picture) }
                    continue
                }
                guard ["$mediaThumbnail", "$mediaPreviousThumbnail"].contains(name) else { throw SceneEngineError.unsupported("unknown system picture") }
                sources[slot] = .artwork(previous: name == "$mediaPreviousThumbnail", fallback: sources[slot])
            }
        }
        try assign(material["textures"]); try assignUser(material["usertextures"])
        try assign(override["textures"]); try assignUser(override["usertextures"])
        for (slot, name) in binds { sources[slot] = .buffer(name) }

        var combos = SceneEngineShaderSource.defaultCombos(vertex + "\n" + fragment)
        for item in metadata {
            guard let combo = item.combo, let slot = Int(item.name.replacingOccurrences(of: "g_Texture", with: "")) else { continue }
            combos[combo] = sources[slot] == nil ? 0 : 1
            guard case .texture(let texture)? = sources[slot] else { continue }
            for (name, isUsed) in zip(item.channels, texture.channels) where isUsed { if let name { combos[name] = 1 } }
        }
        for list in [material["combos"], override["combos"]] {
            for (name, value) in list as? [String: Any] ?? [:] { if let value = SceneEngineValue.number(value) { combos[name.uppercased()] = Int(value) } }
        }
        combos.merge(extraCombos) { _, new in new }
        combos.merge(lighting.combos) { _, new in new }
        combos["SCENE_ORTHO"] = isPerspective ? 0 : 1
        if isSolid, isPerspective, quality.occlusion != .off, combos["RECEIVESSAO"] != 0 { combos["SCENESSAO"] = 1 }
        if isDeep { combos["HDR"] = 1 }
        if combos["FOG"] ?? 0 != 0 { for name in ["FOG_DIST", "FOG_HEIGHT"] where fog[name] != nil { combos[name] = 1; combos["FOG_COMPUTED"] = 1 } }
        let blending = material["blending"] as? String ?? "normal"
        if blending == "alphatocoverage" { combos["ALPHATOCOVERAGE"] = 1 }
        combos["NATIVEBLENDPREP"] = SceneEngineRules.preparing[blending]
        for (slot, source) in sources { if case .texture(let texture) = source { combos["TEX\(slot)FORMAT"] = texture.format } }
        // Defaults come last: a picture nobody chose must not switch its feature on.
        for item in metadata where item.type.hasPrefix("sampler") {
            guard let slot = Int(item.name.replacingOccurrences(of: "g_Texture", with: "")), sources[slot] == nil,
                  let name = item.value as? String, !name.isEmpty else { continue }
            if name.hasPrefix("_rt_") || name.hasPrefix("_alias_") { sources[slot] = .buffer(name) }
            else if let texture = try? texture(name, effect: effect) { sources[slot] = .texture(texture) }
        }
        let identity = shader + (effect ?? "") + combos.sorted { $0.key < $1.key }.map { "|\($0.key)=\($0.value)" }.joined()
        let program: SceneEngineProgram
        if let existing = programs[identity] { program = existing }
        else {
            guard programs.count < 4096 else { throw SceneEngineError.unsupported("too many shaders") }
            let stages = SceneEngineShaderSource.stages(vertex: vertex, fragment: fragment, combos: combos)
            do { program = try SceneEngineProgram(vertex: stages.vertex, fragment: stages.fragment, metadata: metadata) }
            catch { throw SceneEngineError.shader("\(shader): \(error.localizedDescription)") }
            programs[identity] = program
        }
        for own in SceneEngineProgram.ownPictures.values where program.samplers.contains(where: { $0.slot == own.slot }) && sources[own.slot] == nil { sources[own.slot] = .buffer(own.buffer) }
        for sampler in program.samplers { if let name = sources[sampler.slot]?.buffer { usedBuffers.insert(name) } }
        var given = material["constantshadervalues"] as? [String: Any] ?? [:]
        given.merge(override["constantshadervalues"] as? [String: Any] ?? [:]) { _, new in new }
        // The older way to let a setting decide a value: the setting's name, and what it is called in the material.
        for list in [material["usershadervalues"], override["usershadervalues"]] {
            for (name, value) in list as? [String: Any] ?? [:] {
                guard let value = value as? String, user[name] != nil else { continue }
                var bound: [String: Any] = ["user": name]
                bound["value"] = (given[value] as? [String: Any])?["value"] ?? given[value]
                given[value] = bound
            }
        }
        var constants: [String: Constant] = [:]
        for uniform in program.uniforms {
            guard let item = program.metadata[uniform.name] else { continue }
            let size = [GLenum(GL_FLOAT_VEC2): 2, GLenum(GL_FLOAT_VEC3): 3, GLenum(GL_FLOAT_VEC4): 4][uniform.type] ?? 1
            let initial = SceneEngineValue(item.value, user: [:], fallback: [Double](repeating: 0, count: size)).base
            var raw = given[item.material] ?? item.label.flatMap { given[$0] }
            // Words are only for values with several parts.
            if size == 1, raw is String { raw = 0 }
            let value = SceneEngineValue(raw, user: user, fallback: initial)
            var scriptKey: String?
            if isScripted, layerID != nil {
                scriptKey = key + "/" + item.material
                // The same picture can be drawn by more than one program.
                var note = materials[key] ?? ["id": key, "values": [:] as [String: Any], "animations": [] as [Any], "scripts": [] as [Any]]
                var values = note["values"] as? [String: Any] ?? [:]
                if values[item.material] == nil {
                    func current() -> Any { user.quietly { size == 1 ? value.base[0] as Any : value.base } }
                    values[item.material] = current()
                    let material = item.material
                    user.follow([raw]) { [weak self] in self?.rebased.objects[key, default: [:]][material] = current() }
                    note["values"] = values
                    note["scripts"] = (note["scripts"] as? [Any] ?? []) + scripts(raw, as: item.material)
                    if let animation = animation(raw, of: item.material) { note["animations"] = (note["animations"] as? [Any] ?? []) + [animation] }
                    materials[key] = note
                }
            }
            constants[uniform.name] = Constant(value: value, scriptKey: scriptKey)
        }
        var made = Pass(key: isScripted && layerID != nil ? key : nil, program: program, textures: sources, constants: constants, blending: blending)
        // A model hides what is behind it unless its material says otherwise; a picture is the other way round.
        func setting(_ name: String, _ on: String) -> Bool { (material[name] as? String).map { $0 == on } ?? isSolid }
        made.testsDepth = setting("depthtest", "enabled"); made.hidesBack = setting("cullmode", "normal")
        // What can be looked through never hides what is drawn after it.
        made.writesDepth = setting("depthwrite", "enabled") && SceneEngineRules.blending[blending] == nil
        if made.key != nil, var note = materials[key] ?? ["id": key] as [String: Any]? {
            note["states"] = ["blending": blending, "colorwrite": material["colorwrite"] as? String ?? "enabled", "depthtest": made.testsDepth ? "enabled" : "disabled",
                              "depthwrite": setting("depthwrite", "enabled") ? "enabled" : "disabled", "cullmode": made.hidesBack ? "normal" : "nocull"]
            materials[key] = note
        }
        return made
    }

    // MARK: Scripts

    private func scripts(_ raw: Any?, as property: String) -> [[String: Any]] {
        guard let object = raw as? [String: Any], let source = object["script"] as? String else { return [] }
        let given = object["scriptproperties"] as? [String: Any] ?? [:]
        func properties() -> [String: Any] { user.quietly { given.compactMapValues { SceneEngineValue.resolve($0, user: user) } } }
        scriptCount += 1
        let key = scriptCount
        user.follow(given.map(\.value)) { [weak self] in self?.rebased.scripts[key] = properties() }
        return [["key": key, "property": property, "source": source, "properties": properties()]]
    }

    /// An animation as scripts control it.
    private func animation(_ raw: Any?, of property: String) -> [String: Any]? {
        guard let object = raw as? [String: Any], object["animation"] != nil else { return nil }
        return user.quietly {
            let count = max(1, SceneEngineValue.numbers(SceneEngineValue.resolve(raw, user: user)).count)
            let value = SceneEngineValue(raw, user: user, fallback: [Double](repeating: 0, count: count))
            return value.control(of: property)
        }
    }

    /// A layer as scripts see it.
    private func describe(_ layer: Layer, _ object: [String: Any]) -> [String: Any]? {
        guard isScripted || layer.id < 0 else { return nil }
        let kind = ["image", "text", "particle", "model", "light", "sound", "camera", "shape", "sprite"].first { object[$0] is String || object[$0] is [Any] || object[$0] is [String: Any] } ?? "group"
        var values = plain(object)
        // Scripts count angles in degrees, the scene file in radians.
        values.merge(["origin": layer.origin.base, "scale": layer.scale.base, "angles": layer.angles.base.map { $0 * 180 / .pi }, "color": layer.color.base, "alpha": layer.alpha.base[0], "visible": layer.visible,
                      "brightness": layer.brightness.base[0]]) { $1 }
        followSettings(layer, object)
        var item = layer.parts
        item.merge(["id": layer.id, "name": layer.name, "kind": kind, "size": [layer.size.x, layer.size.y], "scripts": object.sorted { $0.key < $1.key }.flatMap { scripts($0.value, as: $0.key) },
                    "animations": object.compactMap { animation($0.value, of: $0.key) }]) { $1 }
        if let way = layer.way {
            item["knots"] = way.values
            item["scripts"] = (item["scripts"] as? [[String: Any]] ?? []) + way.sources.sorted { $0.key < $1.key }.flatMap { scripts($0.value, as: $0.key) }
            item["animations"] = (item["animations"] as? [[String: Any]] ?? []) + way.sources.compactMap { animation($0.value, of: $0.key) }
        }
        if kind == "particle", case .group = layer.content { item["isMissing"] = true }
        if kind == "sound", !sounds.contains(where: { $0.id == layer.id }) { item["isMissing"] = true }
        if let parent = layer.parent { item["parent"] = parent }
        if let attachment = layer.attachment { item["attachment"] = attachment }
        let own = materials.filter { $0.key.hasPrefix("\(layer.id)/") && !$0.key.hasPrefix("\(layer.id)/effect/") || $0.key == "\(layer.id)" }
        item["materials"] = own.sorted { $0.key < $1.key }.map { key, note in
            note.merging(["name": ((key as NSString).lastPathComponent as NSString).deletingPathExtension, "file": key]) { $1 }
        }
        switch layer.content {
        case .text(_, let text, _): values["text"] = text; item["textMetrics"] = ["live": true]
        case .picture(let pass):
            guard case .texture(let texture)? = pass.textures[0] else { break }
            if let animation = texture.animation { item["sheet"] = Self.sheet(animation) }
            if texture.isVideo { item["video"] = ["duration": texture.film?.duration ?? 0] }
        case .camera(let camera): item["paths"] = camera.paths?.notes ?? []
        default: break
        }
        item["values"] = values
        // A layer's own description, for scripts that copy layers.
        item["source"] = object
        item["config"] = user.quietly { object.mapValues { SceneEngineValue.resolve($0, user: user) ?? NSNull() } }
        return JSONSerialization.isValidJSONObject(item) ? item : nil
    }

    private static func sheet(_ animation: SceneTextureAnimation) -> [String: Any] { ["frames": animation.frames.count, "duration": animation.frames.reduce(0) { $0 + $1.duration }] }

    private func configureScripts(_ objects: [[String: Any]], _ general: [String: Any]) {
        guard isScripted else { return }
        for (name, raw) in general {
            user.follow([raw]) { [weak self] in if let self, let value = plain([name: raw])[name] { rebased.scene[name] = value } }
        }
        var described = objects.compactMap { object in (object["id"] as? Int).flatMap { layersByID[$0] }.flatMap { describe($0, object) } }
        let settings: [String: Any] = ["values": plain(general),
                                       "animations": general.compactMap { animation($0.value, of: $0.key) }, "scripts": general.sorted { $0.key < $1.key }.flatMap { scripts($0.value, as: $0.key) }]
        scriptConfiguration = ["layers": described, "scene": settings]
        let sources = scriptSources
        guard !sources.isEmpty else { scriptConfiguration = nil; return }
        func mentions(_ words: String...) -> Bool { sources.contains { source in words.contains { source.contains($0) } } }
        asksForJoints = mentions("Bone", "Attachment", "setParent", "cursor", "BlendShape"); asksForFilms = mentions("getVideoTexture")
        if !mentions("getInitialLayerConfig", "duplicateLayer") { for index in described.indices { described[index]["config"] = nil } }
        if !mentions("duplicateLayer") { for index in described.indices { described[index]["source"] = nil } }
        var packed: [String: String] = [:], room = SceneTextMetrics.fontLimit
        for layer in layers {
            guard case .text = layer.content, let path = layer.source["font"] as? String, packed[path] == nil, fonts[path] != nil, let data = resources.data(path, limit: room) else { continue }
            room -= data.count
            packed[path] = data.base64EncodedString()
        }
        let configuration: [String: Any] = ["canvasSize": [canvas.x, canvas.y], "isPerspective": isPerspective, "layers": described, "scene": settings, "fonts": packed, "assets": assets(in: sources),
                                            "camera": ["eye": camera.eye.base, "center": camera.center.base, "up": camera.up.base],
                                            "userProperties": user.values, "language": Locale.current.language.languageCode?.identifier ?? "en"]
        guard JSONSerialization.isValidJSONObject(configuration) else { scriptConfiguration = nil; issues.append("The scene's scripts could not be read."); return }
        scriptConfiguration = configuration
    }

    /// The pictures that scripts may add layers of, so that their size is known at once.
    private func assets(in sources: [String]) -> [String: Any] {
        guard needsFiles, let pattern = try? NSRegularExpression(pattern: "[\"'`](models/[^\"'`\\n]{1,240}\\.json)[\"'`]") else { return [:] }
        var found: [String: Any] = [:]
        for source in sources {
            for match in pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).prefix(256) {
                guard let range = Range(match.range(at: 1), in: source) else { continue }
                let path = String(source[range])
                guard found[path] == nil, let model = resources.json(path), let file = model["material"] as? String,
                      let material = (resources.json(file)?["passes"] as? [[String: Any]])?.first else { continue }
                var note: [String: Any] = [:]
                if let width = SceneEngineValue.number(model["width"]), let height = SceneEngineValue.number(model["height"]), width > 0, height > 0 { note["size"] = [width, height] }
                if let name = (material["textures"] as? [Any])?.first as? String, let texture = try? texture(name) {
                    if model["autosize"] as? Bool == true { note["size"] = [texture.animation?.width ?? texture.logicalWidth, texture.animation?.height ?? texture.logicalHeight] }
                    if let animation = texture.animation { note["sheet"] = Self.sheet(animation) }
                }
                found[path] = note
            }
        }
        return found
    }

    /// What the last picture looked like, for scripts that ask for more than they have set themselves.
    func liveValues() -> [String: Any] {
        guard scriptConfiguration != nil else { return [:] }
        var live: [String: Any] = [:], places: [String: Any] = [:]
        if let parallax { live["parallax"] = [parallaxPosition.x, parallaxPosition.y, parallax] }
        if let seen { live["camera"] = seen }
        if asksForJoints || asksForFilms || layers.contains(where: { $0.stride.move != .zero || $0.stride.turn != 0 || $0.follow != nil || $0.bending != nil || $0.flown != nil }) {
            for layer in layers {
                var own: [String: Any] = [:]
                let rig = layer.puppet?.rig ?? layer.modelRig
                if let flown = layer.flown { own["flown"] = [flown.eye.x, flown.eye.y, flown.eye.z] + [flown.angles.x, flown.angles.y, flown.angles.z].map { $0 * 180 / .pi } }
                if asksForJoints, let rig, !rig.placements.isEmpty { 
                    func numbers(_ places: [double4x4]) -> [Double] { places.flatMap { matrix in (0..<4).flatMap { [matrix[$0].x, matrix[$0].y, matrix[$0].z, matrix[$0].w] } } }
                    own["joints"] = numbers(rig.placements)
                    if let still = rig.still { own["still"] = numbers(still) }
                    if !rig.morphs.isEmpty { own["shapes"] = rig.morphs }
                }
                if let bed = bed(of: layer) { own["rail"] = ["path": bed.id] }
                else if let rail = rail(of: layer) { own["rail"] = ["path": rail.layer.id, "place": Self.floats(rail.place).map(Double.init)] as [String: Any] }
                if layer.stride.move != .zero || layer.stride.turn != 0 {
                    own["walk"] = [layer.stride.move.x, layer.stride.move.y, layer.stride.move.z, layer.stride.turn * 180 / .pi, layer.walked.move.x, layer.walked.move.y, layer.walked.move.z, layer.walked.turn * 180 / .pi]
                }
                if asksForFilms, case .picture(let pass) = layer.content, case .texture(let texture)? = pass.textures[0], let film = texture.film { own["video"] = [film.time, film.duration, Double(film.ends)] }
                if !own.isEmpty { places[String(layer.id)] = own }
            }
        }
        live["layers"] = places
        return live
    }


    /// Where the sounds that have a place are heard in this picture.
    func hearings() -> [Int: SceneEngineHearing] {
        var output: [Int: SceneEngineHearing] = [:]
        for layer in layers {
            guard let sound = layer.hearing else { continue }
            let changed = frame.layers[layer.id]
            guard changed?["spatialization"] as? Bool ?? sound.isPlaced else { continue }
            let place = model(layer, movesWithPointer: false).columns.3
            output[layer.id] = SceneEngineHearing(place: SceneEngineHearing.place(SIMD3(place.x, place.y, place.z), in: view, canvas: isPerspective ? nil : canvas),
                                                  falloff: SceneEngineValue.number(changed?["attenuation"]) ?? sound.falloff, nearest: SceneEngineValue.number(changed?["mindistance"]) ?? sound.nearest)
        }
        return output
    }

    // MARK: Drawing

    /// Draws one picture and copies it into `surface`, whose first row is the top.
    func draw(_ next: SceneEngineFrame, into surface: IOSurface) throws {
        guard !closed else { return }
        CGLSetCurrentContext(context)
        defer { CGLSetCurrentContext(nil) }
        render(next)
        let target = try surfaceTarget(surface)
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), readFramebuffer)
        glFramebufferTexture2D(GLenum(GL_READ_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), scene.id, 0)
        glBindFramebuffer(GLenum(GL_DRAW_FRAMEBUFFER), target)
        glColorMask(1, 1, 1, 1)
        glBlitFramebuffer(0, 0, GLint(width), GLint(height), 0, 0, GLint(surface.width), GLint(surface.height),
                          GLbitfield(GL_COLOR_BUFFER_BIT), GLenum(GL_LINEAR))
        glFlush()
        let error = glGetError()
        guard error == GLenum(GL_NO_ERROR) else { throw SceneEngineError.graphics("OpenGL error \(error)") }
    }

    /// Lets go of the copies made for surfaces that are no longer used.
    func forgetSurfaces() {
        guard !closed else { return }
        CGLSetCurrentContext(context)
        defer { CGLSetCurrentContext(nil) }
        for surface in surfaces.values { var (texture, framebuffer) = surface; glDeleteTextures(1, &texture); glDeleteFramebuffers(1, &framebuffer) }
        surfaces = [:]
    }

    private func surfaceTarget(_ surface: IOSurface) throws -> GLuint {
        let reference = unsafeBitCast(surface, to: IOSurfaceRef.self), id = IOSurfaceGetID(reference)
        if let known = surfaces[id] { return known.framebuffer }
        var texture: GLuint = 0, target: GLuint = 0
        glGenTextures(1, &texture)
        glBindTexture(GLenum(GL_TEXTURE_RECTANGLE), texture)
        guard CGLTexImageIOSurface2D(context, GLenum(GL_TEXTURE_RECTANGLE), GLenum(GL_RGBA8), GLsizei(surface.width), GLsizei(surface.height),
                                     GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT_8_8_8_8_REV), reference, 0) == kCGLNoError else {
            throw SceneEngineError.graphics("The picture could not be shared with the screen.")
        }
        glGenFramebuffers(1, &target)
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), target)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_RECTANGLE), texture, 0)
        surfaces[id] = (texture, target)
        return target
    }

    /// A setting of the scene, or what a script has made of it.
    private func setting(_ key: String, _ value: SceneEngineValue) -> [Double] {
        if let changed = frame.scene[key].map(SceneEngineValue.numbers), changed.count == value.base.count { return changed }
        return value.value(at: frame.time, frame.scene, as: key)
    }

    private func isOn(_ key: String, _ known: Bool) -> Bool { frame.scene[key] as? Bool ?? known }

    /// Follows the screen: how many pixels it has and which part of the canvas it shows.
    private func fit(_ screen: (width: Int, height: Int, part: CGRect)) {
        let wide = min(8192, max(2, screen.width)), high = min(8192, max(2, screen.height))
        if isPerspective { canvas = SIMD2(Double(wide), Double(high)) }
        let shown = isPerspective ? CGRect(x: 0, y: 0, width: wide, height: high) : screen.part
        if shown != part {
            part = shown
            flatView = .flat(part)
        }
        guard wide != width || high != height else { return }
        width = wide; height = high
        attached = nil
        for texture in [mirror?.scene, softened, scene, sceneCopy, output].compactMap({ $0 }) + brights + Array(pool.values.joined()) { texture.delete() }
        for solid in [solid, mirror?.solid] {
            if var solid { glDeleteFramebuffers(1, &solid.framebuffer); glDeleteRenderbuffers(1, &solid.color); glDeleteRenderbuffers(1, &solid.depth) }
        }
        pool = [:]; mirror = nil; softened = nil
        scene = buffer(width, height); sceneCopy = buffer(width, height); output = buffer(width, height)
        if solid != nil { solid = try? makeSolid() }
        if let deepBloom { makeBrights(deepBloom.count) }
        if let known = occlusion { known.map.delete(); occlusion?.map = SceneEngineOcclusion(width: width, height: height) }
        if glow != nil { glow?.delete(); glow = try? SceneEngineGlow(width: width, height: height, isDeep: isDeep) }
    }

    /// Each picture is half as large as the one before.
    private func makeBrights(_ count: Int) {
        brights = (1...count).filter { min(width, height) >> $0 > 1 }.map { buffer(width >> $0, height >> $0) }
    }

    private func render(_ next: SceneEngineFrame) {
        frame = next
        if let screen = next.screen { fit(screen) }
        glBindVertexArray(vertexArray)
        leaveSolid(); glDisable(GLenum(GL_SCISSOR_TEST))
        updateArtwork()
        followScripts()
        if asksForFilms {
            for layer in layers {
                guard let wanted = frame.layers[layer.id]?["video"] as? [String: Any], case .picture(let pass) = layer.content, case .texture(let texture)? = pass.textures[0] else { continue }
                texture.film?.obey(wanted)
            }
        }
        for texture in textures.values where texture.isVideo { texture.updateVideo(rate: frame.videoRate) }
        for item in fogSettings {
            let start = setting(item.kind + "start", item.start)[0], end = setting(item.kind + "end", item.end)[0]
            let first = setting(item.kind + "startdensity", item.first)[0], last = setting(item.kind + "enddensity", item.last)[0]
            fog[item.name + "Color"] = setting(item.kind + "color", item.color).map(Float.init)
            fog[item.name + "Params"] = [Float(start), Float(end == start ? 0.001 : end - start), Float(first), Float(last - first)]
        }
        moveRigs()
        let brightness = moveCamera()
        followPointer()
        moveLights()
        darkenCorners()
        drawMirror()
        clearScene()
        // A lamp lights the air over everything that comes before it.
        let last = glowing.isEmpty ? nil : drawingOrder().map(\.layer).lastIndex { if case .light(let light) = $0.content { light.glow != nil } else { false } }
        for (index, item) in drawingOrder().enumerated() {
            stage = item.stage
            draw(item.layer)
            if index == last { drawGlow() }
        }
        stage = nil
        settle()
        soften()
        drawBloom()
        dim(brightness)
        if let pointer = frame.pointer { lastPointer = pointer }
        wasPressed = frame.isPressed
    }

    /// The layers of the scene from the back to the front. One that has parts of both kinds comes twice.
    private func drawingOrder() -> [(layer: Layer, stage: Stage?)] {
        let own = layers.filter { $0.host == nil }
        func number(_ layer: Layer) -> Int { SceneEngineValue.number(frame.layers[layer.id]?["sortorder"]).map { Int($0) } ?? layer.sortOrder }
        func sorted(_ list: [Layer], _ isBefore: (Layer, Layer) -> Bool?) -> [Layer] {
            list.enumerated().sorted { isBefore($0.element, $1.element) ?? ($0.offset < $1.offset) }.map(\.element)
        }
        guard isPerspective, isOn("transparentsorting", sorting.byDepth) else {
            guard isOn("customsortorder", sorting.byNumber) else { return own.map { ($0, nil) } }
            return sorted(own) { number($0) == number($1) ? nil : number($0) < number($1) }.map { ($0, nil) }
        }
        func parts(_ layer: Layer) -> (solid: Bool, clear: Bool) {
            func isClear(_ pass: Pass) -> Bool { SceneEngineRules.blending[pass.blending] != nil }
            switch layer.content {
            case .picture(let pass): return isClear(pass) ? (false, true) : (true, false)
            case .compose: return layer.isOpen ? (false, true) : (true, false)
            case .text, .light: return (false, true)
            case .model(let model):
                let clear = model.parts.map { isClear($0.looks[min(max(0, model.look), $0.looks.count - 1)]) }
                return (clear.contains(false), clear.contains(true))
            default: return (true, false)
            }
        }
        let away = -view.forward, clear = own.filter { parts($0).clear }
        func distance(_ layer: Layer) -> Double { dot(vector(layer.origin, frame.layers[layer.id] ?? [:], "origin"), away) }
        return own.filter { parts($0).solid }.map { ($0, .solid) } + sorted(clear) { a, b in
            if a.isScreen != b.isScreen { return b.isScreen }
            if number(a) != number(b) { return number(a) < number(b) }
            return distance(a) == distance(b) ? nil : distance(a) > distance(b)
        }.map { ($0, .clear) }
    }

    /// Draws what stands inside a layer into its picture.
    private func drawGuests(of layer: Layer, into picture: SceneEngineTexture, _ model: double4x4, _ size: SIMD2<Double>, _ center: SIMD2<Double>) {
        let real = (scene: scene, solid: solid, view: view, flat: flatView, close: closeView, inside: inside, stage: stage)
        scene = picture; solid = nil; inside = (layer, layer.isOpen); stage = nil; attached = nil
        if !layer.isScreen {
            let look = double4x4(diagonal: SIMD4(2 / size.x, 2 / size.y, -1.0 / 1000, 1)) * Self.translation(SIMD3(-center, 0)) * model.inverse
            view.matrix = look; flatView.matrix = look; closeView.matrix = look
        }
        func draw(under above: Layer, _ depth: Int) {
            for guest in layers where guest.host === layer && parent(of: guest) === above && depth < 64 {
                self.draw(guest)
                // One that has a picture itself has drawn its own.
                if case .compose = guest.content { continue }
                draw(under: guest, depth + 1)
            }
        }
        draw(under: layer, 0)
        scene = real.scene; solid = real.solid; view = real.view; flatView = real.flat; closeView = real.close; inside = real.inside; stage = real.stage
        attached = nil
        leaveSolid(); glColorMask(1, 1, 1, 1)
    }

    private func clearScene() {
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        attached = nil
        attach(scene)
        glColorMask(1, 1, 1, 1)
        let color = setting("clearcolor", clear)
        glClearColor(Float(color[0]), Float(color[1]), Float(color[2]), 1)
        glDepthMask(1)
        // Without it, each picture is drawn over the one before.
        let wiped = isMirroring || isOn("clearenabled", clears) ? GL_COLOR_BUFFER_BIT : 0
        glClear(GLbitfield(wiped | (solid == nil ? 0 : GL_DEPTH_BUFFER_BIT)))
    }

    private func drawGlow() {
        guard let glow, let add = glowPasses["add"] else { return }
        glow.readDepth(from: solid?.framebuffer)
        attach(glow.light)
        glColorMask(1, 1, 1, 1); glClearColor(0, 0, 0, 0); glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
        // The shaders count depth from zero to one.
        var halved = matrix_identity_double4x4
        halved.columns.2.z = 0.5; halved.columns.3.z = 0.5
        var context = Context()
        context.view = view
        context.view.matrix = halved * view.matrix
        context.model = context.view.matrix.inverse
        context.targets = ["_rt_volumetricsBack": glow.back, "_rt_volumetricsSingle": glow.scene]
        for lamp in glowing {
            guard let light = lamp.glow else { continue }
            // A very wide cone is no longer a useful shape.
            let isCone = lamp.kind == .spot && lamp.outer > 0.17, mesh = isCone ? glow.cone : glow.ball
            let place = SceneEngineGlow.place(lamp, isCone: isCone)
            let isAround = isPerspective && SceneEngineGlow.surrounds(view.eye, lamp, isCone: isCone, near: max(1e-4, setting("nearz", camera.near)[0]))
            guard let pass = glowPasses["\(lamp.kind)\(isAround)\(lamp.shadow != nil)"] else { continue }
            glow.drawBack(mesh, place: view.matrix * place)
            glBindVertexArray(vertexArray)
            attach(glow.light)
            context.shape = place
            // Newer engine files count the light twice as strong.
            context.renderVar1 = [Float(max(1e-6, lamp.radius)), Float(lamp.inner), Float(lamp.outer), Float(light.strength * (glowPasses["softentrue"] == nil ? 0.5 : 1))]
            context.renderVar2 = Self.floats(lamp.origin) + [Float(light.density)]
            context.renderVar3 = Self.floats(lamp.direction) + [0]
            if let shadow = lamp.shadow, let tile = shadow.tiles.first {
                context.renderVar0 = [tile.x, tile.y, tile.z, tile.w].map(Float.init)
                if lamp.kind == .point { context.renderVar3 = [shadow.projection.x, shadow.projection.y, shadow.projection.z, shadow.projection.w].map(Float.init) }
                // Lamps that shine to all sides only tell how wide each side was drawn.
                context.lampView = shadow.matrices.first ?? double4x4(diagonal: SIMD4(0.98, 0.98, 1, 1))
            }
            context.renderVar4 = Self.floats(lamp.tint) + [Float(light.exponent)]
            context.mesh = isAround ? nil : mesh
            if isAround { quad() } else { glEnable(GLenum(GL_CULL_FACE)); glFrontFace(GLenum(GL_CW)) }
            blend("additive")
            draw(pass, context, onScene: false)
            glDisable(GLenum(GL_CULL_FACE))
        }
        blend("disabled")
        var step = Context(), light = (now: glow.light, next: glow.spare)
        step.targets["_rt_volumetricsBack"] = glow.scene
        for name in ["softenfalse", "softentrue"] {
            guard let pass = glowPasses[name] else { continue }
            step.input = light.now
            attach(light.next); quad()
            draw(pass, step, onScene: false)
            light = (light.next, light.now)
        }
        step.input = light.now
        attach(scene); quad()
        draw(add, step, onScene: true)
        leaveSolid()
    }

    /// Finds the corners that little of the light around reaches, for the models drawn after this.
    private func darkenCorners() {
        guard let occlusion else { return }
        do {
            try occlusion.map.draw(solids(castingOnly: false), view: view)
            glBindVertexArray(vertexArray)
            var step = Context()
            step.view = view; step.input = occlusion.map.depth; step.targets = ["_rt_ssaoNormals": occlusion.map.normals]
            // How wide and high the camera sees, and whether it looks past the middle.
            let across = SIMD3(view.matrix.columns.0.x, view.matrix.columns.1.x, view.matrix.columns.2.x), along = SIMD3(view.matrix.columns.0.y, view.matrix.columns.1.y, view.matrix.columns.2.y)
            step.renderVar0 = [dot(across, view.right), dot(along, view.up), dot(across, view.forward), dot(along, view.forward)].map(Float.init)
            step.renderVar1 = occlusion.map.shape
            attach(occlusion.map.rough); quad()
            draw(occlusion.find, step, onScene: false)
            step.input = occlusion.map.rough
            attach(occlusion.map.result); quad()
            draw(occlusion.smooth, step, onScene: false)
        } catch {
            NSLog("Scene occlusion: \(error.localizedDescription)")
            occlusion.map.delete(); self.occlusion = nil
            glBindVertexArray(vertexArray)
        }
    }

    private func drawMirror() {
        guard quality.reflections, usedBuffers.contains("_rt_Reflection") else { return }
        if mirror == nil {
            let texture = buffer(width, height)
            mirror = (texture, try? makeSolid())
        }
        let real = view
        func exchange() { swap(&scene, &mirror!.scene); swap(&solid, &mirror!.solid) }
        exchange(); view = view.mirrored; isMirroring = true
        clearScene()
        for layer in layers where layer.isReflected && layer.host == nil { draw(layer) }
        settle()
        exchange(); view = real; isMirroring = false
    }

    /// How many ever smaller copies of the picture there are.
    static func levels(_ width: Int, _ height: Int) -> Int {
        func steps(_ side: Int) -> Int { max(0, Int(log2(Double(max(1, side))).rounded(.up)) - 1) }
        return max(1, min(steps(width), steps(height)) - 2)
    }

    private func soften() {
        guard usedBuffers.contains("_rt_MipMappedFrameBuffer") else { return }
        if softened == nil {
            softened = buffer(width, height)
        }
        copy(scene, to: softened!)
        glBindTexture(GLenum(GL_TEXTURE_2D), softened!.id)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAX_LEVEL), GLint(Self.levels(width, height) - 1))
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR_MIPMAP_LINEAR)
        glGenerateMipmap(GLenum(GL_TEXTURE_2D))
    }

    private func attach(_ texture: SceneEngineTexture) {
        if texture === scene, let solid {
            glBindFramebuffer(GLenum(GL_FRAMEBUFFER), solid.framebuffer)
            self.solid?.isNewer = true
            glViewport(0, 0, GLsizei(width), GLsizei(height))
            return
        }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        // Naming the same target again would end what the graphics card is drawing in one go.
        if attached !== texture {
            glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), texture.id, 0)
            attached = texture
        }
        glViewport(0, 0, GLsizei(texture.width), GLsizei(texture.height))
    }

    /// Brings the plain picture of the scene up to date with what was drawn with depth.
    private func settle() {
        guard let solid, solid.isNewer else { return }
        self.solid?.isNewer = false
        var drawing: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &drawing)
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), solid.framebuffer)
        glBindFramebuffer(GLenum(GL_DRAW_FRAMEBUFFER), readFramebuffer)
        glFramebufferTexture2D(GLenum(GL_DRAW_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), scene.id, 0)
        glColorMask(1, 1, 1, 1)
        glBlitFramebuffer(0, 0, GLint(width), GLint(height), 0, 0, GLint(width), GLint(height), GLbitfield(GL_COLOR_BUFFER_BIT), GLenum(GL_NEAREST))
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(drawing))
    }

    // MARK: World

    private func moveRigs() {
        for layer in layers {
            let rig: SceneEngineRig? = if case .model(let model) = layer.content { model.rig } else { layer.puppet?.rig }
            guard let rig, layer.isReferenced || isVisible(layer) else { continue }
            rig.step(frame.delta, time: frame.time, objects: frame.objects, added: frame.layers[layer.id]?["tracks"] as? [[String: Any]] ?? [], bends: frame.layers[layer.id]?["bones"] as? [[Any]] ?? [],
                     shapes: frame.layers[layer.id]?["shapes"] as? [[Any]] ?? [],
                     in: { self.model(layer, movesWithPointer: false) })
            guard layer.modelRig != nil, rig.walk.move != .zero || rig.walk.turn != 0 || layer.stride.move != .zero || layer.stride.turn != 0 else { continue }
            let place = model(layer, movesWithPointer: false), way = place * SIMD4(rig.walk.move, 0)
            layer.stride = (SIMD3(way.x, way.y, way.z), rig.walk.turn)
            guard frame.layers[layer.id]?["rootmotion"] as? Bool ?? layer.walks else { continue }
            let start = SceneEngineValue.numbers(frame.layers[layer.id]?["origin"]) + SceneEngineValue.numbers(frame.layers[layer.id]?["angles"])
            // Put somewhere by a script, it goes on from there.
            if start != layer.start { layer.start = start; layer.walked = (.zero, 0) }
            layer.walked.move += layer.stride.move
            layer.walked.turn = fmod(layer.walked.turn + layer.stride.turn, 2 * .pi)
        }
    }

    private func moveLights() {
        guard !lighting.counts.isEmpty else { return }
        var shining = layers.compactMap { layer -> SceneEngineLighting.Shining? in
            guard case .light(let light) = layer.content, isVisible(layer) else { return nil }
            let changed = frame.layers[layer.id] ?? [:], place = model(layer)
            func number(_ key: String, _ value: SceneEngineValue) -> Double { SceneEngineValue.number(changed[key]) ?? value.value(at: frame.time, changed, as: key)[0] }
            func point(_ x: Double) -> SIMD3<Double> { let moved = place * SIMD4(x, 0, 0, 1); return SIMD3(moved.x, moved.y, moved.z) }
            var shining = SceneEngineLighting.Shining(kind: light.kind)
            let strength = number("intensity", light.intensity)
            shining.tint = vector(light.color, changed, "color"); shining.color = shining.tint * strength
            if let glow = light.glow { shining.glow = (strength, number("density", glow.density), number("volumetricsexponent", glow.exponent)) }
            shining.penumbra = max(0, number("penumbra", light.penumbra)) / (light.kind == .point ? 1.5 : 3)
            shining.castsShadow = light.castsShadow && strength > 0; shining.cascades = light.cascades
            shining.radius = number("radius", light.radius); shining.exponent = number("exponent", light.exponent)
            shining.inner = cos(number("innercone", light.inner) * .pi / 180); shining.outer = cos(number("outercone", light.outer) * .pi / 180)
            shining.origin = point(0); shining.end = point(light.length)
            let direction = point(1) - point(0)
            shining.direction = length(direction) > 1e-12 ? normalize(direction) : SIMD3(1, 0, 0)
            return shining
        }
        if let shadows {
            shadows.begin()
            for index in shining.indices where shining[index].castsShadow && shining[index].radius > 0 { shining[index].shadow = shadows.add(shining[index], view: view) }
            if shining.contains(where: { $0.shadow != nil }) {
                do { try shadows.draw(solids(castingOnly: true)) } catch {
                    for index in shining.indices { shining[index].shadow = nil }
                }
                glBindVertexArray(vertexArray)
            }
        }
        lighting.update(shining)
        glowing = glow == nil ? [] : shining.filter { lamp in lamp.radius > 0 && (lamp.glow.map { $0.strength * $0.density > 0 } ?? false) }
    }

    /// Everything that cannot be looked through.
    private func solids(castingOnly: Bool) -> [SceneEngineShadows.Caster] {
        layers.flatMap { layer -> [SceneEngineShadows.Caster] in
            if castingOnly, layer.castsShadow, let puppet = layer.puppet, puppet.masks.isEmpty, puppet.channels == nil, !layer.isScreen, puppet.isModern, isVisible(layer) {
                var picture: GLuint?
                if case .texture(let texture)? = puppet.bent.textures[0] { picture = texture.id }
                return [SceneEngineShadows.Caster(mesh: puppet.mesh, place: self.model(layer), bones: puppet.mesh.isBent ? puppet.rig.bones : nil, picture: picture, hidesBack: false)]
            }
            guard layer.castsShadow || !castingOnly, case .model(let model) = layer.content, isVisible(layer) else { return [] }
            let place = self.model(layer)
            return model.parts.compactMap { part in
                let look = part.looks[min(max(0, model.look), part.looks.count - 1)]
                guard look.writesDepth, SceneEngineRules.blending[look.blending] == nil else { return nil }
                var picture: GLuint?
                if look.blending == "alphatocoverage", case .texture(let texture)? = look.textures[0] { picture = texture.id }
                return SceneEngineShadows.Caster(mesh: part.mesh, place: place, bones: part.mesh.isBent ? model.rig.bones : nil, picture: picture, hidesBack: look.hidesBack)
            }
        }
    }

    /// The camera a script has chosen, or the first one that is there.
    private func chosenCamera() -> Layer? {
        if let id = frame.scene["activecamera"] as? Int, let layer = layersByID[id], case .camera = layer.content { return layer }
        return layers.last { if case .camera = $0.content { isVisible($0) } else { false } }
    }

    /// Carries the cameras along their paths; scripts, where there are any, say how far they are.
    private func flyCameras() {
        let active = chosenCamera()
        for layer in layers {
            guard case .camera(let lens) = layer.content, let paths = lens.paths, isVisible(layer) else { continue }
            let changed = frame.layers[layer.id] ?? [:], now: (path: Int, time: Double)?
            if isScripted {
                let led = (changed["path"] as? [Any])?.compactMap(SceneEngineValue.number) ?? []
                now = led.count == 2 && led[0] >= 0 ? (Int(led[0]), led[1]) : nil
            } else {
                let step = paths.step(frame.delta, at: frame.time, isActive: layer === active)
                now = step.flown
                if step.isGone { layer.visible = false }
            }
            let said = ["origin", "angles"].map { SceneEngineValue.numbers(changed[$0]) }
            if layer.saidPlace != said {
                if layer.saidPlace[0] != said[0], said[0].count == 3 { layer.flown?.eye = SIMD3(said[0][0], said[0][1], said[0][2]) }
                if layer.saidPlace[1] != said[1], said[1].count == 3 { layer.flown?.angles = SIMD3(said[1][0], said[1][1], said[1][2]) * .pi / 180 }
                layer.saidPlace = said
            }
            guard let now else { continue }
            let (pose, fieldOfView) = paths.pose(path: now.path, at: now.time, from: model(layer, movesWithPointer: false))
            layer.flown = (pose.eye, pose.angles, pose.zoom, fieldOfView)
        }
    }

    /// How far a restless hand has moved the camera.
    private func shaking() -> SIMD3<Double>? {
        guard let shake, isOn("camerashake", shake.isOn) else { return nil }
        let speed = setting("camerashakespeed", shake.speed)[0], rough = pow(setting("camerashakeroughness", shake.roughness)[0], 3), time = frame.time * speed * speed
        var way = SIMD3(cos(time), sin(time * 1.333), isPerspective ? sin(time) : 0)
        let far = length(way)
        if rough > 0.001, rough != 1, far > 0 { way *= pow(far, rough) / far }
        return way * setting("camerashakeamplitude", shake.amplitude)[0] * 0.1
    }

    /// Where the middle for things near and far lies: half way to the pointer, and wherever the camera went.
    private func followPointer() {
        guard let given = parallaxSettings else { return }
        parallax = isOn("cameraparallax", given.isOn) ? setting("cameraparallaxamount", given.amount)[0] : nil
        let pointer = simd_clamp(frame.pointer ?? SIMD2(0.5, 0.5), .zero, .one) - 0.5
        let influence: Double = setting("cameraparallaxmouseinfluence", given.influence)[0]
        let shift: SIMD2<Double> = isPerspective ? .zero : SIMD2(cameraShift.x, -cameraShift.y) / canvas
        let target = pointer * influence + shift
        let delay = setting("cameraparallaxdelay", given.delay)[0]
        let part: Double = delay > 0 ? min(1, max(0, (1 - delay / 3) * 10 * frame.delta)) : 1
        parallaxPosition += (target - parallaxPosition) * part
    }

    /// Points the camera and says how bright the picture is while one flight changes to the next.
    private func moveCamera() -> Double {
        flyCameras()
        var pose = SceneEnginePose(eye: vector(camera.eye), center: vector(camera.center), up: vector(camera.up)), fieldOfView = setting("fov", camera.lens.fieldOfView)[0], brightness = 1.0
        if let layer = chosenCamera(), case .camera(let lens) = layer.content {
            let place = model(layer, movesWithPointer: false), values = frame.layers[layer.id] ?? [:]
            func part(_ column: SIMD4<Double>) -> SIMD3<Double> { SIMD3(column.x, column.y, column.z) }
            func number(_ value: SceneEngineValue, _ key: String) -> Double { SceneEngineValue.number(values[key]) ?? value.value(at: frame.time, values, as: key)[0] }
            pose.eye = part(place.columns.3); pose.center = pose.eye - part(place.columns.2); pose.up = part(place.columns.1)
            pose.zoom = layer.flown?.zoom ?? number(lens.zoom, "zoom"); fieldOfView = layer.flown?.fieldOfView ?? number(lens.fieldOfView, "fov")
        } else if let step = flights?.step(frame.delta) { pose = step }
        if darkening != nil, let flights { brightness = flights.brightness }
        if let changed = frame.camera {
            func read(_ key: String, _ value: inout SIMD3<Double>) {
                let numbers = SceneEngineValue.numbers(changed[key])
                if numbers.count == 3 { value = SIMD3(numbers[0], numbers[1], numbers[2]) }
            }
            read("eye", &pose.eye); read("center", &pose.center); read("up", &pose.up)
            pose.zoom *= SceneEngineValue.number(changed["zoom"]) ?? 1
        }
        if let trembling = shaking() { let way = isPerspective ? trembling : trembling * canvas.y * 0.1; pose.eye += way; pose.center += way }
        func three(_ value: SIMD3<Double>) -> [Double] { [value.x, value.y, value.z] }
        let told: [String: Any] = ["eye": three(pose.eye), "center": three(pose.center), "up": three(pose.up)]
        guard isPerspective else {
            // The camera of a flat scene moves over the picture and comes closer to it.
            let zoom = max(0.001, setting("zoom", camera.lens.zoom)[0] * pose.zoom), close = setting("perspectiveoverridefov", closeAngle)[0]
            cameraShift = SIMD2(pose.eye.x, pose.eye.y)
            view = .flat(part, about: canvas / 2, zoom: zoom).moved(pose)
            view.eye = SIMD3(canvas / 2 + cameraShift, 2000)
            // How far away the layers with depth are seen from is up to the lens alone.
            var level = pose
            level.center.z -= pose.eye.z; level.eye.z = 0
            closeView = .overlooking(part, fieldOfView: close, zoom: zoom).moved(level)
            if isScripted { seen = told.merging(["zoom": 1, "flat": [pose.eye.x, pose.eye.y, view.right.x, view.right.y, view.up.x, view.up.y, zoom]]) { $1 } }
            return brightness
        }
        view = .camera(eye: pose.eye, center: pose.center, up: pose.up, fieldOfView: fieldOfView, aspect: Double(width) / Double(height), near: setting("nearz", camera.near)[0], far: setting("farz", camera.far)[0])
        if isScripted { seen = told.merging(["fov": fieldOfView, "zoom": 1]) { $1 } }
        return brightness
    }

    private func dim(_ brightness: Double) {
        guard brightness < 1 else { return }
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), framebuffer)
        glFramebufferTexture2D(GLenum(GL_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), scene.id, 0)
        attached = scene
        glViewport(0, 0, GLsizei(width), GLsizei(height))
        glEnable(GLenum(GL_BLEND)); glBlendColor(0, 0, 0, Float(max(0, brightness)))
        glBlendEquation(GLenum(GL_FUNC_ADD))
        glBlendFunc(GLenum(GL_ZERO), GLenum(GL_CONSTANT_ALPHA))
        // Any program covers the picture; nothing of its colour is kept.
        if let darkening { quad(); draw(darkening, Context(), onScene: false) }
        glDisable(GLenum(GL_BLEND))
    }

    private func updateArtwork() {
        guard artwork.revision != frame.artworkRevision else { return }
        artwork.current?.delete(); artwork.previous?.delete()
        artwork = (frame.artworkRevision, frame.artwork.flatMap { try? .image($0) }, frame.previousArtwork.flatMap { try? .image($0) })
    }

    private func vector(_ value: SceneEngineValue, _ values: [String: Any] = [:], _ property: String = "", scale: Double = 1) -> SIMD3<Double> {
        let numbers = value.value(at: frame.time, values, as: property)
        if let changed = values[property] as? [Any] {
            let numbers = changed.compactMap(SceneEngineValue.number)
            if numbers.count == 3, numbers.allSatisfy({ abs($0) < 1e7 }) { return SIMD3(numbers[0], numbers[1], numbers[2]) * scale }
        }
        return SIMD3(numbers[0], numbers[1], numbers[2])
    }

    /// What a layer follows, which scripts can change.
    private func parent(of layer: Layer) -> Layer? {
        if let changed = frame.layers[layer.id]?["parent"] { return (changed as? Int).flatMap { layersByID[$0] } }
        return layer.parent.flatMap { layersByID[$0] }
    }

    /// The path of a layer as it is now.
    private func path(of layer: Layer) -> ScenePath? { layer.way?.path(at: frame.time, frame.layers[layer.id] ?? [:]) }

    /// The path a layer stands on instead of beside its parent, with the place there.
    private func rail(of layer: Layer) -> (layer: Layer, place: double4x4)? {
        guard let follow = layer.follow else { return nil }
        let changed = frame.layers[layer.id] ?? [:]
        guard changed["pathfollow"] as? Bool ?? follow.isOn, let source = follow.source.map({ layersByID[$0] }) ?? parent(of: layer), let path = path(of: source) else { return nil }
        var above: Layer? = source, steps = 0
        while let next = above, steps < 64 { if next === layer { return nil }; above = parent(of: next); steps += 1 }
        let progress = SceneEngineValue.number(changed["pathprogress"]) ?? follow.progress.value(at: frame.time, changed, as: "pathprogress")[0], there = path.at(progress)
        let turn = changed["pathalign"] as? Bool ?? follow.isAligned ? double4x4(simd_quatd(angle: atan2(there.way.y, there.way.x), axis: SIMD3(0, 0, 1))) : matrix_identity_double4x4
        return (source, Self.translation(there.position) * turn)
    }

    /// The path a picture is bent along; the layer stands where that path is.
    private func bed(of layer: Layer) -> Layer? {
        guard let bending = layer.bending, frame.layers[layer.id]?["pathdeform"] as? Bool ?? bending.isOn, let source = bending.source.flatMap({ layersByID[$0] }), source.way != nil, source !== layer else { return nil }
        return source
    }

    private func isVisible(_ layer: Layer, depth: Int = 0) -> Bool {
        guard frame.layers[layer.id]?["visible"] as? Bool ?? layer.visible else { return false }
        guard depth < 32, let parent = parent(of: layer) else { return true }
        return isVisible(parent, depth: depth + 1)
    }

    /// How far a layer that has some depth moves away from the middle of the picture, and with the pointer.
    private func parallaxShift(_ layer: Layer) -> SIMD3<Double> {
        if let parent = bed(of: layer) ?? rail(of: layer)?.layer ?? parent(of: layer), parent !== layer { return parallaxShift(parent) }
        guard let parallax, !isPerspective else { return .zero }
        let numbers = (frame.layers[layer.id]?["parallaxDepth"] as? [Any])?.compactMap(SceneEngineValue.number) ?? []
        let depth = numbers.count >= 2 ? SIMD2(numbers[0], numbers[1]) : layer.depth
        let origin = vector(layer.origin, frame.layers[layer.id] ?? [:], "origin"), away = SIMD2(origin.x, origin.y) - canvas / 2
        return SIMD3((away.x - parallaxPosition.x * canvas.x) * depth.x, (away.y + parallaxPosition.y * canvas.y) * depth.y, 0) * parallax
    }

    private func model(_ layer: Layer, depth: Int = 0, movesWithPointer: Bool = true) -> double4x4 {
        let changed = frame.layers[layer.id] ?? [:]
        var origin = vector(layer.origin, changed, "origin")
        let scale = vector(layer.scale, changed, "scale")
        var angles = vector(layer.angles, changed, "angles", scale: .pi / 180)
        if let flown = layer.flown { origin = flown.eye; angles = flown.angles }
        origin += layer.walked.move; angles.y += layer.walked.turn
        let bed = depth < 32 ? bed(of: layer) : nil, rail = bed == nil && depth < 32 ? rail(of: layer) : nil
        let parent = depth < 32 ? bed ?? rail?.layer ?? parent(of: layer) : nil
        if parent == nil, movesWithPointer { origin += parallaxShift(layer) }
        func rotation(_ angle: Double, _ axis: SIMD3<Double>) -> double4x4 { angle == 0 ? matrix_identity_double4x4 : double4x4(simd_quatd(angle: angle, axis: axis)) }
        let matrix = Self.translation(origin) * rotation(angles.z, SIMD3(0, 0, 1)) * rotation(angles.y, SIMD3(0, 1, 0)) * rotation(angles.x, SIMD3(1, 0, 0))
            * double4x4(diagonal: SIMD4(scale, 1))
        guard let parent else { return matrix }
        let place = model(parent, depth: depth + 1, movesWithPointer: movesWithPointer)
        if bed != nil { return place * matrix }
        if let rail { return place * rail.place * matrix }
        let attachment = (changed["attachment"] as? String).map { $0 == "none" ? nil : $0 } ?? layer.attachment
        if let name = attachment, let rig = parent.puppet?.rig ?? parent.modelRig, let held = rig.model.attachment(named: name, rig.placements) {
            return place * held * matrix
        }
        return place * matrix
    }

    private static func translation(_ offset: SIMD3<Double>) -> double4x4 {
        var matrix = matrix_identity_double4x4
        matrix.columns.3 = SIMD4(offset, 1)
        return matrix
    }

    private func draw(_ layer: Layer) {
        let shown = isVisible(layer)
        guard shown || layer.isReferenced else { return }
        let changed = frame.layers[layer.id] ?? [:]
        var model = model(layer)
        if case .text = layer.content, let side = (changed["anchor"] ?? layer.source["anchor"]) as? String, side != "none" { model = Self.translation(hold(side)) * model }
        if isMirroring, layer.isScreen || !shown { return }
        var context = Context()
        context.texel = screenTexel
        context.view = layer.isScreen ? flatView : !isPerspective && (changed["perspective"] as? Bool ?? layer.isClose) ? closeView : view
        context.model = model
        context.mvp = layer.isScreen ? matrix_identity_double4x4 : context.view.matrix * model
        context.color = vector(layer.color, changed, "color")
        context.alpha = min(1, max(0, SceneEngineValue.number(changed["alpha"]) ?? layer.alpha.value(at: frame.time, changed, as: "alpha")[0]))
        // Only a deep picture has room for a layer that is brighter or darker than its colours.
        if isDeep { context.brightness = SceneEngineValue.number(changed["brightness"]) ?? layer.brightness.value(at: frame.time, changed, as: "brightness")[0] }
        context.sheetTime = SceneEngineValue.number(changed["time:sheet"])
        let active = layer.effects.filter { frame.objects[$0.key]?["visible"] as? Bool ?? $0.visible }
        // One that covers the screen reaches from -1 to 1 on both sides, which some shaders rely on.
        var size = layer.isScreen ? SIMD2(2, 2) : layer.size, center = layer.isScreen ? .zero : layer.anchor
        var pass: Pass, isCompose = false
        let bed = bed(of: layer), path = bed.flatMap(path(of:))
        let bend = bed == nil ? nil : layer.bending.map { bending in SceneEngineBend { key in changed[key] ?? bending.values[key]?.value(at: frame.time, changed, as: key) } }
        var ribbon: [SceneEngineBend.Corner]?, letters: (style: SceneEngineText, drawing: SceneEngineText.Drawing)?
        if let bed, let path, let bend, !bend.isByLetter { ribbon = bend.ribbon(path, size, viewer: isPerspective ? (view.eye, self.model(bed)) : nil) }
        switch layer.content {
        case .group, .light, .camera: return
        case .shape:
            guard shown, !isMirroring, context.alpha > 0 else { return }
            // Of several effects only the last one paints it.
            guard let effect = layer.effects.last, active.contains(where: { $0.key == effect.key }) else { return }
            let first = layer.effects.first?.passes.first(where: \.isDrawn)
            let places: [Float]? = first.flatMap { corners(of: $0, size) }
            let main = effect.passes.lastIndex(where: \.isDrawn)
            for (index, var pass) in effect.passes.enumerated() where pass.target == nil && pass.isDrawn {
                if index == main { pass.blending = "additive" }
                attach(scene)
                if let places { quad(places) } else { quad(center: center, size: size) }
                draw(pass, context, onScene: true)
            }
            leaveSolid()
            return
        case .model(let model):
            guard shown, !isMirroring || !model.parts.contains(where: { $0.looks.contains(where: \.readsMirror) }) else { return }
            attach(scene)
            context.rig = model.rig
            for part in model.parts {
                let look = part.looks[min(max(0, SceneEngineValue.number(changed["skin"]).map { Int($0) } ?? model.look), part.looks.count - 1)]
                if let stage, (stage == .clear) != (SceneEngineRules.blending[look.blending] != nil) { continue }
                context.mesh = part.mesh
                draw(look, context, onScene: true)
            }
            leaveSolid()
            return
        case .particles(let system, let parts):
            if shown { draw(system, parts, context, id: layer.id) }
            return
        case .compose(let value):
            // Without an effect it would only repeat what is already on the scene.
            guard !active.isEmpty || layer.isReferenced || layer.hasGuests else { return }
            guard !isMirroring else { return }
            pass = value; isCompose = true
        case .picture(let value):
            guard !isMirroring || !value.readsMirror else { return }
            pass = value
            if let alignment = changed["alignment"] as? String { center = Self.anchor(alignment, size: size) }
        case .text(let style, let initial, let value):
            let text = changed["text"] as? String ?? initial
            var style = style
            let own = changed.filter { SceneEngineText.keys.contains($0.key) }
            if !own.isEmpty {
                let key = own.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "|")
                if layer.style?.key != key { layer.style = (key, SceneEngineText(values: layer.source.merging(own) { $1 }, isDeep: isDeep, shapes: letterShapes, packed: font)); layer.text?.key = "" }
                style = layer.style!.look
            }
            let along = bend.flatMap { bend in path.flatMap { bend.isByLetter ? SceneEngineLetterPath(path: $0, bend: bend, version: bed?.way?.version ?? 0) : nil } }
            let key = text + (along.map { "|\($0.version)|\($0.bend.progress)|\($0.bend.fit)|\($0.bend.turns)|\($0.bend.alignsStart)|\($0.bend.alignsEnd)" } ?? "")
            if layer.text?.key != key || layer.text == nil { layer.text = (key, along.map { style.draw(text, along: $0) } ?? style.draw(text)) }
            guard let drawn = layer.text?.drawing, !drawn.isEmpty || style.background != nil && !text.isEmpty else { return }
            center = drawn.middle
            size = drawn.size
            letters = (style, drawn)
            if let bed, let path, let bend, !bend.isByLetter { ribbon = bend.ribbon(path, size, viewer: isPerspective ? (view.eye, self.model(bed)) : nil) }
            pass = value
        }
        guard context.alpha > 0 || layer.isReferenced || !active.isEmpty else { return }
        if let ribbon, ribbon.isEmpty, !layer.isReferenced { return }
        var painted: SceneEngineTexture?, bent = layer.puppet
        defer { if let painted { recycle(painted) } }
        if var puppet = layer.puppet, puppet.channels != nil, !isMirroring, let picture = paint(puppet, layer, context) {
            painted = picture
            func own(_ pass: Pass) -> Pass { var pass = pass; pass.textures[0] = .texture(picture); return pass }
            puppet = Puppet(rig: puppet.rig, mesh: puppet.mesh, bent: own(puppet.bent), flat: own(puppet.flat), isLit: puppet.isLit, masks: puppet.masks, bentInside: puppet.bentInside.map(own), finishedInside: puppet.finishedInside, channels: puppet.channels)
            bent = puppet
        }
        let half = SIMD3(size.x / 2, size.y / 2, 1)
        context.effect = context.mvp * Self.translation(SIMD3(center, 0)) * double4x4(diagonal: SIMD4(half, 1))
        if active.isEmpty, !isCompose, !layer.isReferenced, layer.blendMode == 0 || letters != nil && layer.blendMode == 31, ribbon == nil {
            attach(scene)
            if let letters {
                if let background = letters.style.background, var ground = layer.letters[.ground] {
                    var under = context
                    if layer.blendMode == 31 { ground.blending = "additive" }
                    under.color = background
                    quad(center: center, size: size)
                    draw(ground, under, onScene: true)
                }
                draw(letters.style, letters.drawing, of: layer, context, onScene: true)
            } else if let puppet = bent {
                draw(puppet, puppet.bent, inside: puppet.bentInside, context)
            } else {
                quad(center: center, size: size)
                draw(pass, context, onScene: true)
            }
            leaveSolid()
            return
        }

        // A picture that comes from a buffer is read a little inside its sides.
        var inside = SIMD2<Double>.zero
        func finish(_ picture: SceneEngineTexture) {
            guard shown, let composite = ribbon == nil ? layer.composite : layer.bending?.finished else { return }
            var last = context
            last.input = picture
            last.color = SIMD3(1, 1, 1); last.alpha = 1; last.brightness = 1
            attach(scene)
            if let ribbon, let path, let bend {
                guard !ribbon.isEmpty else { return }
                let reveal = bend.reveal(path.length)
                last.reveal = [Float(reveal.x), Float(reveal.y)]; last.corners = ribbon.count
                strip(ribbon)
                draw(composite, last, onScene: true)
            } else if let puppet = bent { draw(puppet, composite, inside: puppet.finishedInside, last) } else {
                quad(center: center, size: size, inside: inside)
                draw(composite, last, onScene: true)
            }
            leaveSolid()
        }

        // The layer's own picture first, at the size the scene gives it however small the screen is.
        let isText = letters != nil
        let grain = layer.isScreen ? SIMD2(Double(width), Double(height)) : layer.grain ?? (isText ? SIMD2(size.x.rounded(.down), size.y.rounded(.down)) : SIMD2(size.x.rounded(), size.y.rounded()))
        let scale = min(1, 8192 / max(grain.x, grain.y, 1))
        let bufferWidth = max(4, Int(ceil(grain.x * scale))), bufferHeight = max(4, Int(ceil(grain.y * scale)))
        if !isCompose, !layer.isScreen, !layer.isSolid { inside = 0.15 / SIMD2(Double(bufferWidth), Double(bufferHeight)) }
        var edges = layer.edges
        // What its effects make of a picture with hard dots has them too.
        if !isCompose, case .texture(let picture)? = pass.textures[0], !picture.isSmooth { edges.smooth = false }
        func take(_ divisor: Double? = nil) -> SceneEngineTexture {
            let sides = divisor.map { SceneEngineRules.size(Double(bufferWidth), Double(bufferHeight), own: (nil, nil), fit: nil, scale: $0) } ?? (bufferWidth, bufferHeight), texture = acquire(sides.0, sides.1), divisor = divisor ?? 1
            if divisor == 1 { texture.setEdges(edges) }
            texture.logicalWidth = max(1, grain.x / divisor); texture.logicalHeight = max(1, grain.y / divisor)
            return texture
        }
        var current = take()
        attach(current)
        blend("disabled")
        let isLifted = letters != nil && bend != nil && layer.lifted != nil
        if let letters, isLifted {
            // On a path they are first alone in their picture.
            wipe(current, letters.style.background.map { SIMD4($0 * context.brightness, 1) } ?? .zero)
        } else if let letters {
            // Letters are mixed with what stands behind them before anything says how much of it is there.
            if let background = letters.style.background { wipe(current, SIMD4(background * context.brightness, context.alpha)) }
            else {
                wipe(current, .zero)
                if let behind = layer.behind { quad(center: center, size: size); draw(behind, context, onScene: false) }
                attach(current)
                glColorMask(0, 0, 0, 1); glClearColor(0, 0, 0, 0); glClear(GLbitfield(GL_COLOR_BUFFER_BIT)); glColorMask(1, 1, 1, 1)
            }
        }
        quad(center: center, size: size)
        var first = context
        if !isCompose {
            first.mvp = double4x4(diagonal: SIMD4(2 / size.x, 2 / size.y, 1, 1)) * Self.translation(SIMD3(-center, 0))
        }
        if let puppet = bent {
            pass = puppet.flat
            if puppet.isLit { first.rig = puppet.rig; first.mesh = puppet.mesh }
        } else if let ribbon, !ribbon.isEmpty, let flat = layer.bending?.flat {
            // The light falls on it where it lies; its picture still fills its own frame.
            pass = flat
            first.mvp = Self.translation(SIMD3(-1, 1, 0)) * double4x4(diagonal: SIMD4(2, -2, 1, 1)); first.corners = ribbon.count
            strip(ribbon)
        } else if let flat = layer.flat { pass = flat }
        if let letters {
            if isLifted { first.alpha = 1 }
            draw(letters.style, letters.drawing, of: layer, first, onScene: false, isAlone: isLifted)
            if isLifted, let lifted = layer.lifted {
                let made = take()
                attach(made)
                blend("disabled")
                quad()
                var step = context
                step.input = current; step.color = SIMD3(1, 1, 1); step.brightness = 1
                draw(lifted, step, onScene: false)
                recycle(current)
                current = made
            }
        } else { draw(pass, first, onScene: false) }
        if isCompose, layer.hasGuests, shown { drawGuests(of: layer, into: current, model, size, center) }

        var step = context
        step.mvp = matrix_identity_double4x4
        step.layerPlace = model
        step.place = model * Self.translation(SIMD3(center, 0)) * double4x4(diagonal: SIMD4(half, 1))
        step.color = SIMD3(1, 1, 1); step.alpha = 1; step.brightness = 1
        // The last thing its effects do lands on the scene itself, as sharp as the screen, unless something still has to happen to the whole.
        let isWhole = layer.isReferenced || ![0, 31].contains(layer.blendMode) || bent != nil || ribbon != nil || !fog.isEmpty || !shown || layer.composite == nil
        var left = active.reduce(0) { $0 + 1 + $1.passes.count { $0.composes } }
        for effect in active {
            var targets: [String: SceneEngineTexture] = ["previous": current], next: SceneEngineTexture?
            for buffer in effect.buffers {
                guard buffer.isKept || buffer.isPeculiar else { targets[buffer.name] = take(buffer.scale); continue }
                let key = effect.key + buffer.name
                if kept[key] == nil {
                    let sides = SceneEngineRules.size(Double(bufferWidth), Double(bufferHeight), own: buffer.own, fit: buffer.fit, scale: buffer.scale)
                    let made = SceneEngineTexture.empty(width: sides.width, height: sides.height, storage: buffer.storage ?? (isDeep ? .deep : .plain), repeats: buffer.repeats)
                    kept[key] = made
                    wipe(made, buffer.clear)
                }
                targets[buffer.name] = kept[key]
            }
            func turn() {
                left -= 1
                guard let made = next else { return }
                recycle(current)
                current = made; next = nil
                targets["previous"] = current
            }
            let main = effect.passes.lastIndex { $0.copies == nil && $0.swaps == nil }
            for (index, var pass) in effect.passes.enumerated() {
                if let (first, second) = pass.swaps {
                    guard let left = targets[first], let right = targets[second] else { continue }
                    targets[first] = right; targets[second] = left
                    kept[effect.key + first] = right; kept[effect.key + second] = left
                    continue
                }
                step.input = current
                step.targets = targets
                if pass.target == nil, pass.copies == nil, left == 1, !isWhole {
                    var last = context
                    last.input = current; last.targets = targets; last.layerPlace = model
                    last.color = step.color; last.alpha = 1; last.brightness = 1
                    if index == main, let composite = layer.composite {
                        pass.blending = isText ? "translucent" : composite.blending; pass.testsDepth = composite.testsDepth; pass.writesDepth = composite.writesDepth
                    }
                    attach(scene)
                    quad(center: center, size: size, inside: inside)
                    draw(pass, last, onScene: true)
                    leaveSolid()
                    continue
                }
                if pass.target == nil, next == nil { next = take() }
                guard let target = pass.target.flatMap({ targets[$0] }) ?? next else { continue }
                if let source = pass.copies {
                    step.input = targets[source] ?? current
                    // A copy is only one between equals.
                    if let from = step.input, pass.target != nil, from.width != target.width || from.height != target.height || from.storage != target.storage { continue }
                }
                attach(target)
                blend("disabled")
                quad()
                draw(pass, step, onScene: false)
                if pass.composes { turn() }
            }
            turn()
            for buffer in effect.buffers where !buffer.isKept && !buffer.isPeculiar { if let texture = targets[buffer.name], texture !== current { recycle(texture) } }
        }
        if layer.isReferenced {
            if layer.kept?.width != bufferWidth || layer.kept?.height != bufferHeight { layer.kept?.delete(); layer.kept = buffer(bufferWidth, bufferHeight) }
            copy(current, to: layer.kept!)
        }
        if isWhole || active.isEmpty { finish(current) }
        recycle(current)
    }

    /// The letters of a text one after another, each over what is there.
    private func draw(_ style: SceneEngineText, _ drawing: SceneEngineText.Drawing, of layer: Layer, _ context: Context, onScene: Bool, isAlone: Bool = false) {
        let used = style.sheets.indices.filter { !drawing.corners[$0].isEmpty }
        for (sheet, _, texture) in layer.sheets where !used.contains(where: { style.sheets[$0] === sheet }) { texture.delete() }
        layer.sheets.removeAll { known in !used.contains { style.sheets[$0] === known.sheet } }
        let numbers = style.numbers, isOutlined = style.outline != nil, isBlurred = style.blur > 0
        for index in used {
            let sheet = style.sheets[index]
            if let place = layer.sheets.firstIndex(where: { $0.sheet === sheet }), layer.sheets[place].version != sheet.version { layer.sheets.remove(at: place).texture.delete() }
            if !layer.sheets.contains(where: { $0.sheet === sheet }) {
                let id = sheet.dots.withUnsafeBytes { SceneEngineTexture.upload($0.baseAddress, width: sheet.width, height: sheet.height, repeats: false, smooth: true) }
                layer.sheets.append((sheet, sheet.version, SceneEngineTexture(sheets: [id], width: sheet.width, height: sheet.height)))
            }
            guard let texture = layer.sheets.first(where: { $0.sheet === sheet })?.texture else { continue }
            func paint(_ look: LetterLook, _ corners: [Float], offset: Bool = true) {
                guard !corners.isEmpty, var pass = layer.letters[look] else { return }
                pass.textures[0] = .texture(texture)
                if onScene, layer.blendMode == 31 { pass.blending = "additive" }
                var own = context
                own.corners = corners.count / 5
                own.renderVar0 = numbers[0]; own.renderVar1 = numbers[1]; own.renderVar2 = numbers[2]; own.renderVar3 = numbers[3]
                if !offset { own.renderVar1[3] = 0; own.renderVar2?[3] = 0 }
                quad(corners)
                if !onScene { blend("translucent") }
                if isAlone { glBlendFuncSeparate(GLenum(GL_SRC_ALPHA), GLenum(GL_ONE_MINUS_SRC_ALPHA), GLenum(GL_ONE), GLenum(GL_ONE_MINUS_SRC_ALPHA)) }
                draw(pass, own, onScene: onScene)
                if !onScene { blend("disabled") }
            }
            switch sheet.kind {
            case .cover: paint(.plain, drawing.corners[index])
            case .colors: paint(.colorful, drawing.corners[index])
            case .field:
                // No letter's shadow falls on another letter of a text that follows a path.
                paint(.field(outline: isOutlined, blur: isBlurred, shadow: true, isShadowAlone: true), drawing.shadows, offset: false)
                paint(.field(outline: isOutlined, blur: isBlurred, shadow: style.shadow != nil && drawing.shadows.isEmpty, isShadowAlone: false), drawing.corners[index])
            }
        }
    }

    /// The four corners a shape has been pulled to, if its effect knows them.
    private func corners(of pass: Pass, _ size: SIMD2<Double>) -> [Float]? {
        let points = (0..<4).compactMap { index -> SIMD2<Double>? in
            guard let constant = pass.constants.first(where: { pass.program.metadata[$0.key]?.material == "point\(index)" })?.value else { return nil }
            let changed = constant.scriptKey.flatMap { frame.objects[$0] }, own = changed?["value"].map(SceneEngineValue.numbers) ?? constant.value.value(at: frame.time, changed ?? [:], as: "value")
            return own.count >= 2 ? SIMD2(own[0], own[1]) : nil
        }
        guard points.count == 4 else { return nil }
        // As a strip: the first two corners share a side with the last ones.
        return [1, 2, 0, 3].flatMap { index -> [Float] in
            let point = points[index]
            let x = point.x * size.x - size.x / 2, y = (1 - point.y) * size.y - size.y / 2
            return [Float(x), Float(y), 0, Float(point.x), Float(point.y)]
        }
    }

    // MARK: Cut-outs

    /// Draws a puppet's pieces from the back to the front, some of them only where others are.
    private func draw(_ puppet: Puppet, _ pass: Pass, inside: Pass?, _ context: Context) {
        var context = context
        context.rig = puppet.rig; context.mesh = puppet.mesh
        guard let shape = puppet.shape, !shape.pieces.isEmpty else { draw(pass, context, onScene: true); return }
        let order = puppet.rig.pieces(of: shape)
        guard !shape.clips.isEmpty, let inside else {
            context.pieces = SceneEngineCutting.ranges(order, of: shape)
            draw(pass, context, onScene: true)
            return
        }
        let plan = SceneEngineCutting.plan(order, shape.clips), parents = SceneEngineCutting.parents(shape.clips)
        var masks: [Int: SceneEngineTexture] = [:]
        for run in plan.runs {
            context.pieces = SceneEngineCutting.ranges(run.pieces, of: shape)
            guard let clip = run.clip else { attach(scene); draw(pass, context, onScene: true); continue }
            if masks[clip] == nil {
                let chain = SceneEngineCutting.ancestors(clip, parents) + [clip], result = acquire(width, height)
                for (index, step) in chain.enumerated() {
                    let target = index == 0 ? result : acquire(width, height), isInverted = shape.clips[step].isInverted
                    leaveSolid()
                    wipe(target, isInverted ? SIMD4(1, 1, 1, 1) : .zero)
                    var own = context, mask = puppet.masks[step]
                    own.pieces = SceneEngineCutting.ranges(plan.shapes[step], of: shape)
                    own.renderVar0 = [isInverted ? 1 : 0, 0, 0, 0]
                    mask.textures[0] = pass.textures[0]
                    blend("translucent")
                    draw(mask, own, onScene: false)
                    guard index > 0, let unclip else { continue }
                    attach(result); quad()
                    glEnable(GLenum(GL_BLEND)); glBlendEquation(GLenum(GL_FUNC_ADD)); glBlendFunc(GLenum(GL_ZERO), GLenum(GL_SRC_COLOR))
                    var last = Context(); last.input = target
                    draw(unclip, last, onScene: false)
                    recycle(target)
                }
                blend("disabled")
                masks[clip] = result
            }
            attach(scene)
            var own = context, pass = inside
            own.targets["_rt_clip"] = masks[clip]
            if shape.clips[clip].isAdditive { pass.blending = "additive" }
            draw(pass, own, onScene: true)
        }
        for mask in masks.values { recycle(mask) }
    }

    /// The picture of a puppet with the parts painted in that its animation turns on.
    private func paint(_ puppet: Puppet, _ layer: Layer, _ context: Context) -> SceneEngineTexture? {
        guard let channels = puppet.channels, let plainCopy, let grain = layer.grain else { return nil }
        let target = acquire(max(4, Int(grain.x)), max(4, Int(grain.y)))
        leaveSolid(); attach(target); quad(); blend("disabled")
        var step = Context(), copy = plainCopy
        step.sheetTime = context.sheetTime
        copy.textures[0] = channels.picture
        draw(copy, step, onScene: false)
        step.rig = puppet.rig; step.mesh = channels.mesh
        // The first row of a buffer is the top of the picture.
        step.mvp = Self.translation(SIMD3(-1, channels.isUpright ? -1 : 1, 0)) * double4x4(diagonal: SIMD4(2 / grain.x, (channels.isUpright ? 2 : -2) / grain.y, 0.001, 1))
        blend(channels.pass.blending)
        draw(channels.pass, step, onScene: false)
        blend("disabled")
        return target
    }

    /// The other shapes a mesh takes on at this moment, the strongest first.
    private func morph(_ name: String, _ context: Context) -> [Float]? {
        guard let rig = context.rig, let morphs = context.mesh?.shape?.morphs else { return nil }
        let active = zip(morphs.targets, rig.morphs).enumerated().filter { abs($1.1) >= 1.1920929e-7 }.sorted { $0.element.1 > $1.element.1 }.prefix(16)
        switch name {
        case "g_MorphTargetCount": return [Float(active.count)]
        case "g_MorphPositionScale": return [Float(morphs.scale)]
        case "g_MorphOffsets": return (context.countsApart ? [] : [Float(active.count)]) + active.map { Float($0.offset * morphs.count) }
        case "g_MorphWeights": return (context.countsApart ? [] : [Float(morphs.scale)]) + active.map { Float($0.element.1) }
        case "g_MorphBoneTransform":
            return SceneEngineRig.floats(active.map { item in
                guard let joint = item.element.0.joint, rig.placements.indices.contains(joint), abs(rig.placements[joint].determinant) > 1e-30 else { return matrix_identity_double4x4 }
                return rig.placements[joint].inverse
            })
        case "g_MorphBoneRules": return active.flatMap { [$0.element.0.isAlongAxis ? 1 : 0, Float($0.element.0.from), Float($0.element.0.to)] }
        default: return nil
        }
    }

    private func draw(_ system: SceneEngineParticles, _ parts: [ParticlePart], _ context: Context, id: Int) {
        // What stays behind in the scene still moves with the pointer as its layer does.
        let shift = layersByID[id].map(parallaxShift) ?? .zero
        var input = SceneEngineParticles.Input(place: Self.translation(-shift) * context.model)
        input.audioLeft = frame.audioLeft; input.audioRight = frame.audioRight
        input.bounds = canvas; input.time = frame.time; input.rate = frame.rate
        if let pointer = frame.pointer {
            if isPerspective {
                // Where the line of sight under the pointer meets the plane of the particles.
                let turn = context.mvp.inverse, place = SIMD2(pointer.x * 2 - 1, 1 - pointer.y * 2)
                let near = turn * SIMD4(place.x, place.y, -1, 1), far = turn * SIMD4(place.x, place.y, 1, 1)
                let a = near / near.w, b = far / far.w, t = abs(b.z - a.z) > 1e-9 ? -a.z / (b.z - a.z) : 0
                let hit = a + (b - a) * min(1, max(0, t))
                input.pointer = SIMD2(hit.x, hit.y)
            } else {
                let local = context.model.inverse * SIMD4(part.minX + pointer.x * part.width, part.minY + (1 - pointer.y) * part.height, 0, 1)
                input.pointer = SIMD2(local.x, local.y)
            }
        }
        if let layer = layersByID[id], !isMirroring { lend(layer, to: &input) }
        for name in ["rate", "count", "speed", "size", "lifetime", "alpha", "brightness", "colorn"] + (0..<8).flatMap({ ["controlpoint\($0)", "controlpointangle\($0)"] }) {
            if let value = frame.layers[id]?["instance:" + name] ?? frame.objects["\(id)/particles/\(name)"]?["value"] { system.live[name] = value }
        }
        if !isMirroring { system.step(frame.delta, input: input) }
        attach(scene)
        for part in parts {
            let particles = part.system.particles
            guard !particles.isEmpty else { continue }
            var context = context
            context.model = part.system.isInWorld ? Self.translation(shift) : context.model * part.system.frame
            if part.system.hasDepth, !isPerspective { context.view = closeView }
            context.mvp = context.view.matrix * context.model
            if part.system.ribbon != nil { drawRibbons(part, context); continue }
            var vertices: [Float] = []
            vertices.reserveCapacity(particles.count * 4 * 17)
            for particle in particles where particle.alpha > 0 && particle.size > 0 {
                let position = particle.position, frame = Float(part.system.frame(of: particle))
                for (u, v) in [(0, 0), (1, 0), (1, 1), (0, 1)] as [(Float, Float)] {
                    vertices += position.floats
                    vertices += [u, v, Float(particle.rotation.z), Float(particle.size)]
                    vertices += particle.color.floats
                    vertices.append(Float(min(1, particle.alpha)))
                    vertices += particle.velocity.floats
                    vertices += [frame, Float(particle.rotation.x), Float(particle.rotation.y)]
                }
            }
            let count = vertices.count / 17 / 4
            guard count > 0 else { continue }
            glBindBuffer(GLenum(GL_ARRAY_BUFFER), vertexBuffer)
            vertices.withUnsafeBytes { glBufferData(GLenum(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STREAM_DRAW)) }
            for index in SceneEngineProgram.attributes.indices { glDisableVertexAttribArray(GLuint(index)) }
            for (index, size, offset) in [(0, 3, 0), (2, 4, 3), (3, 4, 7), (4, 4, 11), (5, 2, 15)] {
                glEnableVertexAttribArray(GLuint(index))
                glVertexAttribPointer(GLuint(index), GLint(size), GLenum(GL_FLOAT), 0, 17 * 4, UnsafeRawPointer(bitPattern: offset * 4))
            }
            bindQuadIndices(count)
            var own = context
            if let trail = part.system.trail { own.renderVar0 = [Float(trail.length), Float(trail.maximum), Float(trail.minimum), 0] }
            if let texture = part.texture, let animation = texture.animation {
                let cell = animation.cell(inWidth: Double(texture.width), height: Double(texture.height))
                own.renderVar1 = [Float(cell.width), Float(cell.height), Float(animation.frames.count), Float(animation.height / max(1, animation.width))]
            }
            draw(part.pass, own, onScene: true, indices: count * 6)
        }
        leaveSolid()
    }

    /// Hands particles what they need of other layers, all of it where it is in the scene now.
    private func lend(_ layer: Layer, to input: inout SceneEngineParticles.Input) {
        if let pointer = frame.pointer {
            if isPerspective {
                let turn = view.matrix.inverse, far = turn * SIMD4(pointer.x * 2 - 1, 1 - pointer.y * 2, 1, 1), way = SIMD3(far.x, far.y, far.z) / far.w - view.eye
                if length(way) > 0 { input.sight = (view.eye, normalize(way)) }
            } else {
                input.sight = (SIMD3(part.minX + pointer.x * part.width, part.minY + (1 - pointer.y) * part.height, 2000), SIMD3(0, 0, -1))
            }
        }
        for (number, link) in layer.links.enumerated() {
            guard let target = layersByID[link.target], target !== layer else { continue }
            switch link.kind {
            case .path:
                if link.index == 0, input.path == nil, let path = path(of: target) { input.path = (path, model(target)) }
            case .picture:
                if input.cutouts[link.index] == nil, let cutout = cutout(of: target, for: layer, number, link.mask) { input.cutouts[link.index] = cutout }
            case .sticks:
                guard input.sticks[link.index] == nil, isVisible(target) else { continue }
                input.sticks[link.index] = sticks(of: target)
            case .ground:
                guard input.grounds[link.index] == nil, case .model(let model) = target.content, isVisible(target) else { continue }
                if target.ground == nil {
                    target.ground = SceneEngineGround(model.rig.model.meshes.flatMap { mesh -> [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] in
                        let places = mesh.positions()
                        return stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3).compactMap { first in
                            let corners = (0..<3).map { Int(mesh.indices[first + $0]) }
                            return corners.allSatisfy(places.indices.contains) ? (places[corners[0]], places[corners[1]], places[corners[2]]) : nil
                        }
                    })
                }
                input.grounds[link.index] = (target.ground!, self.model(target))
            }
        }
    }

    /// A rounded stick for everything that hangs on one joint.
    private func sticks(of layer: Layer) -> [SceneEngineStick] {
        // A flat picture has nothing to bump into.
        guard let rig = layer.puppet?.rig ?? layer.modelRig else { return [] }
        let place = model(layer), held = zip(rig.model.boxes, rig.free)
        guard rig.model.boxes.isEmpty || rig.free.isEmpty else {
            return held.compactMap { box, joint in length_squared(box.half) >= 0.01 ? SceneEngineStick(half: box.half, place * joint * box.place) : nil }
        }
        return [SceneEngineStick(half: rig.model.bounds.half, place * rig.model.bounds.place)].compactMap { $0 }
    }

    /// The dots of another layer's finished picture. They are looked for once, again when its size changes, and every second if that is asked for.
    private func cutout(of target: Layer, for layer: Layer, _ number: Int, _ mask: SceneEngineTexture?) -> SceneEngineCutout? {
        guard let picture = target.kept, let quarter else { return nil }
        // It takes some pictures until the first dots are found; whatever wants to begin before that does not.
        layer.waits[number, default: 0] += 1
        guard layer.waits[number]! > 4 else { return nil }
        let size = SIMD2(Double(picture.width), Double(picture.height)), rig = target.puppet?.rig
        var known = layer.dots[number]
        let isAlive = if case .particles(let system, _) = layer.content { system.looksAgain } else { false }
        if known == nil || known!.size != size || isAlive && abs(frame.time - known!.time) >= 1 {
            var sides = size
            if size.x > 3840 || size.y > 2160 { let shape = size.x / size.y; sides = shape < 16.0 / 9 ? SIMD2((shape * 2160).rounded(.down), 2160) : SIMD2(3840, (3840 / shape).rounded(.down)) }
            let small = SceneEngineTexture.empty(width: max(2, Int(sides.x) / 4), height: max(2, Int(sides.y) / 4))
            var step = Context(), pass = mask == nil ? quarter.plain : quarter.masked
            step.input = picture
            if let mask { pass.textures[1] = .texture(mask) }
            leaveSolid(); attach(small); quad(); blend("disabled")
            draw(pass, step, onScene: false)
            var bytes = [UInt8](repeating: 0, count: small.width * small.height * 4)
            glPixelStorei(GLenum(GL_PACK_ALIGNMENT), 4)
            glReadPixels(0, 0, GLsizei(small.width), GLsizei(small.height), GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), &bytes)
            attach(scene)
            small.delete()
            var spots = SceneEngineCutout.spots(bytes, small.width, small.height, of: size)
            if let rig { SceneEngineCutout.hold(&spots, rig.model.boxes, rig.model.bindPlaces) }
            known = Dots(spots: spots, size: size, time: frame.time, matrices: [])
        }
        // The dots count in the picture's own size.
        let place = model(target) * Self.translation(SIMD3(target.text?.drawing.middle ?? target.anchor, 0))
        let matrices = rig.map { rig in rig.model.skin(rig.free).map { place * $0 } } ?? [place]
        let before = known!.matrices.count == matrices.count ? known!.matrices : matrices
        known!.matrices = matrices
        layer.dots[number] = known
        return SceneEngineCutout(spots: known!.spots, matrices: matrices, before: before)
    }

    private func drawRibbons(_ part: ParticlePart, _ context: Context) {
        let width = 26, isTrailing = part.system.isTrailing, ribbons = part.system.ribbons, corners: [(Float, Float)] = [(0, 0), (1, 0), (1, 1), (0, 1)]
        func four(_ vector: SIMD3<Double>, _ last: Double) -> SIMD4<Float> { SIMD4(SIMD3<Float>(vector), Float(last)) }
        var vertices: [Float] = []
        vertices.reserveCapacity(min(4_000_000, ribbons.reduce(0) { $0 + $1.count } * width * 4))
        for ribbon in ribbons where ribbon.count > 1 {
            guard vertices.count < 4_000_000 else { break }
            for index in 0..<ribbon.count - 1 {
                let a = ribbon[index], b = ribbon[index + 1]
                guard a.alpha > 0 || b.alpha > 0, length(b.position - a.position) > 1e-9, length(a.way) > 1e-9, length(b.way) > 1e-9 else { continue }
                // The shader works out the texture's rows from a count and a place in it, downwards for chains and upwards for trails.
                let way = isTrailing ? b.along - a.along : a.along - b.along, pieces = 1 / (abs(way) > 1e-6 ? way : 1e-6)
                let row = isTrailing ? a.along * pieces : (1 - a.along) * pieces
                // It is as wide as it is across the way from here to the piece after, and to there from the piece before.
                let start = b.position - a.way, end = a.position + b.way
                let piece = [four(a.position, a.size), four(b.position, pieces + 1), four(a.color, a.alpha), four(start, row), four(end, b.size), four(b.color, b.alpha)]
                piece.withUnsafeBytes { piece in
                    let numbers = piece.bindMemory(to: Float.self)
                    for (u, v) in corners { vertices.append(contentsOf: numbers); vertices.append(u); vertices.append(v) }
                }
            }
        }
        let count = vertices.count / width / 4
        guard count > 0 else { return }
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), vertexBuffer)
        vertices.withUnsafeBytes { glBufferData(GLenum(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STREAM_DRAW)) }
        for index in SceneEngineProgram.attributes.indices { glDisableVertexAttribArray(GLuint(index)) }
        var offset = 0
        for item in SceneEngineProgram.ribbonAttributes {
            glEnableVertexAttribArray(GLuint(item.place))
            glVertexAttribPointer(GLuint(item.place), GLint(item.size), GLenum(GL_FLOAT), 0, GLsizei(width * 4), UnsafeRawPointer(bitPattern: offset * 4))
            offset += item.size
        }
        bindQuadIndices(count)
        var own = context
        own.looksFromWorld = true
        own.renderVar0 = [0, 0, 1, 0]
        draw(part.pass, own, onScene: true, indices: count * 6)
    }

    /// Indices of that many rectangles, kept from one picture to the next.
    private func bindQuadIndices(_ count: Int) {
        glBindBuffer(GLenum(GL_ELEMENT_ARRAY_BUFFER), indexBuffer)
        guard indexCapacity < count else { return }
        indexCapacity = max(256, count * 2)
        let indices = (0..<UInt32(indexCapacity)).flatMap { index -> [UInt32] in
            let first = index * 4
            return [first, first + 1, first + 2, first, first + 2, first + 3]
        }
        indices.withUnsafeBytes { glBufferData(GLenum(GL_ELEMENT_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STATIC_DRAW)) }
    }

    /// Spreads what is brighter than the picture can show over smaller and smaller pictures, and gathers it again.
    private func drawDeepBloom() {
        guard let deepBloom, !brights.isEmpty else { return }
        func step(_ pass: Pass, _ source: SceneEngineTexture, _ target: SceneEngineTexture, reach: Double) {
            var step = Context()
            step.input = source
            let x = Float(reach / Double(source.width)), y = Float(reach / Double(source.height))
            step.renderVar0 = [x, y, -x, -y]
            attach(target); quad()
            draw(pass, step, onScene: false)
        }
        blend("disabled")
        for index in brights.indices { step(index == 0 ? deepBloom.first : deepBloom.down, index == 0 ? scene : brights[index - 1], brights[index], reach: 1) }
        blend("additive")
        for index in brights.indices.dropFirst().reversed() { step(deepBloom.up, brights[index], brights[index - 1], reach: 0.5) }
        blend("disabled")
        var last = Context(), pass = deepBloom.last
        last.input = scene; last.texel = 1 / SIMD2(Double(width), Double(height))
        pass.textures[1] = .texture(brights[0])
        attach(output!); quad()
        draw(pass, last, onScene: false)
        swap(&scene, &output)
    }

    private func drawBloom() {
        guard isOn("bloom", glows) else { return }
        if isDeep { drawDeepBloom(); return }
        guard bloom.count == 4 else { return }
        var step = Context()
        step.texel = screenTexel
        let quarter = acquire(max(1, width / 4), max(1, height / 4))
        let eighth = acquire(max(1, width / 8), max(1, height / 8)), blurred = acquire(max(1, width / 8), max(1, height / 8))
        for (index, target) in [quarter, eighth, blurred, output!].enumerated() {
            step.input = [scene, quarter, eighth, scene][index]
            var pass = bloom[index]
            if index == 3 { pass.textures[1] = .texture(blurred) }
            attach(target)
            blend("disabled")
            quad()
            draw(pass, step, onScene: false)
        }
        recycle(quarter); recycle(eighth); recycle(blurred)
        swap(&scene, &output)
    }

    private func acquire(_ width: Int, _ height: Int) -> SceneEngineTexture {
        let key = "\(width)x\(height)"
        if let texture = pool[key]?.popLast() { return texture }
        return buffer(width, height)
    }

    private func recycle(_ texture: SceneEngineTexture) { texture.setEdges((true, true, true)); pool["\(texture.width)x\(texture.height)", default: []].append(texture) }

    private func wipe(_ texture: SceneEngineTexture, _ color: SIMD4<Double>) {
        attach(texture)
        glColorMask(1, 1, 1, 1)
        glClearColor(Float(color.x), Float(color.y), Float(color.z), Float(color.w)); glClear(GLbitfield(GL_COLOR_BUFFER_BIT))
    }

    private func copy(_ source: SceneEngineTexture, to target: SceneEngineTexture) {
        var drawing: GLint = 0
        glGetIntegerv(GLenum(GL_DRAW_FRAMEBUFFER_BINDING), &drawing)
        glBindFramebuffer(GLenum(GL_READ_FRAMEBUFFER), readFramebuffer)
        glFramebufferTexture2D(GLenum(GL_READ_FRAMEBUFFER), GLenum(GL_COLOR_ATTACHMENT0), GLenum(GL_TEXTURE_2D), source.id, 0)
        glBindTexture(GLenum(GL_TEXTURE_2D), target.id)
        glCopyTexSubImage2D(GLenum(GL_TEXTURE_2D), 0, 0, 0, 0, 0, GLsizei(target.width), GLsizei(target.height))
        glBindFramebuffer(GLenum(GL_FRAMEBUFFER), GLuint(drawing))
    }

    /// Depth and hidden backs belong to the scene alone.
    private func leaveSolid() {
        glDisable(GLenum(GL_DEPTH_TEST)); glDisable(GLenum(GL_CULL_FACE)); glDisable(GLenum(GL_SAMPLE_ALPHA_TO_COVERAGE))
        glDepthMask(0)
    }

    private func enterSolid(_ pass: Pass) {
        func set(_ option: Int32, _ isOn: Bool) { if isOn { glEnable(GLenum(option)) } else { glDisable(GLenum(option)) } }
        // Without the test nothing is written either.
        set(GL_DEPTH_TEST, solid != nil && pass.testsDepth)
        glDepthFunc(GLenum(pass.testsDepth ? GL_LESS : GL_ALWAYS))
        glDepthMask(solid != nil && pass.testsDepth && pass.writesDepth ? 1 : 0)
        set(GL_CULL_FACE, pass.hidesBack)
        // Everything is drawn upside down, which turns round which side is the front.
        glFrontFace(GLenum(GL_CW))
        set(GL_SAMPLE_ALPHA_TO_COVERAGE, pass.blending == "alphatocoverage")
    }

    private func blend(_ mode: String) {
        // What is drawn into an empty picture leaves behind how much of it there is.
        let keepsMost = inside?.isOpen == true && attached === scene
        guard let rule = (weighsColors ? SceneEngineRules.weighedBlending : SceneEngineRules.blending)[mode] ?? (keepsMost ? (GL_FUNC_ADD, GL_ONE, GL_ZERO) : nil) else { glDisable(GLenum(GL_BLEND)); return }
        glEnable(GLenum(GL_BLEND))
        if keepsMost { glBlendEquationSeparate(GLenum(rule.how), GLenum(GL_MAX)) } else { glBlendEquation(GLenum(rule.how)) }
        glBlendFunc(GLenum(rule.source), GLenum(rule.target))
    }

    /// The whole target, with the texture's first row at the target's first row.
    private func quad() { quad([-1, 1, 0, 0, 0, 1, 1, 0, 1, 0, -1, -1, 0, 0, 1, 1, -1, 0, 1, 1]) }

    /// A rectangle in a layer's own units, y upwards.
    private func quad(center: SIMD2<Double>, size: SIMD2<Double>, inside: SIMD2<Double> = .zero) {
        let left = Float(center.x - size.x / 2), right = Float(center.x + size.x / 2)
        let bottom = Float(center.y - size.y / 2), top = Float(center.y + size.y / 2)
        let low = SIMD2<Float>(inside), high = 1 - low
        quad([left, bottom, 0, low.x, high.y, right, bottom, 0, high.x, high.y, left, top, 0, low.x, low.y, right, top, 0, high.x, low.y])
    }

    /// Something long that lies along a path.
    private func strip(_ corners: [SceneEngineBend.Corner]) {
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), vertexBuffer)
        SceneEngineBend.numbers(corners).withUnsafeBytes { glBufferData(GLenum(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STREAM_DRAW)) }
        for index in SceneEngineProgram.attributes.indices { glDisableVertexAttribArray(GLuint(index)) }
        for (name, size, offset) in SceneEngineBend.parts {
            guard let index = SceneEngineProgram.places[name] else { continue }
            glEnableVertexAttribArray(GLuint(index))
            glVertexAttribPointer(GLuint(index), GLint(size), GLenum(GL_FLOAT), 0, GLsizei(SceneEngineBend.stride), UnsafeRawPointer(bitPattern: offset))
        }
    }

    private func quad(_ vertices: [Float]) {
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), vertexBuffer)
        vertices.withUnsafeBytes { glBufferData(GLenum(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STREAM_DRAW)) }
        for index in SceneEngineProgram.attributes.indices.dropFirst(2) { glDisableVertexAttribArray(GLuint(index)) }
        glEnableVertexAttribArray(0); glEnableVertexAttribArray(1)
        glVertexAttribPointer(0, 3, GLenum(GL_FLOAT), 0, 20, nil)
        glVertexAttribPointer(1, 2, GLenum(GL_FLOAT), 0, 20, UnsafeRawPointer(bitPattern: 12))
    }

    private func draw(_ pass: Pass, _ context: Context, onScene: Bool, indices: Int? = nil) {
        var pass = pass, context = context
        context.countsApart = context.rig != nil && pass.program.uniforms.contains { $0.name == "g_MorphTargetCount" }
        for (slot, var source) in pass.textures {
            guard case .artwork = source else { continue }
            while case .artwork(let previous, let fallback) = source {
                guard let next = (previous ? artwork.previous : artwork.current).map(Source.texture) ?? fallback else { break }
                source = next
            }
            pass.textures[slot] = source
        }
        let changes = frame.objects.isEmpty ? nil : pass.key.flatMap { frame.objects[$0] }
        if let changes {
            if let blending = changes["blending"] as? String { pass.blending = blending }
            func isOn(_ name: String, _ known: Bool, _ word: String) -> Bool { (changes[name] as? String).map { $0 == word } ?? known }
            pass.testsDepth = isOn("depthtest", pass.testsDepth, "enabled"); pass.writesDepth = isOn("depthwrite", pass.writesDepth, "enabled"); pass.hidesBack = isOn("cullmode", pass.hidesBack, "normal")
        }
        let writesColor = changes?["colorwrite"] as? String != "disabled"
        func openColors() { let all: GLboolean = writesColor ? 1 : 0; glColorMask(all, all, all, writesColor && (!onScene || inside?.isOpen == true) ? 1 : 0) }
        glUseProgram(pass.program.id)
        if onScene { blend(pass.blending); enterSolid(pass) }
        openColors()
        var resolutions: [Int: [Float]] = [:], sheet: (translation: [Float], rotation: [Float])?
        // The scene cannot be read while it is drawn on. The copy uses a texture slot itself, so it comes first.
        let readsScene = pass.program.samplers.contains { sampler in
            if case .buffer(let name)? = pass.textures[sampler.slot] { return context.targets[name] == nil && Self.isSceneBuffer(name) }
            return false
        }
        if readsScene {
            settle()
            // What stands inside a layer sees the scene as that layer found it.
            if onScene, inside == nil { glActiveTexture(GLenum(GL_TEXTURE0)); copy(scene, to: sceneCopy) }
            openColors()
            // What is drawn on the scene from here on is newer again.
            if onScene, solid != nil { solid?.isNewer = true }
        }
        for sampler in pass.program.samplers {
            var texture: SceneEngineTexture?, id: GLuint?, plain: GLuint = 0
            switch pass.textures[sampler.slot] {
            case .texture(let value)?:
                texture = value
                if indices == nil, let part = value.frame(at: context.sheetTime ?? frame.time) {
                    id = part.sheet
                    if sampler.slot == 0 { sheet = (part.translation, part.rotation) }
                    context.sheets[sampler.slot] = (part.translation, part.rotation)
                }
            case .buffer(let name)?:
                if let target = context.targets[name] { texture = target }
                else if let layer = Self.referencedLayer(name) { texture = layersByID[layer]?.kept }
                else if name == "_rt_Reflection" { texture = isMirroring ? nil : mirror?.scene }
                else if name == "_rt_MipMappedFrameBuffer" { texture = softened }
                else if name == "_rt_shadowAtlas" { texture = shadows?.texture }
                else if name == "_rt_shadowAtlasRaw" { texture = shadows?.texture; plain = shadows?.plain ?? 0 }
                else if name == "_rt_ssao" { texture = isMirroring ? nil : occlusion?.map.result }
                else if Self.isSceneBuffer(name) { texture = onScene ? sceneCopy : scene }
            case nil, .artwork?: texture = sampler.slot == 0 ? context.input : nil
            }
            glActiveTexture(GLenum(GL_TEXTURE0 + Int32(sampler.slot)))
            glBindTexture(GLenum(GL_TEXTURE_2D), id ?? texture?.id ?? 0)
            glBindSampler(GLuint(sampler.slot), plain)
            glUniform1i(sampler.location, GLint(sampler.slot))
            if let texture {
                context.levels[sampler.slot] = texture === softened ? Self.levels(width, height) : texture.levels
                let size = [Float(texture.logicalWidth), Float(texture.logicalHeight)]
                resolutions[sampler.slot] = size + size
            }
        }
        // A shader may ask for the size of a picture that it does not look at.
        for (slot, source) in pass.textures where resolutions[slot] == nil {
            switch source {
            case .texture(let texture): let size = [Float(texture.logicalWidth), Float(texture.logicalHeight)]; resolutions[slot] = size + size
            case .buffer(let name) where context.targets[name] == nil && Self.isSceneBuffer(name): let size = [Float(width), Float(height)]; resolutions[slot] = size + size
            default: break
            }
        }
        if resolutions[0] == nil, let input = context.input {
            let size = [Float(input.logicalWidth), Float(input.logicalHeight)]
            resolutions[0] = size + size
        }
        for uniform in pass.program.uniforms {
            // An effect may offer its own opacity under the name the engine uses for the layer's.
            let isOwn = uniform.name == "g_UserAlpha" && pass.constants[uniform.name] != nil
            if !isOwn, let values = builtin(uniform.name, context, resolutions, sheet) { pass.program.set(uniform, values) }
            else if let constant = pass.constants[uniform.name] {
                let changed = frame.objects.isEmpty ? nil : constant.scriptKey.flatMap { frame.objects[$0] }
                if let values = changed?["value"].map(SceneEngineValue.numbers), !values.isEmpty { pass.program.set(uniform, values.map(Float.init)) }
                else { pass.program.set(uniform, constant.value.value(at: frame.time, changed ?? [:], as: "value").map(Float.init)) }
            }
        }
        if let mesh = context.mesh { mesh.draw(context.pieces); glBindVertexArray(vertexArray) }
        else if let indices { glDrawElements(GLenum(GL_TRIANGLES), GLsizei(indices), GLenum(GL_UNSIGNED_INT), nil) }
        else { glDrawArrays(GLenum(GL_TRIANGLE_STRIP), 0, GLsizei(context.corners)) }
    }

    private static func isSceneBuffer(_ name: String) -> Bool { name.hasPrefix("_rt_") && name.hasSuffix("FrameBuffer") && name != "_rt_MipMappedFrameBuffer" }

    /// Particles of a 3D scene face the camera whatever way their layer is turned.
    private func orientation(_ context: Context, _ direction: SIMD3<Double>) -> SIMD3<Double> {
        guard isPerspective else { return direction }
        let turned = context.model.inverse * SIMD4(direction, 0), local = SIMD3(turned.x, turned.y, turned.z)
        return length(local) > 1e-12 ? normalize(local) : direction
    }

    private static func floats(_ vector: SIMD3<Double>) -> [Float] { [Float(vector.x), Float(vector.y), Float(vector.z)] }

    private static func floats(_ matrix: double4x4) -> [Float] { matrix.floats }

    private func builtin(_ name: String, _ context: Context, _ resolutions: [Int: [Float]], _ sheet: (translation: [Float], rotation: [Float])?) -> [Float]? {
        switch name {
        case "g_ModelViewProjectionMatrix": return Self.floats(context.mvp)
        case "g_ModelViewProjectionMatrixInverse": return Self.floats(context.mvp.inverse)
        case "g_EffectModelViewProjectionMatrix": return Self.floats(context.place == nil ? context.mvp : context.effect)
        case "g_EffectModelViewProjectionMatrixInverse": return Self.floats((context.place == nil ? context.mvp : context.effect).inverse)
        case "g_PathDeformationUVScale": return [1, 1]
        case "g_PathDeformationReveal": return context.reveal
        case "g_ModelMatrix": return Self.floats(context.model)
        case "g_EffectModelMatrix": return Self.floats(context.place ?? context.model)
        case "g_LayerModelMatrix": return Self.floats(context.layerPlace ?? context.model)
        case "g_ModelMatrixInverse": return Self.floats(context.model.inverse)
        case "g_AltViewProjectionMatrix": return Self.floats(context.shape ?? context.view.matrix)
        case "g_ViewProjectionMatrix": return Self.floats(context.view.matrix)
        case "g_AltModelMatrix": return Self.floats(context.lampView ?? context.model)
        case "g_NormalModelMatrix", "g_AltNormalModelMatrix":
            let model = context.model, part = { (column: SIMD4<Double>) in SIMD3(column.x, column.y, column.z) }
            let turn = double3x3(part(model.columns.0), part(model.columns.1), part(model.columns.2))
            return [turn.columns.0, turn.columns.1, turn.columns.2].flatMap { column -> [Float] in
                let unit = length(column) > 0 ? normalize(column) : column
                return [Float(unit.x), Float(unit.y), Float(unit.z)]
            }
        case "g_Bones": return context.rig?.bones
        case "g_BonesAlpha": return context.rig?.alphas
        case "g_BlendMap": return context.rig?.channels
        case "g_MorphTargetCount", "g_MorphOffsets", "g_MorphWeights", "g_MorphPositionScale", "g_MorphBoneTransform", "g_MorphBoneRules": return morph(name, context)
        case "g_EffectTextureProjectionMatrix": return Self.floats(context.effect)
        case "g_EffectTextureProjectionMatrixInverse": return Self.floats(context.effect.inverse)
        case "g_Time": return [Float(frame.time)]
        case "g_Frametime": return [Float(frame.delta)]
        case "g_Daytime":
            let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: Date())
            let hours = parts.hour ?? 0, minutes = parts.minute ?? 0, seconds = parts.second ?? 0
            return [Float(hours * 3600 + minutes * 60 + seconds) / 86_400]
        case "g_TexelSize": return [Float(context.texel.x), Float(context.texel.y)]
        case "g_TexelSizeHalf": return [Float(context.texel.x / 2), Float(context.texel.y / 2)]
        case "g_Color4": return (context.color * context.brightness).floats + [Float(context.alpha)]
        case "g_Color": return (context.color * context.brightness).floats
        case "g_Alpha", "g_UserAlpha": return [Float(context.alpha)]
        case "g_Texture0Translation": return sheet?.translation ?? [0, 0]
        case "g_Texture0Rotation": return sheet?.rotation ?? [1, 0, 0, 1]
        case "g_ViewUp": return Self.floats(context.view.up)
        case "g_ViewRight": return Self.floats(context.view.right)
        case "g_ViewForward": return Self.floats(-context.view.forward)
        case "g_TextureSSAOTexel": return isMirroring ? [0, 0, 0, 0] : occlusion?.map.shape ?? [0, 0, 0, 0]
        case "g_OrientationUp": return Self.floats(orientation(context, context.view.up))
        case "g_OrientationRight": return Self.floats(orientation(context, context.view.right))
        case "g_OrientationForward": return Self.floats(context.looksFromWorld ? context.view.forward : orientation(context, context.view.forward))
        case "g_EyePosition": return Self.floats(context.view.eye)
        case "g_RenderVar0": return context.renderVar0
        case "g_RenderVar1": return context.renderVar1
        case "g_RenderVar2": return context.renderVar2
        case "g_RenderVar3": return context.renderVar3
        case "g_RenderVar4": return context.renderVar4
        case "g_PointerPosition": let point = frame.pointer ?? lastPointer; return [Float(point.x), Float(point.y)]
        case "g_PointerPositionLast": return [Float(lastPointer.x), Float(lastPointer.y)]
        case "g_PointerState": return frame.isPressed ? [1, 1, wasPressed ? 0 : 1, 0] : [0, 0, 0, 0]
        case "g_ParallaxPosition": return [Float(min(1, max(0, 0.5 + parallaxPosition.x))), Float(min(1, max(0, 0.5 - parallaxPosition.y)))]
        case "g_Screen": return [Float(width), Float(height), Float(width) / Float(height)]
        case "g_TextureReductionScale": return [1]
        case "g_LightAmbientColor": return setting("ambientcolor", ambient).map(Float.init)
        case "g_LightSkylightColor": return setting("skylightcolor", skylight).map(Float.init)
        case "g_BloomStrength":
            guard let bloomSettings else { return nil }
            // Many steps that each count for more would add up without end.
            let share = deepBloom.map { 1 + pow(max(0, setting("bloomhdrscatter", $0.scatter)[0]), Double(max(0, $0.count - 2))) } ?? 1
            return [Float(setting(isDeep ? "bloomhdrstrength" : "bloomstrength", bloomSettings.strength)[0] / share)]
        case "g_BloomTint": return bloomSettings.map { setting("bloomtint", $0.tint).map(Float.init) }
        case "g_BloomScatter": return deepBloom.map { [Float(setting("bloomhdrscatter", $0.scatter)[0])] }
        case "g_BloomBlendParams":
            guard let bloomSettings, let deepBloom else { return nil }
            let threshold = setting("bloomhdrthreshold", bloomSettings.threshold)[0], knee = threshold * setting("bloomhdrfeather", deepBloom.feather)[0]
            return SIMD4<Double>(threshold, threshold - knee, 2 * knee, 0.25 / (knee + 0.00001)).floats
        case "g_DepthLinearizeParamsPerspective" where !isPerspective:
            // A flat scene is taken as if a camera looked at it.
            let far = max(15_000, 1000 + canvas.y / 2 / tan(setting("perspectiveoverridefov", closeAngle)[0] * .pi / 360)), near = 5.0
            return [-1, Float(0.5 * (far + near) / (far - near) + 0.5), 0, Float(far * near / (far - near))]
        case "g_DepthLinearizeParams", "g_DepthLinearizeParamsPerspective": return view.depthShape.map(Float.init)
        case "g_BloomThreshold": return bloomSettings.map { [Float(setting("bloomthreshold", $0.threshold)[0])] }
        default: break
        }
        if let values = fog[name] ?? lighting.uniform(name) { return values }
        if name.hasPrefix("g_AudioSpectrum") {
            let count = Int(name.dropFirst("g_AudioSpectrum".count).prefix { $0.isNumber }) ?? 64
            guard [16, 32, 64].contains(count) else { return nil }
            let source = name.hasSuffix("Right") ? frame.audioRight : frame.audioLeft, group = 64 / count
            guard source.count >= 64 else { return [Float](repeating: 0, count: count) }
            return (0..<count).map { index in source[(index * group)..<((index + 1) * group)].max() ?? 0 }
        }
        if name.hasPrefix("g_Texture"), name.count > 10, let slot = Int(name.dropFirst(9).prefix(1)) {
            let size = resolutions[slot] ?? [2, 2, 2, 2]
            if name.hasSuffix("Resolution") { return size }
            if name.hasSuffix("Texel") { return [1 / size[0], 1 / size[1], size[0], size[1]] }
            if name.hasSuffix("MipMapInfo") { return [Float(context.levels[slot] ?? 1)] }
            if name.hasSuffix("Translation") { return context.sheets[slot]?.translation ?? [0, 0] }
            if name.hasSuffix("Rotation") { return context.sheets[slot]?.rotation ?? [0, 0, 0, 0] }
        }
        return nil
    }
}
