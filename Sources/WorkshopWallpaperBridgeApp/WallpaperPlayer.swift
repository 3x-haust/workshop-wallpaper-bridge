import AppKit
import WorkshopWallpaperCore

enum WallpaperPlaybackEvent: Equatable {
    case ready(assetID: String)
    case failed(assetID: String, message: String)
}

@MainActor
final class WallpaperPlayer {
    static let shared = WallpaperPlayer()

    private lazy var sessions: DisplayPlaybackSessions = {
        let sessions = DisplayPlaybackSessions { [makeWindow] asset, display, mode, audio, volume in
            guard let entrypoint = asset.entrypoint else { throw PlaybackError.missingEntrypoint }
            let make = { frame in try self.makeWindow(asset, URL(filePath: entrypoint), frame, mode, audio, volume) }
            return display.parts.isEmpty ? try make(display.frame) : try JoinedWallpaperWindow(display, make: make)
        }
        sessions.playbackStatusHandler = { [weak self] event in
            guard let self else { return }
            if case .ready = event { self.followRules() }
            self.playbackStatusHandler?(event)
        }
        return sessions
    }()
    private var windows: [any DisplayWallpaperWindow] { Array(sessions.windows.values) }
    private let connectedDisplays: () -> [WallpaperDisplay]
    private let makeWindow: (WallpaperAsset, URL, CGRect, WallpaperDisplayMode, Bool, Double) throws -> any WallpaperWindowControlling
    private var playbackStatusHandler: ((WallpaperPlaybackEvent) -> Void)?
    var errorHandler: ((String) -> Void)?
    private(set) var rules = PlaybackRules()
    /// Told about the rules that show something else now, whenever that changes.
    var ruleLoadHandler: (([AppRule]) -> Void)?
    /// Nothing until the rules were looked at once.
    private var loadingRules: [AppRule]?
    private var isStoppedByHand = false
    private let isSimulated: Bool
    /// Such rules matter even while nothing plays.
    private var watchesApps: Bool { rules.apps.contains { $0.action.needsTarget } }
    private let look: (@MainActor ([WallpaperDisplay], PlaybackRules) -> DesktopSituation)?

    func setPlaybackStatusHandler(_ handler: @escaping (WallpaperPlaybackEvent) -> Void) {
        playbackStatusHandler = handler
    }
    private var visibilityTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var systemSleeping = false
    private var screensSleeping = false
    private var pendingSceneRefresh: DispatchWorkItem?

    init(
        screenFrames: (() -> [CGRect])? = nil,
        makeWindow: @escaping (WallpaperAsset, URL, CGRect, WallpaperDisplayMode, Bool, Double) throws -> any WallpaperWindowControlling = {
            try WallpaperWindow(asset: $0, url: $1, frame: $2, displayMode: $3, audioEnabled: $4, audioVolume: $5)
        },
        look: (@MainActor ([WallpaperDisplay], PlaybackRules) -> DesktopSituation)? = nil
    ) {
        if let screenFrames {
            connectedDisplays = {
                screenFrames().enumerated().map { index, frame in
                    WallpaperDisplay(id: "screen-\(index)", name: "Display \(index + 1)",
                                     frame: frame, scale: 1, isPrimary: index == 0)
                }
            }
        } else {
            connectedDisplays = { WallpaperDisplay.connected() }
        }
        self.makeWindow = makeWindow
        isSimulated = screenFrames != nil
        self.look = look
    }

    func play(
        asset: WallpaperAsset,
        displayMode: WallpaperDisplayMode = .fit,
        audioEnabled: Bool? = nil,
        audioVolume: Double? = nil
    ) throws {
        try play(asset: asset, on: Set(connectedDisplays().map(\.id)), displayMode: displayMode,
                 audioEnabled: audioEnabled, audioVolume: audioVolume)
    }

    func play(
        asset: WallpaperAsset, on displayIDs: Set<String>, displayMode: WallpaperDisplayMode,
        audioEnabled: Bool?, audioVolume: Double?
    ) throws {
        try play(asset: asset, on: displayIDs,
                 displayMode: displayMode, audioEnabled: audioEnabled, audioVolume: audioVolume,
                 completion: { _ in })
    }

    func play(
        asset: WallpaperAsset, on displayIDs: Set<String>, displayMode: WallpaperDisplayMode,
        audioEnabled: Bool?, audioVolume: Double?,
        completion: @escaping (Result<Set<String>, Error>) -> Void
    ) throws {
        report(sessions.reconcile(connectedDisplays()))
        try sessions.play(asset: asset, on: displayIDs, mode: displayMode,
                          audioEnabled: audioEnabled, audioVolume: audioVolume, completion: completion)
        startLifecycleObservers()
        startVisibilityTimer()
        listen()
        followRules()
    }

    func cancelPendingPlayback() {
        cancelPendingPlayback(on: sessions.pendingDisplayIDs)
    }

    func cancelPendingPlayback(on displayIDs: Set<String>) {
        sessions.cancelPendingPlayback(on: displayIDs)
    }

    func setPaused(_ paused: Bool) { sessions.setPaused(paused) }

    func picture(on displayID: String) async -> CGImage? { await sessions.windows[displayID]?.picture() }

    func setMuted(_ displayIDs: Set<String>) { sessions.setMuted(displayIDs) }

    /// After the displays were cut up or joined differently.
    func rearrangeDisplays() { reopenAfterScreenFrameChange() }

    var pausedDisplayIDs: Set<String> { sessions.suspendedDisplayIDs }

    func setNextTransition(_ transition: WallpaperTransition, duration: TimeInterval, on displayIDs: Set<String>) {
        sessions.setNextTransition(transition, duration: duration, on: displayIDs)
    }

    /// Raises current and future wallpaper windows over desktop icons and widgets.
    func setCoversDesktopItems(_ covers: Bool) {
        sessions.coversDesktopItems = covers
        sessions.applySettings()
    }

    var drawnDisplayIDs: Set<String> {
        Set(sessions.windows.keys).union(sessions.pendingDisplayIDs)
    }

    /// Applies mute/volume without recreating windows or restarting playback.
    func setAudioSettings(enabled: Bool, volume: Double) {
        sessions.setAudioSettings(enabled: enabled, volume: volume)
    }

