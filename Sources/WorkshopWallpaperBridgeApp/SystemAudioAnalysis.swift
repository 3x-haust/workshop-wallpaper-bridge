import Accelerate
import AppKit
import AVFoundation
// Older SDKs lack Sendable annotations on the newly returned content snapshot.
// Stream configuration stays on the main actor; PCM analysis has its own queue.
@preconcurrency import ScreenCaptureKit

struct WallpaperAudioSpectrum: Sendable {
    var left = Array(repeating: Float(0), count: 64)
    var right = Array(repeating: Float(0), count: 64)
    /// The loudest sample there was, from nothing to one.
    var peak: Float = 0
}

/// Turns sound into 64 bands for each side. The lower half has a band for every step of 23 Hz, higher ones grow wider and wider, and
/// treble counts for more than bass. Confined to the capture output queue.
final class WallpaperSpectrumAnalyzer {
    /// What depends on the sample rate: how many samples make one picture of the sound, and the turns that move a Fourier transform
    /// of any length into one of a power of two.
    private struct Shape {
        let rate: Double, length: Int, fresh: Int, size: Int
        let turns: [DSPComplex], kernel: (real: [Float], imaginary: [Float])
        let forward: vDSP.DiscreteFourierTransform<Float>, backward: vDSP.DiscreteFourierTransform<Float>

        init?(_ rate: Double) {
            self.rate = rate
            length = Int(max(1, rate / 44_100) * 1920)
            fresh = Int(Double(length) - Double(length) / 3)
            var size = 2048
            while size < fresh + bins + 1 { size *= 2 }
            self.size = size
            let length = length
            turns = (0..<max(fresh, bins + 1)).map { index in
                let angle = -Double.pi * Double(index * index % (2 * length)) / Double(length)
                return DSPComplex(real: Float(cos(angle)), imag: Float(sin(angle)))
            }
            var real = [Float](repeating: 0, count: size), imaginary = real
            for (index, turn) in turns.enumerated() {
                if index <= bins { real[index] = turn.real; imaginary[index] = -turn.imag }
                if index > 0, index < fresh { real[size - index] = turn.real; imaginary[size - index] = -turn.imag }
            }
            guard let forward = try? vDSP.DiscreteFourierTransform(count: size, direction: .forward, transformType: .complexComplex, ofType: Float.self),
                  let backward = try? vDSP.DiscreteFourierTransform(count: size, direction: .inverse, transformType: .complexComplex, ofType: Float.self) else { return nil }
            self.forward = forward; self.backward = backward
            kernel = forward.transform(real: real, imaginary: imaginary)
        }

        func magnitudes(_ samples: ArraySlice<Float>) -> [Float] {
            var real = [Float](repeating: 0, count: size), imaginary = real
            for (index, sample) in samples.enumerated() { real[index] = sample * turns[index].real; imaginary[index] = sample * turns[index].imag }
            var sum = forward.transform(real: real, imaginary: imaginary)
            for index in 0..<size {
                let a = sum.real[index], b = sum.imaginary[index], c = kernel.real[index], d = kernel.imaginary[index]
                sum.real[index] = a * c - b * d; sum.imaginary[index] = a * d + b * c
            }
            let result = backward.transform(real: sum.real, imaginary: sum.imaginary)
            return (0...bins).map { hypotf(result.real[$0], result.imaginary[$0]) / Float(size) }
        }
    }

    private static let bins = 640
    /// The band of every frequency but the first, and how much it counts.
    private static let places: [(band: Int, weight: Float)] = {
        var band = 0
        return (0..<bins).map { index in
            let part = Double(index) / Double(bins - 1)
            band = min(band + 1, Int(pow(part, 0.25) * 64) % 64)
            return (band, Float((0.501 - cos(.pi * part) * 0.499).squareRoot()))
        }
    }()
    private var shape: Shape?
    private var leftSamples: [Float] = [], rightSamples: [Float] = []

