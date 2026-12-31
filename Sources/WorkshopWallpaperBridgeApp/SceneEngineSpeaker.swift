import AVFoundation
import Foundation
import os
import simd

/// What plays one file for a voice.
protocol SceneEnginePlaying: AnyObject {
    var isPlaying: Bool { get }
    var volume: Float { get set }
    var currentTime: TimeInterval { get set }
    @discardableResult func play() -> Bool
    func pause()
    func stop()
    func setVolume(_ volume: Float, fadeDuration duration: TimeInterval)
}

extension AVAudioPlayer: SceneEnginePlaying {}

/// Where a sound is for whoever listens: to the right, down and ahead.
struct SceneEngineHearing: Equatable {
    var place: SIMD3<Double>
    /// How fast it gets quieter, and from what distance on.
    var falloff = 1.0, nearest = 1.0

    /// A place in the scene as it is heard. In a flat scene only the depth decides how far away it is.
    static func place(_ point: SIMD3<Double>, in view: SceneEngineView, canvas: SIMD2<Double>?) -> SIMD3<Double> {
        guard let canvas else {
            let away = point - view.eye
            return SIMD3(simd_dot(view.right, away), -simd_dot(view.up, away), -simd_dot(view.forward, away))
        }
        let away = SIMD3(point.x - view.eye.x, view.eye.y - point.y, 2000 - point.z), length = simd_length(away), depth = (canvas.x + canvas.y) / 4
        guard length > 0, depth > 0 else { return .zero }
        return away / length * (max(0, depth - point.z) / depth)
    }

    /// How loud it is on the left and on the right.
    var gains: SIMD2<Double> {
        let distance = simd_length(place)
        guard distance.isFinite else { return .zero }
        let beyond = max(0, distance - nearest), rest = nearest + falloff * beyond
        let whole = beyond == 0 ? 1 : rest > 0 ? min(1, max(0, nearest / rest)) : nearest > 0 ? 1 : 0
        guard distance > 0.001 else { return SIMD2(repeating: whole) }
        let way = place / distance, corner = 0.7071
        func side(_ x: Double) -> Double { max(0.2, (1 + corner * (x * way.x - way.z)) / 2) }
        return SIMD2(side(-1), side(1)) * whole
    }
}

/// Plays a file with its own loudness on each side.
final class SceneEngineSpeaker: SceneEnginePlaying, @unchecked Sendable {
    private struct State {
        var samples: [Int16] = [], channels = 1, rate = 44_100.0, place = 0, isLooping = false, isRunning = false
        var volume: Float = 1, wanted: Float = 1, step: Float = 0
        var gains = SIMD2<Float>(1, 1), next = SIMD2<Float>(1, 1), slope = SIMD2<Float>(), left = 0, isNew = true
        var start: Double?
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?, observer: (any NSObjectProtocol)?
    private var wantsToPlay = false, isLoaded = false, isStopped = false
    /// Changes of the loudness take this many samples.
    private static let ease = 360
    var onEnd: @MainActor () -> Void = {}

    /// `data` has to be a file that can be played. It is read in the background.
    @MainActor init(_ data: Data, loops: Bool, at time: TimeInterval = 0) {
        state.withLockUnchecked { $0.isLooping = loops; $0.start = time }
        Task { @MainActor [weak self] in
            let read = await Task.detached(priority: .userInitiated) { Self.read(data) }.value
            self?.loaded(read)
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    static func read(_ data: Data) -> (samples: [Int16], channels: Int, rate: Double)? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("scene-sound-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil, let audio = try? AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true) else { return nil }
        let format = audio.processingFormat, channels = Int(format.channelCount), kept = min(2, channels)
        guard channels > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return nil }
        var samples: [Int16] = []
        samples.reserveCapacity(Int(min(audio.length, 1 << 27)) * kept)
        while samples.count < 1 << 28 {
            guard (try? audio.read(into: buffer)) != nil, buffer.frameLength > 0, let source = buffer.int16ChannelData?[0] else { break }
            if kept == channels { samples.append(contentsOf: UnsafeBufferPointer(start: source, count: Int(buffer.frameLength) * channels)) }
            else { for frame in 0..<Int(buffer.frameLength) { samples.append(source[frame * channels]); samples.append(source[frame * channels + 1]) } }
        }
        return samples.isEmpty ? nil : (samples, kept, format.sampleRate)
    }

    @MainActor private func loaded(_ read: (samples: [Int16], channels: Int, rate: Double)?) {
        guard !isStopped else { return }
        guard let read, let format = AVAudioFormat(standardFormatWithSampleRate: read.rate, channels: 2) else { wantsToPlay = false; onEnd(); return }
        state.withLockUnchecked {
            $0.samples = read.samples; $0.channels = read.channels; $0.rate = read.rate
            let frames = read.samples.count / read.channels
            $0.place = min(frames - 1, max(0, Int(($0.start ?? 0) * read.rate))); $0.start = nil
        }
        let node = Self.node(state, format) { [weak self] in Task { @MainActor in self?.ended() } }
        self.node = node
        engine.attach(node); engine.connect(node, to: engine.mainMixerNode, format: format)
        // Another output has been chosen.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.wantsToPlay { try? self.engine.start() } }
        }
        isLoaded = true
        if wantsToPlay { run() }
    }