    func setAdjustments(_ adjustments: WallpaperAdjustments, for asset: WallpaperAsset) {
        let previous = sessions.adjustments[asset.id]?.properties ?? [:]
        WallpaperPropertyOverrides.shared.set(adjustments.properties, projectDirectory: asset.projectDirectory)
        sessions.setAdjustments(adjustments, assetID: asset.id)
        // Web wallpapers and scenes of the built-in engine take new values while running; any other scene is loaded again with them.
        guard asset.kind == .scene, previous != adjustments.properties, isPlaying(assetID: asset.id), !sessions.followsProperties(assetID: asset.id) else { return }
        reloadSceneSoon(asset)
    }

    func reloadSceneSoon(_ asset: WallpaperAsset) {
        pendingSceneRefresh?.cancel()
        let refresh = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refreshIfNeeded(afterSceneVideoRenderFor: asset.id) }
        }
        pendingSceneRefresh = refresh
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: refresh)
    }

    func setDisplayMode(_ displayMode: WallpaperDisplayMode) {
        setDisplayMode(displayMode, on: Set(sessions.assignments.keys).union(sessions.pendingDisplayIDs))
    }

    func setDisplayMode(_ mode: WallpaperDisplayMode, on displayIDs: Set<String>) {
        sessions.setMode(mode, on: displayIDs)
    }

    func setStopped(_ stopped: Bool) {
        isStoppedByHand = stopped
        followRules()
    }

    func reloadScenes() {
        for id in Set(sessions.assignments.values.filter { $0.asset.kind == .scene }.map(\.asset.id)) { report(sessions.refreshScene(assetID: id)) }
    }

    func setPlaybackRules(_ rules: PlaybackRules) {
        guard self.rules != rules else { return }
        self.rules = rules
        if watchesApps { startLifecycleObservers(); startVisibilityTimer() }
        listen()
        followRules()
    }

    /// Called once a scene->video render finishes so the newly cached video
    /// swaps in for the still-live native scene fallback.
    func isPlaying(assetID: String) -> Bool {
        sessions.assignments.values.contains { $0.asset.id == assetID }
    }

    func refreshIfNeeded(afterSceneVideoRenderFor assetId: String) {
        report(sessions.refreshScene(assetID: assetId))
    }

    func restoreVisibleWindowsAfterAppWindowChange() {
        followRules()
        guard !sessions.sleeping else {
            return
        }
        reassertWallpaperWindowOrder()
    }

    func stop() {
        SceneWallpaperContentFactory.invalidateBackgroundRefresh()
        sessions.stop(on: Set(sessions.assignments.keys).union(sessions.pendingDisplayIDs))
        systemSleeping = false
        screensSleeping = false
        sessions.setSleeping(false)
        listen()
        guard !watchesApps else { return }
        stopVisibilityTimer()
        stopLifecycleObservers()
    }

    func stop(on displayIDs: Set<String>) {
        sessions.stop(on: displayIDs)
        if sessions.assignments.isEmpty && sessions.pendingDisplayIDs.isEmpty { stop() }
    }

    private func report(_ errors: [String]) {
        if !errors.isEmpty { errorHandler?(errors.joined(separator: "\n")) }
    }

    private func startVisibilityTimer() {
        stopVisibilityTimer()
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.followRules()
            }
        }
        if let visibilityTimer {
            RunLoop.main.add(visibilityTimer, forMode: .common)
        }
    }

    private func stopVisibilityTimer() {
        visibilityTimer?.invalidate()
        visibilityTimer = nil
    }

    /// Only while there is something the rules could change.
    private func listen() { if !isSimulated { DesktopObserver.listen(rules.listens && (watchesApps || !sessions.assignments.isEmpty)) } }

    private func followRules() {
        let isAsleep = systemSleeping || screensSleeping
        // A sleeping Mac draws nothing, whatever the rule says.
        sessions.setSleeping(systemSleeping || (isAsleep && rules.asleep != .run))
        guard !isAsleep else {
            if rules.asleep == .stop { sessions.setStopped(Set(sessions.displays.map(\.id))) }
            return
        }
        let displays = sessions.displays.isEmpty ? connectedDisplays() : sessions.displays
        // Made-up displays have none of the windows of the real ones.
        let situation = look?(displays, rules)
            ?? (isSimulated ? DesktopSituation() : DesktopObserver.look(displays, for: rules, hearsItself: sessions.playsWebSound))
        let verdict = PlaybackVerdict(rules, situation)
        sessions.setMutedByRule(verdict.isMuted)
        sessions.setCovered(verdict.paused)
        report(sessions.setStopped(isStoppedByHand ? Set(displays.map(\.id)) : verdict.stopped))
        guard loadingRules != verdict.loads else { return }
        loadingRules = verdict.loads
        ruleLoadHandler?(verdict.loads)
    }

    private func startLifecycleObservers() {
        guard workspaceObservers.isEmpty else {
            return
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.systemSleeping = true
                    self?.followRules()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.systemSleeping = false
                    self?.reopenAfterWake()
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.screensSleeping = true
                    self?.followRules()
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.screensSleeping = false
                    self?.reopenAfterWake()
                }
            },
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleWallpaperWindowOrderReassertion() }
            },
            center.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleWallpaperWindowOrderReassertion() }
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.reopenAfterScreenFrameChange() }
            }
        ]
    }

    private func stopLifecycleObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { observer in
            center.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        workspaceObservers = []
    }

    func reopenAfterWake() {
        report(sessions.reconcile(connectedDisplays()))
        followRules()
        reassertWallpaperWindowOrder()
    }

    private func reopenAfterScreenFrameChange() {
        report(sessions.reconcile(connectedDisplays()))
        followRules()
        reassertWallpaperWindowOrder()
    }

    private func reassertWallpaperWindowOrder() {
        windows.forEach { $0.reassertDesktopOrder() }
    }

    private func scheduleWallpaperWindowOrderReassertion() {
        followRules()
        reassertWallpaperWindowOrder()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            Task { @MainActor in
                self?.followRules()
                self?.reassertWallpaperWindowOrder()
            }
        }
    }
}

