import AppKit
import AVFoundation
import CoreImage

@MainActor
final class VideoWallpaperView: NSView,
    PausableWallpaperContent,
    DisplayModeUpdatableContent,
    WallpaperContentLifecycle,
    WallpaperContentPreparing,
    AudioControllableWallpaperContent,
    AdjustableWallpaperContent {
    private let player: AVQueuePlayer
    private var looper: AVPlayerLooper?
    /// Told which wallpaper's video came to its end, before it starts again.
    static var endHandler: ((String) -> Void)?
    private var endObserver: NSObjectProtocol?
    private var preparationTask: Task<Void, Never>?
    private var isSuspended = false
    private var firstFrameVerified = false
    private var looperReadinessObservation: NSKeyValueObservation?
    private let fallbackLayer = CALayer()
    // Not private so tests can assert on the configured video gravity
    // (e.g. that scene-rendered wallpaper videos are forced to fill).
    let playerLayer: AVPlayerLayer
    private weak var sampledItem: AVPlayerItem?
    private var frameOutput: AVPlayerItemVideoOutput?
    private var sampledFrame: CIImage?
    private var readinessHandler: ((Result<Void, Error>) -> Void)?
    private var readinessResult: Result<Void, Error>?
    private var readinessObservations: [NSKeyValueObservation] = []
    private var itemReadinessObservation: NSKeyValueObservation?
    private weak var readinessItem: AVPlayerItem?
    private var closed = false
    private var displayMode: WallpaperDisplayMode
    private var placement = WallpaperPlacement()
    private var fallbackImage: CGImage?

    /// Attach lazily to the current looper item; AVPlayerLayer continues normal
    /// presentation. Compose effects sample that same item and playback time.
    func currentFrame() -> CIImage? {
        guard let item = player.currentItem else { return nil }
        if sampledItem !== item {
            if let sampledItem, let frameOutput { sampledItem.remove(frameOutput) }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            item.add(output); sampledItem = item; frameOutput = output; sampledFrame = nil
        }
        if let frameOutput {
            let time = frameOutput.itemTime(forHostTime: CACurrentMediaTime())
            if frameOutput.hasNewPixelBuffer(forItemTime: time), let buffer = frameOutput.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                sampledFrame = CIImage(cvPixelBuffer: buffer)
            }
        }
        return sampledFrame
    }

    init(
        url: URL,
        fallbackImageURL: URL?,
        frame: CGRect,
        displayMode: WallpaperDisplayMode,
        audioEnabled: Bool = false,
        audioVolume: Double = 0.5,
        assetID: String? = nil
    ) {
        player = AVQueuePlayer()
        playerLayer = AVPlayerLayer(player: player)
        self.displayMode = displayMode
        super.init(frame: frame)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        configureFallbackLayer(fallbackImageURL: fallbackImageURL, displayMode: displayMode)
        playerLayer.videoGravity = WallpaperContentLayout.videoGravity(for: displayMode)
        layer?.addSublayer(fallbackLayer)
        layer?.addSublayer(playerLayer)
        layoutLayers()
        player.actionAtItemEnd = .none
        player.isMuted = !audioEnabled
        player.volume = Float(audioVolume)
        preparationTask = Task { [weak self] in
            do {
                let preparedURL = try await VideoPlaybackPreparation.prepare(url: url, assetID: assetID)
                try await VideoPlaybackPreparation.verifyFirstFrame(url: preparedURL)
                let asset = await VideoWallpaperColors.asset(url: preparedURL)
                guard let self, !self.closed, !Task.isCancelled else { return }
                self.firstFrameVerified = true
                self.looper = AVPlayerLooper(player: self.player, templateItem: AVPlayerItem(asset: asset))
                if let assetID {
                    self.endObserver = NotificationCenter.default.addObserver(
                        forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
                    ) { [weak self] note in
                        let ended = note.object as? AVPlayerItem
                        MainActor.assumeIsolated {
                            guard let self, !self.closed, self.window != nil, self.looper?.loopingPlayerItems.contains(where: { $0 === ended }) == true else { return }
                            Self.endHandler?(assetID)
                        }
                    }
                }
                self.observeLooperReadiness()
                if !self.isSuspended { self.player.play() }
                self.observeCurrentItemReadiness()
            } catch {
                guard let self, !self.closed, !Task.isCancelled else { return }
                self.finishReadiness(.failure(error))
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutLayers()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layoutLayers()
    }

    func setPlaybackSuspended(_ suspended: Bool) {
        isSuspended = suspended
        guard !closed else { return }
        if suspended {
            player.pause()
        } else {
            player.play()
        }
    }

    func setDisplayMode(_ displayMode: WallpaperDisplayMode) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallbackLayer.contentsGravity = WallpaperContentLayout.imageContentsGravity(for: displayMode)
        playerLayer.videoGravity = WallpaperContentLayout.videoGravity(for: displayMode)
        CATransaction.commit()
        self.displayMode = displayMode
        layoutLayers()
    }

    func applyAdjustments(_ adjustments: WallpaperAdjustments) {
        placement = adjustments.placement
        let rate = Float(adjustments.speed / 100)
        if player.defaultRate != rate {
            player.defaultRate = rate
            if !isSuspended, !closed { player.rate = rate }
        }
        layoutLayers()
    }

    func setAudioEnabled(_ enabled: Bool, volume: Double) {
        player.isMuted = !enabled
        player.volume = Float(volume)
    }

    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) {
        guard !closed else { return }
        if let readinessResult { completion(readinessResult); return }
        readinessHandler = completion
        guard readinessObservations.isEmpty else { return }
        readinessObservations = [
            player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.observeCurrentItemReadiness() }
            },
            player.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.checkReadiness() }
            }
        ]
        observeLooperReadiness()
    }

    private func observeLooperReadiness() {
        guard !closed, readinessResult == nil else { return }
        looperReadinessObservation = looper?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.checkReadiness() }
        }
    }

    private func observeCurrentItemReadiness() {
        guard !closed, readinessResult == nil else { return }
        if readinessItem !== player.currentItem {
            readinessItem = player.currentItem
            itemReadinessObservation = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.checkReadiness() }
            }
        }
        checkReadiness()
    }

    private func checkReadiness() {
        guard !closed, readinessResult == nil else { return }
        if looper?.status == .failed || player.status == .failed || player.currentItem?.status == .failed {
            finishReadiness(.failure(looper?.error ?? player.error ?? player.currentItem?.error
                ?? WallpaperPreparationError(message: "The selected video could not be loaded.")))
        } else if firstFrameVerified, player.currentItem?.status == .readyToPlay {
            // The video's size is known only now.
            layoutLayers()
            finishReadiness(.success(()))
        }
    }

    private func finishReadiness(_ result: Result<Void, Error>) {
        readinessResult = result
        looperReadinessObservation = nil
        readinessObservations.removeAll()
        itemReadinessObservation = nil
        let handler = readinessHandler
        readinessHandler = nil
        handler?(result)
    }

    func prepareForClose() {
        closed = true
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        preparationTask?.cancel()
        preparationTask = nil
        looperReadinessObservation = nil
        looper?.disableLooping()
        looper = nil
        readinessHandler = nil
        readinessObservations.removeAll()
        itemReadinessObservation = nil
        if let sampledItem, let frameOutput { sampledItem.remove(frameOutput) }
        frameOutput = nil; sampledItem = nil; sampledFrame = nil
        player.pause()
        player.removeAllItems()
        playerLayer.player = nil
    }

    private func configureFallbackLayer(fallbackImageURL: URL?, displayMode: WallpaperDisplayMode) {
        fallbackLayer.backgroundColor = NSColor.black.cgColor
        fallbackLayer.contentsGravity = WallpaperContentLayout.imageContentsGravity(for: displayMode)
        fallbackLayer.contentsScale = window?.backingScaleFactor ?? 1
        fallbackLayer.minificationFilter = .linear
        fallbackLayer.magnificationFilter = .linear
        guard let fallbackImageURL,
              let image = NSImage(contentsOf: fallbackImageURL),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        fallbackImage = cgImage
        fallbackLayer.contents = cgImage
    }

    /// Plain gravity covers everything except an off-center fill and the video's own size.
    private var playerFrame: CGRect {
        guard !placement.isNeutral(for: displayMode),
              let size = player.currentItem?.presentationSize, size.width > 0, size.height > 0 else { return bounds }
        return WallpaperContentLayout.scaledContentFrame(
            for: size, in: bounds, displayMode: displayMode, placement: placement, pixelScale: window?.backingScaleFactor ?? 1, isFilm: true
        )
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.frame = bounds
        fallbackLayer.frame = bounds
        let videoFrame = playerFrame
        playerLayer.frame = videoFrame
        // The still picture stands in for the whole screen, so it must not show around a moved or shrunk video.
        fallbackLayer.contents = videoFrame.contains(bounds) ? fallbackImage : nil
        WallpaperLayerScale.update(layer, scale: window?.backingScaleFactor ?? 1)
        CATransaction.commit()
    }
}

@MainActor
enum WallpaperLayerScale {
    static func update(_ layer: CALayer?, scale: CGFloat) {
        guard let layer else { return }
        layer.contentsScale = scale
        update(layer.mask, scale: scale)
        for child in layer.sublayers ?? [] { update(child, scale: scale) }
    }
}