    /// Its block runs beside everything else, so it belongs to nobody.
    private nonisolated static func node(_ state: OSAllocatedUnfairLock<State>, _ format: AVAudioFormat, onEnd: @escaping @Sendable () -> Void) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, count, list in
            if state.withLockUnchecked({ fill(&$0, UnsafeMutableAudioBufferListPointer(list), Int(count)) }) { onEnd() }
            return noErr
        }
    }

    /// Returns whether the file has just ended.
    private static func fill(_ state: inout State, _ output: UnsafeMutableAudioBufferListPointer, _ count: Int) -> Bool {
        guard output.count == 2, let left = output[0].mData?.assumingMemoryBound(to: Float.self), let right = output[1].mData?.assumingMemoryBound(to: Float.self) else { return false }
        let frames = state.samples.count / state.channels
        var hasEnded = false
        for index in 0..<count {
            guard state.isRunning, frames > 0 else { left[index] = 0; right[index] = 0; continue }
            let a = Float(state.samples[state.place * state.channels]) / 32_768, b = state.channels > 1 ? Float(state.samples[state.place * state.channels + 1]) / 32_768 : a
            left[index] = a * state.gains.x * state.volume; right[index] = b * state.gains.y * state.volume
            if state.left > 0 { state.gains += state.slope; state.left -= 1; if state.left == 0 { state.gains = state.next } }
            if state.volume != state.wanted {
                state.volume += state.step
                if state.step == 0 || (state.step > 0) == (state.volume >= state.wanted) { state.volume = state.wanted }
            }
            state.place += 1
            if state.place >= frames { state.place = 0; if !state.isLooping { state.isRunning = false; hasEnded = true } }
        }
        return hasEnded
    }

    @MainActor private func ended() { guard wantsToPlay else { return }; wantsToPlay = false; engine.stop(); onEnd() }

    private func run() {
        guard isLoaded else { return }
        state.withLockUnchecked { $0.isRunning = true }
        if !engine.isRunning { do { try engine.start() } catch { wantsToPlay = false } }
    }

    func hear(_ hearing: SceneEngineHearing) {
        let gains = SIMD2<Float>(hearing.gains)
        state.withLockUnchecked {
            guard $0.next != gains || $0.isNew else { return }
            $0.next = gains
            if $0.isNew { $0.isNew = false; $0.gains = gains; $0.left = 0; return }
            $0.slope = (gains - $0.gains) / Float(Self.ease); $0.left = Self.ease
        }
    }

    var isPlaying: Bool { wantsToPlay }
    var volume: Float {
        get { state.withLockUnchecked { $0.wanted } }
        set { setVolume(newValue, fadeDuration: 0) }
    }
    var currentTime: TimeInterval {
        get { state.withLockUnchecked { $0.start ?? Double($0.place) / $0.rate } }
        set { state.withLockUnchecked { if $0.samples.isEmpty { $0.start = newValue } else { $0.place = min($0.samples.count / $0.channels - 1, max(0, Int(newValue * $0.rate))) } } }
    }
    @discardableResult func play() -> Bool { guard !isStopped else { return false }; wantsToPlay = true; run(); return true }
    func pause() { wantsToPlay = false; state.withLockUnchecked { $0.isRunning = false }; if engine.isRunning { engine.pause() } }
    func stop() { isStopped = true; wantsToPlay = false; state.withLockUnchecked { $0.isRunning = false }; engine.stop() }
    func setVolume(_ volume: Float, fadeDuration duration: TimeInterval) {
        state.withLockUnchecked {
            $0.wanted = volume
            let frames = Float(duration * $0.rate)
            if frames >= 1 { $0.step = (volume - $0.volume) / frames } else { $0.volume = volume; $0.step = 0 }
        }
    }
}