enum WallpaperScreenFrames {
    static func wallpaperFrames(for screens: [NSScreen]) -> [CGRect] {
        screens.map { wallpaperFrame(screenFrame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    static func wallpaperFrame(screenFrame: CGRect, visibleFrame _: CGRect) -> CGRect {
        screenFrame
    }

    static func shouldReopenWindows(previous: [CGRect], current: [CGRect]) -> Bool {
        normalized(previous) != normalized(current)
    }

    private static func normalized(_ frames: [CGRect]) -> [CGRect] {
        frames.sorted { lhs, rhs in
            if lhs.minX != rhs.minX { return lhs.minX < rhs.minX }
            if lhs.minY != rhs.minY { return lhs.minY < rhs.minY }
            if lhs.width != rhs.width { return lhs.width < rhs.width }
            return lhs.height < rhs.height
        }
    }
}

extension NSView {
    /// The pointer in this view's coordinates, on the side where a mirrored wallpaper shows it. Nil without a window.
    var pointerLocation: CGPoint? {
        guard let window else { return nil }
        var point = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        if let window = window as? DesktopWallpaperWindow, window.isMirrored { point.x = window.mirrored(point.x) }
        return convert(point, from: nil)
    }
}

@MainActor
final class DesktopWallpaperWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// The wallpaper is drawn mirrored, so clicks have to land on the mirrored side too.
    var isMirrored = false
    /// Where the whole picture lies when this window shows a part of it.
    var canvas: CGRect?

    func mirrored(_ x: CGFloat) -> CGFloat { canvas.map { $0.minX + $0.maxX - x } ?? frame.width - x }

    /// Clicks on the desktop above the wallpaper are passed on to it.
    var receivesDesktopClicks = false {
        didSet { if receivesDesktopClicks { DesktopPointer.shared.add(self) } else { DesktopPointer.shared.remove(self) } }
    }
    private(set) var isPressedThroughDesktop = false
    private weak var pressedView: NSView?

    /// Goes straight to the view: the window itself stays out of the way of Finder's desktop.
    func receiveDesktopEvent(_ type: NSEvent.EventType, at screenPoint: CGPoint, clicks: Int) {
        guard receivesDesktopClicks, let contentView,
              let original = NSEvent.mouseEvent(
                with: type, location: convertPoint(fromScreen: screenPoint), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: max(1, clicks), pressure: type == .leftMouseUp ? 0 : 1) else { return }
        let event = isMirrored ? mirrored(original) : original
        switch type {
        case .leftMouseDown:
            pressedView = contentView.hitTest(contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
            isPressedThroughDesktop = pressedView != nil
            // A control waits for the button to be released in its own event loop, which never sees these copies.
            if !(pressedView is NSControl) { pressedView?.mouseDown(with: event) }
        case .leftMouseDragged:
            if !(pressedView is NSControl) { pressedView?.mouseDragged(with: event) }
        default:
            if let control = pressedView as? NSControl {
                if control.bounds.contains(control.convert(event.locationInWindow, from: nil)) { control.performClick(nil) }
            } else { pressedView?.mouseUp(with: event) }
            pressedView = nil; isPressedThroughDesktop = false
        }
    }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(isMirrored ? mirrored(event) : event)
    }

    private func mirrored(_ event: NSEvent) -> NSEvent {
        guard [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .mouseMoved]
            .contains(event.type) else { return event }
        return NSEvent.mouseEvent(
            with: event.type, location: NSPoint(x: mirrored(event.locationInWindow.x), y: event.locationInWindow.y),
            modifierFlags: event.modifierFlags, timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            eventNumber: event.eventNumber, clickCount: event.type == .mouseMoved ? 0 : event.clickCount, pressure: event.pressure
        ) ?? event
    }

    func setCoversDesktopItems(_ covers: Bool) { level = WallpaperWindowLevel.level(coversDesktopItems: covers) }
}

@MainActor
enum WallpaperInteraction {
    static func supports(_ content: NSView) -> Bool {
        content is SceneWallpaperView || content is RestrictedWebWallpaperView || content is MediaSceneWallpaperView
    }
}

@MainActor
private final class WallpaperWindow: DisplayWallpaperWindow {
    private let window: DesktopWallpaperWindow
    private let content: NSView
    private let container: WallpaperAdjustmentView
    private let isSceneVideo: Bool
    private var stage: WallpaperTransitionStage?

    init(asset: WallpaperAsset,
        url: URL,
        frame: CGRect,
        displayMode: WallpaperDisplayMode,
        audioEnabled: Bool = false,
        audioVolume: Double = 0.5
    ) throws {
        content = try Self.makeContentView(
            asset: asset,
            url: url,
            frame: frame,
            displayMode: displayMode,
            // Preparation may start decoding, but must not overlap audible playback.
            audioEnabled: false,
            audioVolume: audioVolume
        )
        container = WallpaperAdjustmentView(content: content)
        isSceneVideo = asset.kind == .scene && content is VideoWallpaperView
        window = DesktopWallpaperWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = WallpaperWindowLevel.desktopWallpaper
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        window.ignoresMouseEvents = true
        window.canHide = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.isExcludedFromWindowsMenu = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = container
        window.receivesDesktopClicks = WallpaperInteraction.supports(content)
        (content as? PausableWallpaperContent)?.setPlaybackSuspended(true)
    }

    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) {
        if let preparing = content as? WallpaperContentPreparing {
            preparing.whenReady(completion)
        } else {
            completion(.success(()))
        }
    }

    func updateDisplay(_ display: WallpaperDisplay) {
        window.setFrame(display.frame, display: true)
        if let canvas = display.canvas {
            if window.contentView === container {
                let part = NSView(frame: CGRect(origin: .zero, size: display.frame.size))
                part.wantsLayer = true
                part.clipsToBounds = true
                window.contentView = part
                part.addSubview(container)
            }
            container.frame = canvas.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            window.canvas = container.frame
        } else {
            container.frame = WallpaperContentLayout.contentFrame(for: display.frame)
        }
        content.frame = container.bounds
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
    }

    func picture() async -> CGImage? {
        guard window.isVisible else { return nil }
        return await DesktopPicture.film(windowNumber: window.windowNumber, size: window.frame.size, scale: window.backingScaleFactor)
    }

    func show() {
        guard !window.isVisible else {
            return
        }
        window.orderFrontRegardless()
    }

    func show(over previous: any DisplayWallpaperWindow, with transition: WallpaperTransition, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        guard let previous = previous as? WallpaperWindow else { show(); completion(); return }
        // A passage that is still running ends here, with its new wallpaper as the old one of this passage.
        previous.stage?.finish()
        stage = WallpaperTransitionStage(transition, from: previous.window, to: window, duration: duration) { [weak self] in
            self?.stage = nil
            completion()
        }
    }

    func reassertDesktopOrder() {
        if let stage { stage.bringToFront() } else { window.orderFrontRegardless() }
    }

    func close() {
        stage?.finish()
        window.receivesDesktopClicks = false
        (content as? WallpaperContentLifecycle)?.prepareForClose()
        window.contentView = nil
        window.close()
    }

    func setSuspended(_ suspended: Bool) {
        (content as? PausableWallpaperContent)?.setPlaybackSuspended(suspended)
    }

    func setDisplayMode(_ displayMode: WallpaperDisplayMode) {
        (content as? DisplayModeUpdatableContent)?.setDisplayMode(isSceneVideo && displayMode != .free ? .fill : displayMode)
    }

    var followsProperties: Bool { content is LiveSceneWallpaperView }

    func setAdjustments(_ adjustments: WallpaperAdjustments) {
        window.isMirrored = adjustments.isFlipped
        container.apply(adjustments)
    }

    func setCoversDesktopItems(_ covers: Bool) {
        window.setCoversDesktopItems(covers)
        stage?.setLevel(window.level)
    }

    func setAudio(enabled: Bool, volume: Double) {
        (content as? AudioControllableWallpaperContent)?.setAudioEnabled(enabled, volume: volume)
    }

    private static func makeContentView(
        asset: WallpaperAsset,
        url: URL,
        frame: CGRect,
        displayMode: WallpaperDisplayMode,
        audioEnabled: Bool = false,
        audioVolume: Double = 0.5
    ) throws -> NSView {
        let contentFrame = WallpaperContentLayout.contentFrame(for: frame)
        switch asset.kind {
        case .video:
            let fallbackImageURL = try? StillWallpaperImageProvider().stillImageURL(for: asset)
            return VideoWallpaperView(
                url: url,
                fallbackImageURL: fallbackImageURL,
                frame: contentFrame,
                displayMode: displayMode,
                audioEnabled: audioEnabled,
                audioVolume: audioVolume,
                assetID: asset.id
            )
        case .web:
            return RestrictedWebWallpaperView(
                url: url,
                readAccessURL: URL(filePath: asset.projectDirectory),
                frame: contentFrame,
                storage: SceneWallpaperContentFactory.displayUUID(of: frame)
            )
        case .image:
            guard let image = NSImage(contentsOf: url) else {
                throw PlaybackError.invalidImage
            }
            return ImageWallpaperView(image: image, frame: contentFrame, displayMode: displayMode)
        case .scene:
            let previewURL = asset.thumbnail.map { URL(filePath: $0) }
            return try SceneWallpaperContentFactory.makeSceneContentView(
                asset: asset,
                url: url,
                previewURL: previewURL,
                frame: contentFrame,
                displayMode: displayMode,
                audioEnabled: audioEnabled,
                audioVolume: audioVolume
            )
        case .unknown:
            throw PlaybackError.notPlayable(asset.kind.rawValue)
        }
    }
}

@MainActor
enum SceneWallpaperContentFactory {
    static var prefersLivePlayback = true
    static var lastDiagnostic: String?
    static var statusHandler: ((String) -> Void)?
    /// Progress of a scene's recording, or nil once it has ended.
    static var renderProgressHandler: ((_ assetID: String, _ progress: Double?) -> Void)?
    static var renderFailureHandler: ((Error) -> Void)?
    /// Invoked with the asset id once a scene's video render finishes
    /// (successfully), after `WallpaperPlayer` has requested preparation of
    /// the freshly cached video. Playback readiness is reported separately. Lets callers also
    /// refresh anything else derived from "does this scene have a cached
    /// video yet" (the lock screen animation configuration) without this
    /// factory needing to know about that dependency directly.
    static var sceneVideoRenderCompletionHandler: ((String) -> Void)?
    private enum PlaybackPlan {
        case engine(assets: URL)
        case native(SceneRenderPlan?)
        case media(SceneMediaOverlayPlan)
        case video
    }

