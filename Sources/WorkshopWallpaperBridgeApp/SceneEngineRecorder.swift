import AVFoundation
import CoreGraphics
import WorkshopWallpaperCore

/// Records a scene drawn by the built-in engine as a short film that repeats without a visible seam.
/// The lock screen and the system wallpaper can only play films. Live text such as a clock is left out.
@MainActor
enum SceneEngineRecorder {
    static let framesPerSecond = 30

    static func record(sceneURL: URL, assetsDirectory: URL, projectDirectory: URL, to output: URL, seconds: Double = 20, crossfade: Double = 0.5) async throws {
        let canvas = try SceneRenderPlanBuilder().canvasSize(url: sceneURL)
        let size = SceneVideoRecordSize.clampedRecordSize(forLogicalSize: CGSize(width: canvas.width, height: canvas.height))
        let runner = try await SceneEngineRunner.load(sceneURL: sceneURL, assetsDirectory: assetsDirectory, projectDirectory: projectDirectory, maximumSize: size)
        let manager = FileManager.default
        try manager.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = output.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).mp4")
        defer { try? manager.removeItem(at: temporary) }

        let writer = try AVAssetWriter(outputURL: temporary, fileType: .mp4)
        let width = runner.description.size.width, height = runner.description.size.height
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            // The colours of the original, which draws for ordinary sRGB displays.
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: kCVImageBufferTransferFunction_sRGB as String,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(width * height * 6), AVVideoMaxKeyFrameIntervalKey: framesPerSecond * 2]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? SceneVideoRenderError.noFramesRecorded }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }

        let scripts = runner.description.scripts.map { Scripts($0, canvas: runner.description.canvas) }
        defer { scripts?.close() }
        // Scripts start in one step and set values in the next.
        _ = await scripts?.frame(at: 0)
        let fading = max(1, Int(crossfade * Double(framesPerSecond))), length = max(fading + 1, Int(seconds * Double(framesPerSecond)))
        var beginning: [CVPixelBuffer] = []
        let clock = ContinuousClock(), start = clock.now
        var previousStep = start
        // The film starts after the first moments and ends by fading into them, so its end meets its start.
        for index in 0..<(length + fading) {
            try Task.checkCancellation()
            // The wallpaper on screen comes first, so the film takes about as long as it plays.
            let step = clock.now + .seconds(1 / Double(framesPerSecond))
            defer { previousStep = step }
            try await clock.sleep(until: previousStep)
            let time = Double(index) / Double(framesPerSecond)
            // Films inside a scene only play at their own pace.
            if runner.description.hasVideo { try await clock.sleep(until: start + .seconds(time)) }
            var frame = await scripts?.frame(at: time) ?? SceneEngineFrame()
            frame.time = time
            frame.delta = 1 / Double(framesPerSecond); frame.rate = Double(framesPerSecond)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? SceneVideoRenderError.noFramesRecorded }
                try await Task.sleep(for: .milliseconds(5))
            }
            let buffer: CVPixelBuffer
            if index < fading {
                // These wait until the end and must not hold the writer's own buffers.
                buffer = try makeBuffer(width: Int(width), height: Int(height))
            } else {
                var pooled: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pooled) == kCVReturnSuccess, let pooled else {
                    throw SceneEngineError.graphics("Not enough memory for the picture.")
                }
                buffer = pooled
            }
            try await runner.draw(frame, into: buffer)
            if index < fading { beginning.append(buffer); continue }
            if index >= length { blend(beginning[index - length], over: buffer, amount: Double(index - length + 1) / Double(fading + 1)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index - fading), timescale: CMTimeScale(framesPerSecond))) else {
                throw writer.error ?? SceneVideoRenderError.noFramesRecorded
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(length), timescale: CMTimeScale(framesPerSecond)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? SceneVideoRenderError.noFramesRecorded }
        if manager.fileExists(atPath: output.path) { _ = try manager.replaceItemAt(output, withItemAt: temporary) } else { try manager.moveItem(at: temporary, to: output) }
    }

    private static func makeBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as CFDictionary, &buffer)
        guard let buffer else { throw SceneEngineError.graphics("Not enough memory for the picture.") }
        return buffer
    }

    /// `amount` 1 shows only `top`.
    private static func blend(_ top: CVPixelBuffer, over bottom: CVPixelBuffer, amount: Double) {
        CVPixelBufferLockBaseAddress(top, .readOnly); CVPixelBufferLockBaseAddress(bottom, [])
        defer { CVPixelBufferUnlockBaseAddress(top, .readOnly); CVPixelBufferUnlockBaseAddress(bottom, []) }
        func canvas(_ buffer: CVPixelBuffer) -> CGContext? {
            CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        }
        guard let image = canvas(top)?.makeImage(), let target = canvas(bottom) else { return }
        target.setAlpha(amount)
        target.draw(image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
    }

    /// Runs the scene's scripts one step for each picture.
    @MainActor
    private final class Scripts {
        private let session: SceneScriptSession
        private let screen: [Double]
        private let liveText: [Int]
        private var values = SceneEngineFrame()

        init(_ configuration: [String: Any], canvas: CGSize) {
            session = SceneScriptSession(configuration: configuration)
            screen = [canvas.width, canvas.height]
            liveText = (configuration["layers"] as? [[String: Any]] ?? []).filter { layer in
                (layer["scripts"] as? [[String: Any]] ?? []).contains { $0["property"] as? String == "text" }
            }.compactMap { $0["id"] as? Int }
            session.onChanges = { [weak self] in self?.values.merge(layers: $0) }
            session.onObjectChanges = { [weak self] in self?.values.merge(objects: $0) }
            session.onCommands = { [weak self] in self?.values.commands += $0 }
            session.onCamera = { [weak self] in self?.values.camera = $0 }
            session.onScene = { [weak self] in self?.values.scene.merge($0) { $1 } }
            session.onMeshes = { [weak self] in self?.values.merge(meshes: $0) }
            session.onStructure = { [weak self] created, order in
                self?.values.created += created
                if let order { self?.values.order = order }
            }
        }

        func frame(at time: Double) async -> SceneEngineFrame {
            await withCheckedContinuation { continuation in
                session.onStep = { [session] in session.onStep = nil; continuation.resume() }
                let accepted = session.advance(frame: [
                    "time": time, "now": Date().timeIntervalSince1970 * 1000, "screen": screen, "media": WallpaperMediaSnapshot().frame(),
                    "cursor": [-1, -1, 0], "cursorScreen": [-1, -1], "cursorInside": false, "leftDown": false, "cursorEvents": [] as [Any],
                    "audioLeft": values.audioLeft, "audioRight": values.audioRight
                ])
                // A session that has given up answers no more; the scene goes on with its last values.
                if !accepted, let step = session.onStep { step() }
            }
            for id in liveText { values.layers[id, default: [:]]["visible"] = false }
            return values
        }

        func close() { session.close() }
    }
}