    func append(left: [Float], right: [Float], sampleRate: Double) -> WallpaperAudioSpectrum? {
        guard sampleRate.isFinite, (1000...1_000_000).contains(sampleRate), left.count == right.count else { return nil }
        if shape?.rate != sampleRate { shape = Shape(sampleRate); leftSamples = []; rightSamples = [] }
        guard let shape else { return nil }
        // Sound comes in hundredths of a second. What is left over of the one that fills the picture is not heard.
        let packet = max(1, Int(sampleRate / 100))
        var result: WallpaperAudioSpectrum?
        for start in stride(from: 0, to: left.count, by: packet) {
            let part = start..<min(start + packet, left.count)
            leftSamples += left[part]; rightSamples += right[part]
            guard leftSamples.count >= shape.fresh else { continue }
            let own = leftSamples.prefix(shape.fresh), other = rightSamples.prefix(shape.fresh)
            result = WallpaperAudioSpectrum(left: bands(own, shape), right: bands(other, shape), peak: max(Self.peak(own), Self.peak(other)))
            leftSamples.removeAll(keepingCapacity: true); rightSamples.removeAll(keepingCapacity: true)
        }
        return result
    }

    private static func peak(_ samples: ArraySlice<Float>) -> Float { samples.reduce(0) { $1.isFinite ? max($0, abs($1)) : $0 } }

    private func bands(_ samples: ArraySlice<Float>, _ shape: Shape) -> [Float] {
        let found = shape.magnitudes(samples), gain = Float(127 * 0.001 * Double(Self.bins) / Double(shape.length / 2))
        var bands = [Float](repeating: 0, count: 64)
        for (index, place) in Self.places.enumerated() where found[index + 1].isFinite { bands[place.band] = max(bands[place.band], found[index + 1] * place.weight * gain) }
        return bands
    }
}

/// Follows the sound from picture to picture. Every eighth of the bands is measured against how loud it has been lately, so quiet music
/// moves as much as loud music, and nothing jumps.
struct WallpaperSpectrumLevels {
    private var usual = [Float](repeating: 0, count: 16), smooth = [Float](repeating: 0, count: 128), shown = [Float](repeating: 0, count: 128)

    mutating func follow(_ spectrum: WallpaperAudioSpectrum, _ seconds: Double) -> WallpaperAudioSpectrum {
        let raw = spectrum.left + spectrum.right, seconds = Float(min(0.1, max(0, seconds)))
        guard raw.count == 128, let most = raw.max(), most >= 0.0001 else { return WallpaperAudioSpectrum() }
        if usual[0] <= 0.0001 { usual = [Float](repeating: 1, count: 16) }
        for group in 0..<16 {
            let bands = group * 8..<group * 8 + 8, missing = max(most * 0.333, raw[bands].max()!) - usual[group]
            // Getting used to louder sound goes twice as fast as getting used to silence.
            if abs(missing) > 0.0001 { usual[group] += min(abs(missing), min(1, seconds)) * (missing > 0 ? 1 : -0.5) } else { usual[group] += missing }
            for band in bands {
                smooth[band] += (raw[band] / max(0.001, usual[group]) - smooth[band]) * min(1, 20 * seconds)
                let reach = min(1, 40 * seconds)
                shown[band] += min(reach, max(-reach, smooth[band] - shown[band]))
            }
        }
        return WallpaperAudioSpectrum(left: Array(shown[..<64]), right: Array(shown[64...]), peak: spectrum.peak)
    }
}