    private static func properties(of asset: WallpaperAsset) -> [String: WallpaperPropertyValue] {
        WallpaperPropertyOverrides.shared.properties(projectDirectory: URL(filePath: asset.projectDirectory))
    }

    /// The recording of the whole scene with its current properties.
    private static func videoCacheID(of asset: WallpaperAsset) -> String { asset.id + properties(of: asset).cacheSuffix }

    /// Preparation and window creation must agree about live layers and cache identity.
    private static func playbackPlan(asset: WallpaperAsset, url: URL) -> PlaybackPlan {
        guard SceneEngineRendererConfiguration.isScenePackage(url, inside: asset.projectDirectory) else {
            return .native(nil)
        }
        if prefersLivePlayback, usesBuiltInEngine, let assets = SceneEngineRendererConfiguration.assetsDirectoryURL(),
           !engineFailures.contains(engineKey(asset, url)) {
            return .engine(assets: assets)
        }
        // The renderer applies changed properties to every part of a scene; live playback covers only some.
        let hasChangedProperties = !properties(of: asset).isEmpty
        if prefersLivePlayback, !hasChangedProperties {
            let builder = SceneRenderPlanBuilder()
            if let layout = try? builder.buildLayout(url: url), layout.canPreferLivePlayback,
               let decoded = try? builder.build(url: url), decoded.canPreferLivePlayback {
                return .native(decoded)
            }
            if let media = try? SceneMediaOverlayPlan.build(url: url) { return .media(media) }
        }
        return .video
    }

    /// The built-in engine draws scenes itself; the separate renderer remains for scenes it cannot draw.
    static var usesBuiltInEngine = true
    /// Scenes, by file and settings, the built-in engine has given up on in this run of the app.
    private static var engineFailures: Set<String> = []
    /// An engine loaded while preparing a wallpaper, kept for the moment it is shown.
    private static var preparedEngine: (key: String, runner: SceneEngineRunner)?

    private static func engineKey(_ asset: WallpaperAsset, _ url: URL) -> String {
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(asset.id)|\(changed)|\(RenderQuality.current.sceneKey)|\(properties(of: asset).cacheSuffix)"
    }

