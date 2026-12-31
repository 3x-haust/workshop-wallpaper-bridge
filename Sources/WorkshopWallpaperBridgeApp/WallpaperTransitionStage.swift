import AppKit
import Metal
import QuartzCore
@preconcurrency import ScreenCaptureKit

/// A window over two wallpapers that shows the passage from one to the other while both keep playing beneath it.
/// It films only this app's own windows, which needs no permission.
@MainActor
final class WallpaperTransitionStage: NSObject {
    private let kind: WallpaperTransition
    private let old: NSWindow, new: NSWindow
    private let duration: TimeInterval
    private var completion: (@MainActor () -> Void)?
    private var window: NSWindow?
    private var link: CADisplayLink?
    private var cameras: [any WindowFilming] = []
    private var start: CFTimeInterval?
    private var drawn = 0

    private static let framesBeforeSwap = 4

    /// The new window has to be ready but not yet on screen. `completion` runs once, with the new window in front.
    @discardableResult
    init(_ kind: WallpaperTransition, from old: NSWindow, to new: NSWindow, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        (self.kind, self.old, self.new, self.duration, self.completion) = (kind.resolved, old, new, duration, completion)
        super.init()
        guard !self.kind.isInstant, duration > 0 else { finish(); return }
        new.order(.below, relativeTo: old.windowNumber)
        Task { await film() }
        // Whatever goes wrong, the new wallpaper must arrive.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 3) { MainActor.assumeIsolated { self.finish() } }
    }

    func bringToFront() {
        if start == nil { old.orderFrontRegardless() } else { window?.orderFrontRegardless() }
    }

    func setLevel(_ level: NSWindow.Level) { window?.level = level }

    /// Ends at once with the new wallpaper; does nothing when the passage is over.
    func finish() {
        guard let completion else { return }
        self.completion = nil
        link?.invalidate()
        link = nil
        cameras.forEach { $0.stop() }
        cameras = []
        new.alphaValue = 1
        // Once this window is up, the new wallpaper already waits above the old one: raising it only now would show the old one for a moment.
        if drawn <= Self.framesBeforeSwap { new.orderFrontRegardless() }
        window?.close()
        window = nil
        completion()
    }

    // MARK: Filming

    private func film() async {
        let kind = kind
        guard #available(macOS 14.4, *),
              await Task.detached(operation: { WallpaperTransitionRenderer.shared?.prepare(kind) == true }).value,
              await openCameras() else {
            fadeWindow()
            return
        }
        guard completion != nil else { return }
        let scale = new.backingScaleFactor, view = TransitionView(frame: CGRect(origin: .zero, size: new.frame.size), scale: scale)
        let window = NSWindow(contentRect: new.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = new.level
        window.collectionBehavior = new.collectionBehavior
        window.ignoresMouseEvents = true
        window.canHide = false
        window.animationBehavior = .none
        window.isExcludedFromWindowsMenu = true
        // See-through as far as the system knows, so it does not stop the wallpapers underneath.
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = view
        window.orderFrontRegardless()
        self.window = window
        start = CACurrentMediaTime()
        draw()
        link = view.displayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link?.add(to: .main, forMode: .common)
    }

    @available(macOS 14.4, *)
    private func openCameras() async -> Bool {
        guard let content = try? await SCShareableContent.currentProcess else { return false }
        let cameras = [WindowCamera(), WindowCamera()]
        self.cameras = cameras
        for (camera, window) in zip(cameras, [old, new]) {
            guard let target = content.windows.first(where: { Int($0.windowID) == window.windowNumber }) else { return false }
            camera.start(target, size: window.frame.size, scale: window.backingScaleFactor)
        }
        let limit = CACurrentMediaTime() + 1.2
        while cameras.contains(where: { $0.picture == nil }) {
            guard completion != nil, CACurrentMediaTime() < limit else { return false }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return true
    }

    @objc private func tick(_ link: CADisplayLink) { draw() }

    private func draw() {
        guard let start, let view = window?.contentView as? TransitionView, let renderer = WallpaperTransitionRenderer.shared else { return }
        let progress = (CACurrentMediaTime() - start) / duration
        guard progress < 1 else {
            #if DEBUG
            NSLog("Transition \(kind): \(drawn) frames in \(CACurrentMediaTime() - start) s")
            #endif
            finish()
            return
        }
        let pictures = cameras.compactMap(\.picture), textures = pictures.compactMap { renderer.texture(of: $0) }
        guard textures.count == 2, let drawable = view.metal.nextDrawable() else { return }
        renderer.draw(kind, progress: progress, from: textures[0], to: textures[1], into: drawable.texture, present: drawable, keeping: pictures)
        drawn += 1
        if drawn == Self.framesBeforeSwap, let window { new.order(.below, relativeTo: window.windowNumber) }
    }

    /// For systems that cannot film their own windows without asking.
    private func fadeWindow() {
        guard completion != nil else { return }
        cameras.forEach { $0.stop() }
        cameras = []
        new.alphaValue = 0
        new.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            new.animator().alphaValue = 1
        } completionHandler: {
            MainActor.assumeIsolated { self.finish() }
        }
    }
}

private final class TransitionView: NSView {
    let metal = CAMetalLayer()

    init(frame: CGRect, scale: CGFloat) {
        super.init(frame: frame)
        metal.device = WallpaperTransitionRenderer.shared?.device
        metal.pixelFormat = WallpaperTransitionRenderer.format
        metal.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metal.isOpaque = false
        metal.contentsScale = scale
        metal.drawableSize = CGSize(width: frame.width * scale, height: frame.height * scale)
        metal.allowsNextDrawableTimeout = true
        layer = metal
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }
}

/// The latest picture of a window.
private protocol WindowFilming: AnyObject {
    var picture: CVPixelBuffer? { get }
    func stop()
}

@available(macOS 14.4, *)
private final class WindowCamera: NSObject, SCStreamOutput, WindowFilming, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var stream: SCStream?

    var picture: CVPixelBuffer? { lock.withLock { latest } }

    func start(_ window: SCWindow, size: CGSize, scale: CGFloat) {
        let settings = SCStreamConfiguration()
        settings.width = max(1, Int(size.width * scale))
        settings.height = max(1, Int(size.height * scale))
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.displayP3
        settings.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        settings.queueDepth = 4
        settings.showsCursor = false
        settings.ignoreShadowsSingleWindow = true
        settings.captureResolution = .best
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: settings, delegate: nil)
        self.stream = stream
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: DispatchQueue(label: "wallpaper.transition", qos: .userInteractive))
            stream.startCapture { _ in }
        } catch {
            self.stream = nil
        }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let picture = buffer.imageBuffer else { return }
        lock.withLock { latest = picture }
    }
}