private final class WallpaperAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let analyzer = WallpaperSpectrumAnalyzer()
    let receive: @Sendable (WallpaperAudioSpectrum) -> Void
    let stopped: @Sendable (String) -> Void
    init(receive: @escaping @Sendable (WallpaperAudioSpectrum) -> Void, stopped: @escaping @Sendable (String) -> Void) {
        self.receive = receive
        self.stopped = stopped
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { stopped(error.localizedDescription) }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription,
              let formatDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              formatDescription.pointee.mChannelsPerFrame > 0, formatDescription.pointee.mChannelsPerFrame <= 2,
              let format = AVAudioFormat(streamDescription: formatDescription), format.commonFormat == .pcmFormatFloat32 else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0, frames <= 8192,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr,
              let channels = buffer.floatChannelData else { return }
        let stride = buffer.stride
        let left = (0..<frames).map { channels[0][$0 * stride] }
        let right: [Float]
        if format.channelCount == 1 { right = left }
        else if format.isInterleaved { right = (0..<frames).map { channels[0][$0 * stride + 1] } }
        else { right = (0..<frames).map { channels[1][$0 * stride] } }
        if let spectrum = analyzer.append(left: left, right: right, sampleRate: format.sampleRate) { receive(spectrum) }
    }
}

@MainActor
protocol SystemAudioCapturing: AnyObject {
    func stop() async
}

@MainActor
private final class SystemAudioCapture: SystemAudioCapturing {
    let stream: SCStream
    let output: WallpaperAudioOutput
    init(stream: SCStream, output: WallpaperAudioOutput) { self.stream = stream; self.output = output }
    func stop() async { try? await stream.stopCapture() }
}

@MainActor
final class SystemAudioAnalysis: ObservableObject {
    typealias StartCapture = @MainActor (
        @escaping @Sendable (WallpaperAudioSpectrum) -> Void,
        @escaping @Sendable (String) -> Void
    ) async throws -> any SystemAudioCapturing

    static let shared = SystemAudioAnalysis()
    @Published private(set) var status = ""
    @Published private(set) var needsPermission = false
    private(set) var spectrum = WallpaperAudioSpectrum()
    private var lastSample = Date.distantPast
    private var levels = WallpaperSpectrumLevels(), shown = WallpaperAudioSpectrum(), lastLook = Date.distantPast
    private var desired = false
    private var granted: Bool
    private var requestedPermission = false
    private var requestingPermission = false
    private var captureFailed = false
    private var consumers = Set<UUID>()
    private var generation = 0
    private var transition: Task<Void, Never>?
    private var capture: (any SystemAudioCapturing)?
    private var permissionTimer: Timer?
    private let permissionCheck: @MainActor () -> Bool
    private let permissionRequest: @MainActor () -> Bool
    private let openSettings: @MainActor () -> Void
    private let automaticallyRefreshPermission: Bool
    private let startCapture: StartCapture