    static func playsWithBuiltInEngine(_ asset: WallpaperAsset) -> Bool {
        guard prefersLivePlayback, usesBuiltInEngine, asset.kind == .scene, let entrypoint = asset.entrypoint else { return false }
        let url = URL(filePath: entrypoint)
        return SceneEngineRendererConfiguration.isScenePackage(url, inside: asset.projectDirectory)
            && SceneEngineRendererConfiguration.assetsDirectoryURL() != nil && !engineFailures.contains(engineKey(asset, url))
    }

    /// Recordings that run or have failed in this run of the app.
    private static var recordings: Set<String> = []

    /// Makes the film that the lock screen and the system wallpaper need for a scene the built-in engine plays.
    static func recordForSystemIfNeeded(_ asset: WallpaperAsset) {
        guard playsWithBuiltInEngine(asset), let entrypoint = asset.entrypoint, let assets = SceneEngineRendererConfiguration.assetsDirectoryURL() else { return }
        let url = URL(filePath: entrypoint), key = engineKey(asset, url), suffix = properties(of: asset).cacheSuffix
        let output = SceneVideoCache.cachedVideoURL(assetId: SceneVideoCache.engineRecordingID(assetID: asset.id, propertySuffix: suffix))
        guard !SceneVideoCache.isFresh(cacheURL: output, sourceURL: url),
              SceneVideoCache.freshCachedVideoURL(assetId: asset.id + suffix, sourceURL: url) == nil,
              recordings.insert(key).inserted else { return }
        Task {
            do {
                try await SceneEngineRecorder.record(sceneURL: url, assetsDirectory: assets, projectDirectory: URL(filePath: asset.projectDirectory), to: output)
                recordings.remove(key)
                SceneVideoCache.removeOldEngineRecordings(assetID: asset.id, keeping: output)
                sceneVideoRenderCompletionHandler?(asset.id)
            } catch {
                lastDiagnostic = "scene recording: \(error.localizedDescription)"
            }
        }
    }

    private static func loadEngine(asset: WallpaperAsset, url: URL, assets: URL, frame: CGRect) async throws -> SceneEngineRunner {
        let key = engineKey(asset, url)
        if let prepared = preparedEngine, prepared.key == key {
            preparedEngine = nil
            return prepared.runner
        }
        let scale = NSScreen.screens.first { $0.frame.size == frame.size }?.backingScaleFactor ?? 2
        return try await SceneEngineRunner.load(
            sceneURL: url, assetsDirectory: assets, projectDirectory: URL(filePath: asset.projectDirectory),
            maximumSize: CGSize(width: max(1, frame.width * scale), height: max(1, frame.height * scale)))
    }

    /// The display a wallpaper is made for.
    static func displayUUID(of frame: CGRect) -> UUID? {
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }.flatMap(SystemWallpaperMode.displayID(for:)).flatMap(UUID.init(uuidString:))
    }

    private static func makeEngineView(asset: WallpaperAsset, url: URL, assets: URL, previewURL: URL?, frame: CGRect,
                                       displayMode: WallpaperDisplayMode, audioEnabled: Bool, audioVolume: Double) -> NSView {
        lastDiagnostic = "built-in scene engine"
        let key = engineKey(asset, url)
        return LiveSceneWallpaperView(frame: frame, previewURL: previewURL, displayMode: displayMode, audioEnabled: audioEnabled, audioVolume: audioVolume,
                                      storage: SceneScriptStorage(project: URL(filePath: asset.projectDirectory), display: displayUUID(of: frame)),
                                      settings: { SceneScriptSession.projectProperties(at: URL(filePath: asset.projectDirectory)) },
                                      reload: { WallpaperPlayer.shared.reloadSceneSoon(asset) },
                                      openShortcut: { name in SceneScriptSession.shortcut(name, at: URL(filePath: asset.projectDirectory)).map { _ = NSWorkspace.shared.open($0.url) } }) {
            let runner = try await loadEngine(asset: asset, url: url, assets: assets, frame: frame)
            if !runner.description.issues.isEmpty { lastDiagnostic = runner.description.issues.joined(separator: "\n") }
            return runner
        } failed: { error in
            // The next attempt goes to the separate renderer.
            engineFailures.insert(key)
            lastDiagnostic = "built-in scene engine: \(error.localizedDescription)"
            if (try? renderingTools()) == nil { renderFailureHandler?(error) }
            WallpaperPlayer.shared.refreshIfNeeded(afterSceneVideoRenderFor: asset.id)
        }
    }

    static var renderingTools: () throws -> (renderer: URL, assets: URL, ffmpeg: String) = {
        guard let renderer = SceneEngineRendererConfiguration.executableURL(),
              let assets = SceneEngineRendererConfiguration.assetsDirectoryURL(),
              let ffmpeg = VideoConverter().ffmpegPath() else {
            throw ScenePreparationError.unavailable(missingRenderingComponentDescription())
        }
        return (renderer, assets, ffmpeg)
    }

    /// Only this boundary starts external processes; tests supply a controlled renderer.
    static var renderVideo: @MainActor (SceneVideoRenderConfiguration, String, @escaping @MainActor (Double) -> Void) async throws -> URL = { configuration, ffmpeg, progress in
        try await Task.detached(priority: .utility) {
            try SceneVideoRenderer.render(configuration: configuration, ffmpegPath: ffmpeg) { value in
                Task { @MainActor in progress(value) }
            }
        }.value
    }

    @MainActor
    private final class RenderJob {
        let assetID: String
        var refreshPlayback: Bool
        /// The scene's settings changed while this was rendering.
        var isOutdated = false
        var progress = 0.0
        var result: Result<URL, Error>?
        var waiters: [UUID: (continuation: CheckedContinuation<URL, Error>, progress: @MainActor (Double) -> Void)] = [:]

        init(assetID: String, refreshPlayback: Bool) {
            self.assetID = assetID
            self.refreshPlayback = refreshPlayback
        }
    }
    // A cancelled waiter never releases this cache-write slot. The blocking external
    // renderer owns it until it exits, so a retry cannot race its final cache move.
    private static var renderJobs: [URL: RenderJob] = [:]

    static func isRendering(assetID: String) -> Bool {
        renderJobs.values.contains { $0.assetID == assetID }
    }

    static func invalidateBackgroundRefresh() {
        for job in renderJobs.values { job.refreshPlayback = false }
    }

    static func cancelWorkshopPreparations() {
        for job in renderJobs.values {
            let waiters = job.waiters.values
            job.waiters.removeAll()
            for waiter in waiters { waiter.continuation.resume(throwing: CancellationError()) }
        }
    }

