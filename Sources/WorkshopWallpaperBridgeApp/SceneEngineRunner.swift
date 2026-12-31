import AppKit
import IOSurface
import WorkshopWallpaperCore

/// How much is done to a finished picture, named as in Wallpaper Engine.
/// Owns one engine on its own queue, so drawing never holds up the app.
final class SceneEngineRunner: @unchecked Sendable {
    struct Description: @unchecked Sendable {
        let canvas: CGSize
        /// Of a picture of the whole canvas, in pixels.
        let size: CGSize
        /// Seen through a camera, which always fills the screen.
        let isPerspective: Bool
        let hasVideo: Bool
        let scripts: [String: Any]?
        let sounds: [SceneEngine.Sound]
        let usesAudio: Bool, usesMedia: Bool
        let issues: [String]
    }
    private final class Box: @unchecked Sendable { var engine: SceneEngine?; var surfaces: [IOSurface] = []; var next = 0 }

    private let queue = DispatchQueue(label: "scene-engine", qos: .userInitiated)
    private let box = Box()
    let description: Description

    private init(description: Description) { self.description = description }

    /// Loads a scene away from the main thread.
    @MainActor static func load(sceneURL: URL, assetsDirectory: URL, projectDirectory: URL, maximumSize: CGSize,
                                quality: RenderQuality = .current, seed: UInt64 = .random(in: 0 ... .max)) async throws -> SceneEngineRunner {
        struct Input: @unchecked Sendable { let properties: [String: Any] }
        let input = Input(properties: SceneScriptSession.projectProperties(at: projectDirectory)), types = SceneScriptSession.propertyTypes(at: projectDirectory)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let engine = try autoreleasepool {
                        try SceneEngine(sceneURL: sceneURL, assetsDirectory: assetsDirectory, properties: input.properties, maximumSize: maximumSize, quality: quality, seed: seed)
                    }
                    let runner = SceneEngineRunner(description: Description(
                        canvas: CGSize(width: engine.canvas.x, height: engine.canvas.y), size: CGSize(width: engine.width, height: engine.height), isPerspective: engine.isPerspective,
                        hasVideo: engine.hasVideo, scripts: engine.scriptConfiguration?.merging(["propertyTypes": types]) { $1 }, sounds: engine.sounds,
                        usesAudio: engine.usesAudio, usesMedia: engine.usesMedia, issues: engine.issues))
                    runner.box.engine = engine
                    // Loading unpacks far more than drawing keeps; hand the rest back to the system.
                    malloc_zone_pressure_relief(nil, 0)
                    continuation.resume(returning: runner)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    deinit {
        let box = box
        queue.async { box.engine?.close(); box.engine = nil }
    }

    struct Picture: @unchecked Sendable { let surface: IOSurface; let isComplete: Bool; var lateScripts: [[String: Any]] = [], live: [String: Any] = [:], hearings: [Int: SceneEngineHearing] = [:] }

    func draw(_ frame: SceneEngineFrame, completion: @escaping @MainActor (Result<Picture, Error>) -> Void) {
        queue.async { [box] in
            guard let engine = box.engine else { return }
            let result = Result { () throws -> Picture in
                let surface = try Self.surface(box, engine, frame.screen.map { (min(8192, max(2, $0.width)), min(8192, max(2, $0.height))) } ?? (engine.width, engine.height))
                try engine.draw(frame, into: surface)
                return Picture(surface: surface, isComplete: engine.isReady, lateScripts: engine.takeLateScripts(), live: engine.liveValues(), hearings: engine.hearings())
            }
            Task { @MainActor in completion(result) }
        }
    }

    /// Draws into a buffer of the caller, for recordings.
    @MainActor func draw(_ frame: SceneEngineFrame, into buffer: CVPixelBuffer) async throws {
        struct Target: @unchecked Sendable { let buffer: CVPixelBuffer }
        let target = Target(buffer: buffer)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [box] in
                continuation.resume(with: Result {
                    guard let engine = box.engine, let surface = CVPixelBufferGetIOSurface(target.buffer)?.takeUnretainedValue() else {
                        throw SceneEngineError.graphics("Not enough memory for the picture.")
                    }
                    try engine.draw(frame, into: surface as IOSurface)
                })
            }
        }
    }

    /// A sound file a script asked for while the scene runs.
    /// Gives a running scene other settings; nil means that it has to be loaded again to follow them.
    func change(_ properties: [String: Any], completion: @escaping @MainActor ([String: Any]?) -> Void) {
        struct Values: @unchecked Sendable { let values: [String: Any]? }
        let input = Values(values: properties)
        queue.async { [box] in
            let output = Values(values: box.engine?.change(input.values ?? [:]))
            Task { @MainActor in completion(output.values) }
        }
    }

    func sound(of object: [String: Any], completion: @escaping @MainActor (SceneEngine.Sound) -> Void) {
        struct Input: @unchecked Sendable { let object: [String: Any] }
        let input = Input(object: object)
        queue.async { [box] in
            guard let sound = box.engine?.sound(of: input.object) else { return }
            Task { @MainActor in completion(sound) }
        }
    }

    /// Pauses films inside the scene.
    func suspend() { queue.async { [box] in box.engine?.suspend() } }

    /// Three pictures take turns; one that is still on screen is never drawn over.
    private static func surface(_ box: Box, _ engine: SceneEngine, _ size: (width: Int, height: Int)) throws -> IOSurface {
        if let known = box.surfaces.first, known.width != size.width || known.height != size.height { box.surfaces = []; engine.forgetSurfaces() }
        if box.surfaces.count < 3 {
            guard let surface = IOSurface(properties: [.width: size.width, .height: size.height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else {
                throw SceneEngineError.graphics("Not enough memory for the picture.")
            }
            // Without this, displays with more colours than sRGB show them all too strong.
            if let colors = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colors) }
            box.surfaces.append(surface)
            return surface
        }
        for offset in 0..<3 {
            let index = (box.next + offset) % 3
            if !box.surfaces[index].isInUse { box.next = index + 1; return box.surfaces[index] }
        }
        box.next += 1
        return box.surfaces[box.next % 3]
    }
}