    init(permissionCheck: @escaping @MainActor () -> Bool = { CGPreflightScreenCaptureAccess() },
         permissionRequest: @escaping @MainActor () -> Bool = { CGRequestScreenCaptureAccess() },
         openSettings: @escaping @MainActor () -> Void = {
             if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                 NSWorkspace.shared.open(url)
             }
         }, automaticallyRefreshPermission: Bool = true,
         startCapture: @escaping StartCapture = SystemAudioAnalysis.startSystemCapture) {
        self.permissionCheck = permissionCheck
        self.permissionRequest = permissionRequest
        self.openSettings = openSettings
        self.automaticallyRefreshPermission = automaticallyRefreshPermission
        self.startCapture = startCapture
        granted = permissionCheck()
    }

    /// What there is to hear, as wallpapers get it. Pictures drawn at the same time all get the same.
    var currentSpectrum: WallpaperAudioSpectrum {
        let now = Date(), passed = now.timeIntervalSince(lastLook)
        guard passed > 0.002 || passed < 0 else { return shown }
        lastLook = now
        shown = levels.follow(heardLately ? spectrum : WallpaperAudioSpectrum(), passed)
        return shown
    }

    /// How loud the loudest sample was a moment ago.
    var currentPeak: Float { heardLately ? spectrum.peak : 0 }
    private var heardLately: Bool { Date().timeIntervalSince(lastSample) < 1 }

    func acquire() -> UUID {
        let id = UUID(), wasEmpty = consumers.isEmpty
        consumers.insert(id)
        if wasEmpty { reconcile() }
        return id
    }

    func release(_ id: UUID) {
        guard consumers.remove(id) != nil else { return }
        if consumers.isEmpty { reconcile() }
    }

    var isListening: Bool { desired && granted }

    func setEnabled(_ enabled: Bool) {
        guard desired != enabled else { refreshPermission(); return }
        desired = enabled
        captureFailed = false
        permissionTimer?.invalidate(); permissionTimer = nil
        if enabled && automaticallyRefreshPermission {
            // Preflight never prompts. Observe changes made in System Settings,
            // including while this menu-bar app has no active settings window.
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                Task { @MainActor in self.refreshPermission() }
            }
        }
        granted = permissionCheck()
        reconcile()
    }

    func refreshPermission() {
        let next = permissionCheck()
        needsPermission = desired && !next
        guard next != granted else { return }
        granted = next
        captureFailed = false
        reconcile()
    }

    /// Called only from the user's authorization button, never from playback,
    /// activation, permission polling or a restored preference.
    func authorize() {
        guard desired, !requestingPermission else { return }
        refreshPermission()
        guard !granted else { return }
        requestingPermission = true
        defer { requestingPermission = false }
        if !requestedPermission {
            requestedPermission = true
            _ = permissionRequest()
        }
        refreshPermission()
        if !granted { openSettings() }
    }

    func waitForTransition() async { await transition?.value }

    func retryCapture() {
        guard desired else { return }
        refreshPermission()
        guard granted, captureFailed else { return }
        captureFailed = false
        reconcile()
    }

    private func reconcile() {
        generation += 1
        let token = generation, previous = transition
        spectrum = WallpaperAudioSpectrum(); shown = spectrum; levels = .init(); lastSample = .distantPast
        needsPermission = desired && !granted
        if !captureFailed || !desired || needsPermission { status = "" }
        transition = Task { [weak self] in
            await previous?.value
            guard let self, self.generation == token else { return }
            if let capture = self.capture { await capture.stop() }
            self.capture = nil
            guard self.desired, !self.consumers.isEmpty, self.granted, !self.captureFailed, self.generation == token else { return }
            // Recheck immediately before invoking an API that could prompt.
            guard self.permissionCheck() else { self.refreshPermission(); return }
            do {
                let capture = try await self.startCapture({ [weak self] spectrum in
                    Task { @MainActor in
                        guard let self, self.generation == token, self.desired, self.granted, !self.captureFailed else { return }
                        self.spectrum = spectrum
                        self.lastSample = Date()
                    }
                }, { [weak self] message in
                    Task { @MainActor in
                        guard let self, self.generation == token else { return }
                        self.spectrum = WallpaperAudioSpectrum()
                        self.lastSample = .distantPast
                        self.captureFailed = true
                        self.refreshPermission()
                        if !self.needsPermission { self.status = message }
                    }
                })
                guard self.generation == token, self.desired, self.granted, !self.captureFailed else { await capture.stop(); return }
                self.capture = capture
            } catch {
                guard self.generation == token else { return }
                self.captureFailed = true
                self.refreshPermission()
                if !self.needsPermission {
                    let failure = error as NSError
                    self.status = failure.domain == SCStreamErrorDomain && failure.code == -3801
                        ? "settings.audioReactive.restart" : error.localizedDescription
                }
                self.spectrum = WallpaperAudioSpectrum()
            }
        }
    }

    private static func startSystemCapture(
        receive: @escaping @Sendable (WallpaperAudioSpectrum) -> Void,
        stopped: @escaping @Sendable (String) -> Void
    ) async throws -> any SystemAudioCapturing {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw SceneScriptProcessError.unavailable }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = 2; config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.capturesAudio = true; config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000; config.channelCount = 2
        let output = WallpaperAudioOutput(receive: receive, stopped: stopped)
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: DispatchQueue(label: "dev.3xhaust.wallpaper-audio"))
        do { try await stream.startCapture() }
        catch { try? await stream.stopCapture(); throw error }
        return SystemAudioCapture(stream: stream, output: output)
    }
}