    static func prepare(
        asset: WallpaperAsset,
        frame: CGRect,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        guard asset.supportStatus == .playable else { throw PlaybackError.notPlayable(asset.supportStatus.rawValue) }
        guard let entrypoint = asset.entrypoint else { throw PlaybackError.missingEntrypoint }
        progress(0)
        guard asset.kind == .scene else { progress(1); return }
        let url = URL(filePath: entrypoint)
        let cacheID: String
        let excludedIDs: [Int]
        let logicalSize: CGSize
        var chosen = playbackPlan(asset: asset, url: url)
        if case .engine(let assets) = chosen {
            do {
                let runner = try await loadEngine(asset: asset, url: url, assets: assets, frame: frame)
                try Task.checkCancellation()
                preparedEngine = (engineKey(asset, url), runner)
                // Nobody may come for it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { if preparedEngine?.runner === runner { preparedEngine = nil } }
                progress(1)
                return
            } catch let error where !(error is CancellationError) {
                engineFailures.insert(engineKey(asset, url))
                chosen = playbackPlan(asset: asset, url: url)
            }
        }
        switch chosen {
        case .engine: throw ScenePreparationError.incomplete
        case .native(let decoded):
            let plan = try decoded ?? SceneRenderPlanBuilder().build(url: url)
            guard plan.nativePlaybackIssues.isEmpty, plan.omittedLayerCount == 0 else {
                throw ScenePreparationError.incomplete
            }
            progress(1)
            return
        case .media(let plan):
            cacheID = asset.id + plan.cacheSuffix
            excludedIDs = plan.excludedIDs
            logicalSize = plan.canvas
        case .video:
            cacheID = videoCacheID(of: asset)
            excludedIDs = []
            let canvas = try SceneRenderPlanBuilder().canvasSize(url: url)
            logicalSize = CGSize(width: canvas.width, height: canvas.height)
        }
        if SceneVideoCache.freshCachedVideoURL(assetId: cacheID, sourceURL: url) != nil {
            progress(1)
            return
        }
        let key = SceneVideoCache.cachedVideoURL(assetId: cacheID).standardizedFileURL
        let job: RenderJob
        if let running = renderJobs[key] {
            job = running
        } else {
            let tools = try renderingTools()
            let configuration = SceneVideoRenderConfiguration(
                assetId: cacheID,
                projectDirectory: URL(filePath: asset.projectDirectory).standardizedFileURL,
                assetsDirectory: tools.assets,
                rendererURL: tools.renderer,
                size: SceneVideoRecordSize.clampedRecordSize(forLogicalSize: logicalSize),
                sceneURL: url,
                excludedObjectIDs: excludedIDs,
                properties: properties(of: asset)
            )
            job = startRender(configuration: configuration, ffmpegPath: tools.ffmpeg,
                              assetID: asset.id, refreshPlayback: false)
        }
        _ = try await waitForRender(job, progress: progress)
        try Task.checkCancellation()
        guard SceneVideoCache.freshCachedVideoURL(assetId: cacheID, sourceURL: url) != nil else {
            throw ScenePreparationError.incomplete
        }
        progress(1)
    }