/// Shows a scene drawn live by the built-in engine, with its scripts, sound and answers to the pointer.
@MainActor
final class LiveSceneWallpaperView: NSView, WallpaperContentLifecycle, WallpaperContentPreparing, PausableWallpaperContent,
    DisplayModeUpdatableContent, AudioControllableWallpaperContent, AdjustableWallpaperContent {
    private static let shown = NSHashTable<LiveSceneWallpaperView>.weakObjects()
    /// One line for each scene on screen, for finding faults.
    static var summary: String {
        shown.allObjects.filter { !$0.closed }.map { view in
            "loaded \(view.runner != nil) shown \(view.hasPicture) paused \(view.suspended) drawing \(view.isDrawing) time \(String(format: "%.1f", view.frameValues.time)) pictures \(view.pictures) sounds \(view.voices.filter(\.isPlaying).map { "\($0.sound.id):\($0.track ?? -1)@\(String(format: "%.1f", $0.player?.currentTime ?? 0))" })"
        }.joined(separator: " | ")
    }

    private let picture = CALayer()
    private let preview: ImageWallpaperView?
    private let ticks: SceneTickSource
    /// The chosen speed, and how much of it has been reached since the wallpaper went on.
    private var speed = 1.0, pace = 1.0
    private var runner: SceneEngineRunner?
    private var loading: Task<Void, Never>?
    private var session: SceneScriptSession?
    /// Every sound of the scene; one that scripts start stays silent until then.
    private var voices: [SceneEngineVoice] = []
    /// Sounds that are silent without a script having said so, for the scripts to know.
    private var silentSounds: [Int] = []
    private var displayMode: WallpaperDisplayMode
    /// Before the view is in a window.
    private let knownScale: CGFloat
    private var placement = WallpaperPlacement()
    private var frameValues = SceneEngineFrame()
    /// What the last picture showed, for scripts.
    private var liveValues: [String: Any] = [:]
    /// Where scripts keep what they want to find again.
    private let storage: SceneScriptStorage?
    /// The wallpaper's settings as they are now, which ones it already shows, and what loads it again when it cannot follow them.
    private let settings: (() -> [String: Any])?, reload: (@MainActor () -> Void)?
    /// Opens what the user chose under a name.
    private let openShortcut: ((String) -> Void)?
    private var shownProperties: [String: WallpaperPropertyValue]?
    private var isOutdated = false
    private var volumes: [Int: Double] = [:]
    private var pictures = 0, attempts = 0
    private var isDrawing = false, hasPicture = false, closed = false, suspended = false, isStarting = false
    private var audioEnabled: Bool, audioVolume: Double
    private var mediaConsumer: UUID?, audioConsumer: UUID?
    private var artworkRevision = ""
    private var cursorPressed = false
    private var cursorEvents: [[String: Any]] = []
    private var ready: Result<Void, Error>?
    private var waiters: [(Result<Void, Error>) -> Void] = []
    private let failed: @MainActor (Error) -> Void
    var mediaProvider: () -> WallpaperMediaSnapshot = { MusicMetadataSource.shared.snapshot }
    var audioProvider: () -> WallpaperAudioSpectrum = { SystemAudioAnalysis.shared.currentSpectrum }

    init(frame: CGRect, previewURL: URL?, displayMode: WallpaperDisplayMode, audioEnabled: Bool, audioVolume: Double,
         ticks: SceneTickSource? = nil, storage: SceneScriptStorage? = nil, settings: (() -> [String: Any])? = nil, reload: (@MainActor () -> Void)? = nil,
         openShortcut: ((String) -> Void)? = nil, load: @escaping @MainActor () async throws -> SceneEngineRunner, failed: @escaping @MainActor (Error) -> Void) {
        knownScale = NSScreen.screens.first { $0.frame.size == frame.size }?.backingScaleFactor ?? 1
        self.displayMode = displayMode; self.audioEnabled = audioEnabled; self.audioVolume = audioVolume
        self.ticks = ticks ?? CADisplayLinkSceneTickSource()
        self.failed = failed; self.storage = storage; self.settings = settings; self.reload = reload; self.openShortcut = openShortcut
        preview = previewURL.flatMap(NSImage.init(contentsOf:)).map { ImageWallpaperView(image: $0, frame: frame, displayMode: displayMode) }
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        layer?.backgroundColor = .black
        if let preview { preview.frame = bounds; addSubview(preview) }
        picture.contentsGravity = .resize
        picture.zPosition = 1
        picture.isOpaque = true
        layer?.addSublayer(picture)
        Self.shown.add(self)
        self.ticks.onTick = { [weak self] in self?.tick($0) }
        loading = Task { [weak self] in
            do {
                let runner = try await load()
                self?.begin(runner)
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error)
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private func begin(_ runner: SceneEngineRunner) {
        guard !closed else { return }
        self.runner = runner
        // Settings may have been changed while it was loaded.
        followSettings()
        if var scripts = runner.description.scripts {
            if let storage { scripts["storage"] = storage.load() }
            let session = SceneScriptSession(configuration: scripts)
            session.onChanges = { [weak self] changes in
                self?.frameValues.merge(layers: changes)
                if self?.voices.isEmpty == false, changes.contains(where: { change in (change["values"] as? [String: Any]).map { values in ["volume", "playbackmode", "mintime", "maxtime"].contains { values[$0] != nil } } ?? false }) { self?.updateAudio() }
            }
            session.onStructure = { [weak self] created, order in
                self?.frameValues.created += created
                if let order { self?.frameValues.order = order }
                for item in created { self?.addSound(item) }
            }
            session.onCommands = { [weak self] in self?.obey($0) }
            session.onCamera = { [weak self] in self?.frameValues.camera = $0 }
            session.onScene = { [weak self] in self?.frameValues.scene.merge($0) { $1 } }
            session.onMeshes = { [weak self] in self?.frameValues.merge(meshes: $0) }
            session.onStorage = { [weak self] in self?.storage?.save($0) }
            session.onObjectChanges = { [weak self] changes in
                self?.frameValues.merge(objects: changes)
            }
            session.onDiagnostic = { SceneWallpaperContentFactory.lastDiagnostic = $0 }
            self.session = session
        }
        for sound in runner.description.sounds { add(sound) }
        updateAudio()
        needsLayout = true
        fitScreen()
        ticks.attach(to: self)
        if !suspended { acquireInputs() }
        // The first picture does not wait for the display, only for the scripts: they start in one step and set values in the next.
        isDrawing = true
        isStarting = true
        runScripts(steps: 2)
        ticks.start()
    }

    private func runScripts(steps: Int) {
        guard !closed else { return }
        if steps > 0 { updateInputs() }
        guard steps > 0, let session, session.isRunning else {
            isStarting = false
            self.session?.setSuspended(suspended)
            draw()
            return
        }
        session.onStep = { [weak self, weak session] in
            session?.onStep = nil
            self?.runScripts(steps: steps - 1)
        }
    }

    @discardableResult private func add(_ sound: SceneEngine.Sound) -> SceneEngineVoice? {
        guard voices.count < 256, let voice = SceneEngineVoice(sound) else { return nil }
        voice.onEnd = { [weak self] in self?.silentSounds.append(sound.id) }
        if sound.silent { silentSounds.append(sound.id) }
        // Before the first picture nobody knows where it is.
        if sound.isPlaced { voice.hear(SceneEngineHearing(place: SIMD3(0, 0, 99_999), falloff: sound.falloff, nearest: sound.nearest)) }
        voices.append(voice)
        return voice
    }

    private func addSound(_ item: [String: Any]) {
        guard var object = item["object"] as? [String: Any], object["sound"] != nil, let id = item["id"] as? Int, voices.count < 64 else { return }
        object["id"] = id
        runner?.sound(of: object) { [weak self] sound in
            guard let self, !closed, let voice = add(sound) else { return }
            // It may have been stopped while its file was being read.
            if let last = frameValues.commands.last(where: { $0["id"] as? Int == id })?["action"] as? String { voice.obey(last) }
            updateAudio()
        }
    }

    private func obey(_ commands: [[String: Any]]) {
        for command in commands {
            guard let id = command["id"] as? Int, let action = command["action"] as? String else { continue }
            if action == "shortcut", let name = command["name"] as? String { openShortcut?(name); continue }
            guard let voice = voices.first(where: { $0.sound.id == id }) else { continue }
            silentSounds.removeAll { $0 == id }
            voice.obey(action, isResting: suspended)
        }
        frameValues.commands += commands
        updateAudio()
    }

    private func fail(_ error: Error) {
        guard !closed else { return }
        ticks.suspend()
        finish(.failure(error))
        failed(error)
    }

    private func finish(_ result: Result<Void, Error>) {
        guard ready == nil else { return }
        ready = result
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter(result) }
    }

    // MARK: Pictures

    private func tick(_ tick: SceneTick) {
        if pace < 1, ticks.rate > 0 {
            // Comes up to its speed again instead of jumping there.
            pace += (1 - pace) * min(1, 6 * tick.frameTime / ticks.rate)
            if pace > 0.99 { pace = 1 }
            ticks.rate = speed * pace
        }
        guard !closed, !suspended, !isDrawing, tick.elapsedTime - frameValues.time >= ticks.rate / RenderQuality.current.framesPerSecond * 0.9 else { return }
        frameValues.delta = min(0.1, tick.elapsedTime - frameValues.time); frameValues.rate = Double(RenderQuality.current.framesPerSecond)
        frameValues.time = tick.elapsedTime
        frameValues.videoRate = ticks.rate
        updateInputs()
        draw()
    }

    private func draw() {
        guard let runner else { return }
        isDrawing = true
        runner.draw(frameValues) { [weak self] result in
            guard let self else { return }
            isDrawing = false
            guard !closed else { return }
            switch result {
            case .success(let drawn):
                // A film needs a moment before its first picture; until then the preview stays.
                guard drawn.isComplete || hasPicture || attempts > 100 else {
                    attempts += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        guard let self, !closed, !isDrawing, !hasPicture else { return }
                        draw()
                    }
                    return
                }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                picture.contents = drawn.surface
                pictures += 1
                CATransaction.commit()
                if !drawn.lateScripts.isEmpty { session?.append(layers: drawn.lateScripts) }
                liveValues = drawn.live
                for voice in voices { voice.hear(drawn.hearings[voice.sound.id]) }
                if !hasPicture { hasPicture = true; preview?.isHidden = true; finish(.success(())) }
                // A wallpaper that starts out covered shows its first picture and then rests.
                if suspended { self.runner?.suspend() }
                if isOutdated { isOutdated = false; if suspended { draw() } }
            case .failure(let error): fail(error)
            }
        }
    }

    // MARK: Inputs

    private func acquireInputs() {
        guard let description = runner?.description else { return }
        if description.usesMedia, mediaConsumer == nil { mediaConsumer = MusicMetadataSource.shared.acquire() }
        if description.usesAudio, audioConsumer == nil { audioConsumer = SystemAudioAnalysis.shared.acquire() }
    }

    private func releaseInputs() {
        if let mediaConsumer { MusicMetadataSource.shared.release(mediaConsumer) }
        if let audioConsumer { SystemAudioAnalysis.shared.release(audioConsumer) }
        mediaConsumer = nil; audioConsumer = nil
    }

    private func updateInputs() {
        let local = pointerLocation ?? CGPoint(x: -1, y: -1)
        let isInside = window != nil && bounds.contains(local)
        frameValues.pointer = isInside ? SIMD2((local.x - bounds.minX) / bounds.width, 1 - (local.y - bounds.minY) / bounds.height) : nil
        if !receivesClicks { cursorPressed = false; cursorEvents = [] }
        frameValues.isPressed = cursorPressed
        let audio = runner?.description.usesAudio == true ? audioProvider() : WallpaperAudioSpectrum()
        frameValues.audioLeft = audio.left; frameValues.audioRight = audio.right
        guard let description = runner?.description else { return }
        let media = description.usesMedia ? mediaProvider() : WallpaperMediaSnapshot()
        if description.usesMedia, media.artworkRevision != artworkRevision {
            artworkRevision = media.artworkRevision
            frameValues.previousArtwork = frameValues.artwork
            frameValues.artwork = media.artwork.flatMap(Self.artworkImage)
            frameValues.artworkRevision += 1
        }
        guard let session else { return }
        let scale = pixelScale, world = place(of: local)
        let accepted = session.advance(frame: [
            "time": frameValues.time, "now": Date().timeIntervalSince1970 * 1000, "screen": [bounds.width * scale, bounds.height * scale],
            "media": media.frame(), "cursor": world, "cursorScreen": [local.x * scale, (bounds.height - local.y) * scale], "cursorInside": isInside,
            "leftDown": cursorPressed, "cursorEvents": cursorEvents, "silentSounds": silentSounds, "audioLeft": audio.left, "audioRight": audio.right, "live": liveValues
        ])
        if accepted { cursorEvents = []; silentSounds = [] }
    }

    static func artworkImage(_ data: Data) -> CGImage? {
        guard data.count <= 8 * 1024 * 1024, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { receivesClicks && frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { record(event, down: true) }
    override func mouseUp(with event: NSEvent) { record(event, down: false) }
    private func record(_ event: NSEvent, down: Bool) {
        guard !closed, !suspended, runner != nil else { return }
        cursorPressed = down
        guard session != nil, cursorEvents.count < 64 else { return }
        let local = convert(event.locationInWindow, from: nil)
        cursorEvents.append(["cursor": place(of: local), "down": down, "up": !down, "cursorInside": bounds.contains(local)])
    }

    /// Where something in the view lies on the canvas.
    private func place(of local: CGPoint) -> [Double] {
        guard let part = frameValues.screen?.part else { return [0, 0, 0] }
        return [part.minX + (local.x - bounds.minX) / max(1, bounds.width) * part.width, part.minY + (local.y - bounds.minY) / max(1, bounds.height) * part.height, 0]
    }

    private var pixelScale: CGFloat { window?.backingScaleFactor ?? knownScale }

    // MARK: Layout and settings

    override func layout() {
        super.layout()
        preview?.frame = bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
        guard fitScreen(), suspended, hasPicture else { return }
        // A resting wallpaper follows the screen too.
        if isDrawing { isOutdated = true } else { draw() }
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }

    /// Tells the engine what the screen shows; false when nothing has changed.
    @discardableResult private func fitScreen() -> Bool {
        guard let description = runner?.description, bounds.width > 0, bounds.height > 0 else { return false }
        let size = CGSize(width: (bounds.width * pixelScale).rounded(), height: (bounds.height * pixelScale).rounded())
        let part = description.isPerspective ? CGRect(origin: .zero, size: size)
            : WallpaperContentLayout.visiblePart(of: description.canvas, on: size, displayMode: displayMode, placement: placement)
        if let known = frameValues.screen, known.width == Int(size.width), known.height == Int(size.height), known.part == part { return false }
        frameValues.screen = (Int(size.width), Int(size.height), part)
        return true
    }

    func setDisplayMode(_ displayMode: WallpaperDisplayMode) {
        self.displayMode = displayMode
        preview?.setDisplayMode(displayMode)
        needsLayout = true
    }

    func applyAdjustments(_ adjustments: WallpaperAdjustments) {
        speed = adjustments.speed / 100; ticks.rate = speed * pace
        placement = adjustments.placement
        needsLayout = true
        if let shownProperties, shownProperties != adjustments.properties { followSettings() }
        shownProperties = adjustments.properties
    }

    private func followSettings() {
        guard let runner, let settings else { return }
        runner.change(settings()) { [weak self] changes in
            guard let self, !closed else { return }
            guard let changes else { reload?(); return }
            for item in changes["volumes"] as? [[String: Any]] ?? [] { if let id = item["id"] as? Int { volumes[id] = item["volume"] as? Double } }
            updateAudio()
            guard (changes["changed"] as? [String: Any])?.isEmpty == false else { return }
            session?.change(changes)
            // A resting wallpaper shows them too.
            if suspended { if isDrawing { isOutdated = true } else if hasPicture { draw() } }
        }
    }

    func setAudioEnabled(_ enabled: Bool, volume: Double) {
        audioEnabled = enabled; audioVolume = volume
        updateAudio()
    }

    private func updateAudio() {
        for voice in voices {
            let changed = frameValues.layers[voice.sound.id], own = SceneEngineValue.number(changed?["volume"]) ?? volumes[voice.sound.id] ?? voice.sound.volume
            if let changed, changed["playbackmode"] ?? changed["mintime"] ?? changed["maxtime"] != nil {
                var pause = 1.0...5.0
                if case .sometimes(let own) = voice.sound.mode { pause = own }
                let name = changed["playbackmode"] ?? (voice.sound.mode == .once ? "single" : voice.sound.mode == .forever ? "loop" : "random")
                voice.mode = SceneEngine.Sound.mode(name, from: SceneEngineValue.number(changed["mintime"]) ?? pause.lowerBound, to: SceneEngineValue.number(changed["maxtime"]) ?? pause.upperBound)
            }
            voice.update(isAllowed: audioEnabled && !suspended && !closed, volume: audioVolume * own * own)
        }
    }

    func setPlaybackSuspended(_ value: Bool) {
        guard !closed, suspended != value else { return }
        suspended = value
        // One that is made ready behind another still has to set itself up.
        if !isStarting { session?.setSuspended(value) }
        updateAudio()
        if !value, pictures > 1 { pace = 0.1; ticks.rate = speed * pace }
        if value { ticks.suspend(); releaseInputs(); runner?.suspend() } else { ticks.resume(); acquireInputs() }
    }

    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) {
        if let ready { completion(ready) } else if !closed { waiters.append(completion) }
    }

    func prepareForClose() {
        closed = true
        loading?.cancel()
        waiters = []
        ticks.invalidate()
        session?.close()
        releaseInputs()
        for voice in voices { voice.close() }
        voices = []
        runner = nil
    }
}