    private static func waitForRender(_ job: RenderJob, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if let result = job.result { continuation.resume(with: result); return }
                job.waiters[waiterID] = (continuation, progress)
                progress(job.progress)
            }
        } onCancel: {
            Task { @MainActor in
                job.waiters.removeValue(forKey: waiterID)?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    private static func startRender(
        configuration: SceneVideoRenderConfiguration, ffmpegPath: String,
        assetID: String, refreshPlayback: Bool
    ) -> RenderJob {
        let key = SceneVideoCache.cachedVideoURL(assetId: configuration.assetId).standardizedFileURL
        if let existing = renderJobs[key] {
            existing.refreshPlayback = existing.refreshPlayback || refreshPlayback
            return existing
        }
        let job = RenderJob(assetID: assetID, refreshPlayback: refreshPlayback)
        renderJobs[key] = job
        let render = renderVideo
        Task {
            let result: Result<URL, Error>
            do {
                let output = try await render(configuration, ffmpegPath) { value in
                    guard job.result == nil, value.isFinite else { return }
                    // The renderer reports recording progress before encoding and muxing.
                    // Reserve completion for the committed, fresh cache, not its last frame.
                    job.progress = max(job.progress, min(0.95, max(0, value) * 0.95))
                    for waiter in job.waiters.values { waiter.progress(job.progress) }
                    if job.refreshPlayback { renderProgressHandler?(assetID, job.progress) }
                }
                result = .success(output)
            } catch {
                result = .failure(error)
            }
            job.result = result
            renderJobs.removeValue(forKey: key)
            renderProgressHandler?(assetID, nil)
            let waiters = job.waiters.values
            job.waiters.removeAll()
            for waiter in waiters { waiter.continuation.resume(with: result) }
            if case .success = result {
                // The previous recording may still be on screen until the new one takes over.
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { SceneVideoCache.removeOldPropertyVideos(assetID: assetID) }
            }
            guard job.refreshPlayback else { return }
            switch result {
            case .success:
                WallpaperPlayer.shared.refreshIfNeeded(afterSceneVideoRenderFor: assetID)
                sceneVideoRenderCompletionHandler?(assetID)
            case .failure(let error):
                lastDiagnostic = "scene video render failed: \(error.localizedDescription)"
                if WallpaperPlayer.shared.isPlaying(assetID: assetID) {
                    renderFailureHandler?(error)
                }
                if job.isOutdated { WallpaperPlayer.shared.refreshIfNeeded(afterSceneVideoRenderFor: assetID) }
            }
        }
        return job
    }

    static func makeSceneContentView(
        asset: WallpaperAsset,
        url: URL,
        previewURL: URL? = nil,
        frame: CGRect,
        displayMode: WallpaperDisplayMode,
        audioEnabled: Bool = false,
        audioVolume: Double = 0.5
    ) throws -> NSView {
        lastDiagnostic = nil
        let plan = playbackPlan(asset: asset, url: url)
        if case .engine(let assets) = plan {
            return makeEngineView(asset: asset, url: url, assets: assets, previewURL: previewURL, frame: frame,
                                  displayMode: displayMode, audioEnabled: audioEnabled, audioVolume: audioVolume)
        }
        if case .native(let decoded) = plan {
            if decoded != nil { lastDiagnostic = "live SceneScript playback" }
            return try SceneWallpaperView(url: url, previewURL: previewURL, frame: frame,
                                          displayMode: displayMode, decodedPlan: decoded)
        }
        if case .media(let mediaPlan) = plan {
            let cacheID = asset.id + mediaPlan.cacheSuffix
            if let video = SceneVideoCache.freshCachedVideoURL(assetId: cacheID, sourceURL: url) {
                lastDiagnostic = "live media scene playback"
                return MediaSceneWallpaperView(videoURL: video, previewURL: previewURL, plan: mediaPlan,
                    frame: frame, audioEnabled: audioEnabled, audioVolume: audioVolume)
            }
            if let tools = try? renderingTools() {
                scheduleSceneVideoRender(asset: asset, sceneURL: url, rendererURL: tools.renderer,
                    assetsDirectory: tools.assets, ffmpegPath: tools.ffmpeg, frame: frame,
                    cacheAssetID: cacheID, excludedObjectIDs: mediaPlan.excludedIDs,
                    recordingCanvas: mediaPlan.canvas)
            }
            // Until the background with these exact exclusions is ready, keep
            // the old whole-scene video. Never stack live layers over baked ones.
            let previous = SceneVideoCache.freshCachedVideoURL(assetId: asset.id, sourceURL: url)
                ?? SceneVideoCache.previousCompatibleCachedVideoURL(assetId: asset.id, sourceURL: url)
            if let previous {
                return VideoWallpaperView(url: previous, fallbackImageURL: previewURL, frame: frame,
                    displayMode: .fill, audioEnabled: audioEnabled, audioVolume: audioVolume)
            }
            if let previewURL, let image = NSImage(contentsOf: previewURL) {
                return ImageWallpaperView(image: image, frame: frame, displayMode: displayMode)
            }
        }
        let layout = try? SceneRenderPlanBuilder().buildLayout(url: url)
        if let cachedVideoURL = SceneVideoCache.freshCachedVideoURL(assetId: videoCacheID(of: asset), sourceURL: url) {
            // Scene videos are a rendered wallpaper loop, not a user-picked
            // video file: they should always cover the whole desktop
            // regardless of the app's general fit/fill/stretch preference,
            // so the display mode is fixed to `.fill` here rather than
            // forwarding the caller's `displayMode`.
            return VideoWallpaperView(
                url: cachedVideoURL,
                fallbackImageURL: previewURL,
                frame: frame,
                displayMode: .fill,
                audioEnabled: audioEnabled,
                audioVolume: audioVolume
            )
        }
        // While new property values render, keep playing the scene as it was.
        let previousVideo = SceneVideoCache.previousCompatibleCachedVideoURL(assetId: asset.id, sourceURL: url)
            ?? SceneVideoCache.freshCachedVideoURL(assetId: asset.id, sourceURL: url)
        func interimContent() throws -> NSView {
            if let previousVideo {
                return VideoWallpaperView(url: previousVideo, fallbackImageURL: previewURL, frame: frame,
                    displayMode: .fill, audioEnabled: audioEnabled, audioVolume: audioVolume)
            }
            // Never show a partial composite over the thumbnail while rendering.
            if let previewURL, let image = NSImage(contentsOf: previewURL) {
                return ImageWallpaperView(image: image, frame: frame, displayMode: displayMode)
            }
            return try SceneWallpaperView(url: url, previewURL: nil, frame: frame, displayMode: displayMode)
        }
        guard let tools = try? renderingTools() else {
            lastDiagnostic = "scene video rendering skipped: \(missingRenderingComponentDescription())"
            // Preserve a complete native fallback when it is structurally supported.
            if previousVideo == nil, layout?.nativePlaybackIssues.isEmpty == true {
                return try SceneWallpaperView(url: url, previewURL: previewURL, frame: frame, displayMode: displayMode)
            }
            return try interimContent()
        }
        let recordingCanvas = layout?.canvasSize ?? (try? SceneRenderPlanBuilder().canvasSize(url: url))
        scheduleSceneVideoRender(
            asset: asset,
            sceneURL: url,
            rendererURL: tools.renderer,
            assetsDirectory: tools.assets,
            ffmpegPath: tools.ffmpeg,
            frame: frame,
            recordingCanvas: recordingCanvas.map { CGSize(width: $0.width, height: $0.height) }
        )
        lastDiagnostic = "scene video rendering in progress"
        renderProgressHandler?(asset.id, 0)
        return try interimContent()
    }

    private static func missingRenderingComponentDescription() -> String {
        var missing: [String] = []
        if SceneEngineRendererConfiguration.executableURL() == nil {
            missing.append("scene renderer binary")
        }
        if SceneEngineRendererConfiguration.assetsDirectoryURL() == nil {
            missing.append("Wallpaper Engine assets folder")
        }
        if VideoConverter().ffmpegPath() == nil {
            missing.append("ffmpeg")
        }
        return missing.isEmpty ? "unknown reason" : missing.joined(separator: ", ")
    }

    private static func scheduleSceneVideoRender(
        asset: WallpaperAsset,
        sceneURL: URL,
        rendererURL: URL,
        assetsDirectory: URL,
        ffmpegPath: String,
        frame: CGRect,
        cacheAssetID: String? = nil,
        excludedObjectIDs: [Int] = [],
        recordingCanvas: CGSize? = nil
    ) {
        let cacheID = cacheAssetID ?? videoCacheID(of: asset)
        // One render per scene at a time: when it ends, playback refreshes and asks for the newest settings.
        let key = SceneVideoCache.cachedVideoURL(assetId: cacheID).standardizedFileURL
        if renderJobs[key] == nil, let running = renderJobs.values.first(where: { $0.assetID == asset.id }) {
            running.refreshPlayback = true
            running.isOutdated = true
            return
        }
        // Shared cache identity must not depend on which display started first.
        let recordSize = SceneVideoRecordSize.clampedRecordSize(
            forLogicalSize: recordingCanvas ?? CGSize(width: 1920, height: 1080)
        )
        let configuration = SceneVideoRenderConfiguration(
            assetId: cacheID,
            projectDirectory: URL(filePath: asset.projectDirectory).standardizedFileURL,
            assetsDirectory: assetsDirectory,
            rendererURL: rendererURL,
            size: recordSize,
            sceneURL: sceneURL,
            excludedObjectIDs: excludedObjectIDs,
            properties: properties(of: asset)
        )
        _ = startRender(configuration: configuration, ffmpegPath: ffmpegPath,
                        assetID: asset.id, refreshPlayback: true)
    }
}

@MainActor
enum SceneEngineRendererConfiguration {
    static let environmentVariableName = "WWB_SCENE_ENGINE_RENDERER"
    static let assetsEnvironmentVariableName = "WWB_SCENE_ENGINE_ASSETS_DIR"
    static var overrideExecutablePath: String?
    static var overrideAssetsPath: String?
    static var overrideResourceURL: URL?
    static var overrideDefaultAssetsDirectoryURL: URL?

    nonisolated static let requiredAssetPaths = [
        "models/util/composelayer.json",
        "materials/util/composelayer.json",
        "materials/util/effectpassthrough.json",
        "materials/util/downsample_quarter_bloom.json",
        "materials/util/downsample_eighth_blur_v.json",
        "materials/util/blur_h_bloom.json",
        "materials/util/combine.json",
        "shaders/genericimage2.frag",
        "shaders/genericimage2.vert",
        "shaders/common_blur.h",
        "shaders/genericparticle.vert",
        "shaders/genericparticle.frag"
    ]

    static func executableURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let path = overrideExecutablePath ?? environment[environmentVariableName],
           !path.isEmpty {
            let url = URL(filePath: path).standardizedFileURL
            if isRegularExecutable(url) {
                return url
            }
        }
        guard let bundledURL = (overrideResourceURL ?? Bundle.main.resourceURL)?
            .appending(path: "Renderers")
            .appending(path: "wwb-scene-renderer")
            .standardizedFileURL,
            isRegularExecutable(bundledURL) else {
                return nil
        }
        return bundledURL
    }

    static func assetsDirectoryURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let path = environment[assetsEnvironmentVariableName] ?? overrideAssetsPath,
           !path.isEmpty {
            let url = URL(filePath: path).standardizedFileURL
            return isValidAssetsDirectory(url) ? url : nil
        }
        guard let url = defaultAssetsDirectoryURL() else {
            return nil
        }
        return isValidAssetsDirectory(url) ? url : nil
    }

    static func isScenePackage(_ url: URL, inside projectDirectory: String) -> Bool {
        guard ["pkg", "json"].contains(url.pathExtension.lowercased()) else {
            return false
        }
        let project = URL(filePath: projectDirectory).standardizedFileURL.resolvingSymlinksInPath()
        let scene = url.standardizedFileURL.resolvingSymlinksInPath()
        let projectComponents = project.pathComponents
        let sceneComponents = scene.pathComponents
        guard sceneComponents.count > projectComponents.count else {
            return false
        }
        return Array(sceneComponents.prefix(projectComponents.count)) == projectComponents
    }

    static func defaultAssetsDirectoryURL() -> URL? {
        if let overrideDefaultAssetsDirectoryURL {
            return overrideDefaultAssetsDirectoryURL.standardizedFileURL
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "WorkshopWallpaperBridge")
            .appending(path: "wallpaper-engine-assets")
            .standardizedFileURL
    }

    static func isValidAssetsDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true,
              values.isSymbolicLink != true else {
            return false
        }
        return hasRegularFile(url.appending(path: "materials/util/composelayer.json"))
            || hasDirectory(url.appending(path: "shaders"))
    }

    private static func hasRegularFile(_ url: URL) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    private static func hasDirectory(_ url: URL) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil,
              let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    private static func isRegularExecutable(_ url: URL) -> Bool {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            return false
        }
        guard FileManager.default.isExecutableFile(atPath: url.path),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}

@MainActor
final class ImageWallpaperView: NSView, DisplayModeUpdatableContent, AdjustableWallpaperContent {
    private var placement = WallpaperPlacement()
    private let image: NSImage
    private var displayMode: WallpaperDisplayMode

    init(image: NSImage, frame: CGRect, displayMode: WallpaperDisplayMode) {
        self.image = image
        self.displayMode = displayMode
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        configureLayer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        configureLayer()
    }

    private func configureLayer() {
        guard let layer else {
            return
        }
        layer.frame = bounds
        layer.backgroundColor = NSColor.black.cgColor
        layer.contentsGravity = WallpaperContentLayout.imageContentsGravity(for: displayMode)
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer.minificationFilter = .linear
        layer.magnificationFilter = .linear
        layer.contents = image
        layer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard !placement.isNeutral(for: displayMode), image.size.width > 0, image.size.height > 0 else { return }
        let sizes = image.representations.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }
        let largest = sizes.max { $0.width < $1.width } ?? .zero
        let pixels = largest.width > 0 ? largest : image.size
        let frame = WallpaperContentLayout.scaledContentFrame(for: pixels, in: bounds, displayMode: displayMode, placement: placement, pixelScale: layer.contentsScale)
        layer.contentsGravity = .resize
        layer.contentsRect = CGRect(
            x: (bounds.minX - frame.minX) / frame.width, y: (bounds.minY - frame.minY) / frame.height,
            width: bounds.width / frame.width, height: bounds.height / frame.height
        )
    }

    func applyAdjustments(_ adjustments: WallpaperAdjustments) {
        placement = adjustments.placement
        configureLayer()
    }

    func setDisplayMode(_ displayMode: WallpaperDisplayMode) {
        self.displayMode = displayMode
        configureLayer()
    }
}

enum ScenePreparationError: Error, LocalizedError, Equatable {
    case unavailable(String)
    case incomplete

    var errorDescription: String? {
        switch self {
        case .unavailable(let component):
            return "Scene preparation requires: \(component)."
        case .incomplete:
            return "The scene could not be prepared for playback."
        }
    }
}

enum PlaybackError: Error, LocalizedError {
    case missingEntrypoint
    case invalidImage
    case noScreens
    case notPlayable(String)

    var errorDescription: String? {
        switch self {
        case .missingEntrypoint:
            return "The selected project has no playable entrypoint."
        case .invalidImage:
            return "The selected image could not be opened."
        case .noScreens:
            return "No display is available for wallpaper playback."
        case .notPlayable(let reason):
            return "This project is not playable on macOS: \(reason)."
        }
    }
}
