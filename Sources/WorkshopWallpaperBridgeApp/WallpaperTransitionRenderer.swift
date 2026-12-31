import CoreVideo
import Metal
import simd

/// Draws one moment of a transition from pictures of both wallpapers.
final class WallpaperTransitionRenderer: @unchecked Sendable {
    static let format = MTLPixelFormat.bgra8Unorm
    static let shared = WallpaperTransitionRenderer()

    let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let library: any MTLLibrary
    private let lock = NSLock()
    private var pipelines: [String: any MTLRenderPipelineState] = [:]

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: WallpaperTransitionShaders.source, options: nil) else { return nil }
        (self.device, self.queue, self.library) = (device, queue, library)
    }

    private struct Uniforms {
        var size: SIMD2<Float>
        var progress: Float
        var unused: Float = 0
    }

    /// Compiles what the transition needs, so that its first moment is not late.
    @discardableResult
    func prepare(_ kind: WallpaperTransition) -> Bool {
        pipeline("screen", kind.rawValue) != nil && (!TransitionPieces.isUsed(by: kind) || pipeline("piece", "pieceColor") != nil)
    }

    private func pipeline(_ vertex: String, _ fragment: String) -> (any MTLRenderPipelineState)? {
        lock.lock()
        defer { lock.unlock() }
        if let known = pipelines[fragment] { return known }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        descriptor.colorAttachments[0].pixelFormat = Self.format
        guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil else { return nil }
        pipelines[fragment] = try? device.makeRenderPipelineState(descriptor: descriptor)
        return pipelines[fragment]
    }

    /// Reads the picture where it lies; it has to be kept until the drawing is done.
    func texture(of picture: CVPixelBuffer) -> (any MTLTexture)? {
        guard let surface = CVPixelBufferGetIOSurface(picture)?.takeUnretainedValue() else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: Self.format, width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture), mipmapped: false)
        return device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0)
    }

    @discardableResult
    func draw(_ kind: WallpaperTransition, progress: Double, from old: any MTLTexture, to new: any MTLTexture, into target: any MTLTexture,
              present drawable: (any MTLDrawable)? = nil, keeping pictures: [CVPixelBuffer] = []) -> (any MTLCommandBuffer)? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let screen = pipeline("screen", kind.rawValue), let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = Uniforms(size: SIMD2(Float(target.width), Float(target.height)), progress: Float(min(1, max(0, progress))))
        encoder.setRenderPipelineState(screen)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(old, index: 0)
        encoder.setFragmentTexture(new, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        let pieces = TransitionPieces.vertices(of: kind, progress: uniforms.progress, size: uniforms.size)
        if !pieces.isEmpty, let pipeline = pipeline("piece", "pieceColor"),
           let vertices = device.makeBuffer(bytes: pieces, length: MemoryLayout<TransitionPieces.Vertex>.stride * pieces.count) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(vertices, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: pieces.count)
        }
        encoder.endEncoding()
        if let drawable { buffer.present(drawable) }
        if !pictures.isEmpty {
            nonisolated(unsafe) let kept = pictures
            buffer.addCompletedHandler { _ in withExtendedLifetime(kept) {} }
        }
        buffer.commit()
        return buffer
    }
}

/// The old picture in pieces: a wall that comes down brick by brick, and a pane that breaks.
/// Lengths are in widths of the screen, from its middle, with y pointing down.
enum TransitionPieces {
    struct Vertex {
        var position: SIMD4<Float>
        var uv: SIMD2<Float>
        var rim: SIMD2<Float>
        var look: SIMD4<Float>
    }

    static func isUsed(by kind: WallpaperTransition) -> Bool { kind == .bricks || kind == .glass }

    static func vertices(of kind: WallpaperTransition, progress: Float, size: SIMD2<Float>) -> [Vertex] {
        let height = size.y / max(1, size.x)
        switch kind {
        case .bricks: return bricks(progress, height)
        case .glass: return glass(progress, height, 1 / max(1, size.x))
        default: return []
        }
    }

    private static func random(_ a: Float, _ b: Float) -> Float {
        let value = sin(a * 127.1 + b * 311.7) * 43758.547
        return value - value.rounded(.down)
    }

    private static func uv(_ point: SIMD2<Float>, _ height: Float) -> SIMD2<Float> { SIMD2(point.x + 0.5, point.y / height + 0.5) }

    // MARK: Bricks

    private static func bricks(_ progress: Float, _ height: Float) -> [Vertex] {
        let rows = 8, width: Float = 1.0 / 3, tall = height / Float(rows)
        var result: [Vertex] = []
        for row in 0..<rows {
            // From the bottom row up, and along each row from the left.
            let shift: Float = row % 2 == 0 ? 0 : width / 2
            for column in 0..<4 {
                let left = Float(column) * width - shift
                guard left < 0.999 else { continue }
                let low = SIMD2(max(0, left) - 0.5, height / 2 - Float(row + 1) * tall), high = SIMD2(min(1, left + width) - 0.5, height / 2 - Float(row) * tall)
                let time = max(0, progress - (0.09 + 0.079 * Float(row) + 0.16 * left))
                let fall = SIMD2<Float>(0, 25 * height * time * time), middle = (low + high) / 2
                guard middle.y + fall.y < height * 0.5 + width else { continue }
                let spin = (random(Float(row), Float(column) + 1) - 0.5) * 13 * time * min(1, time * 8)
                let c = cos(spin), s = sin(spin)
                func corner(_ x: Float, _ y: Float) -> Vertex {
                    let away = SIMD2(x, y) - middle, place = middle + fall + SIMD2(away.x * c - away.y * s, away.x * s + away.y * c)
                    return Vertex(position: SIMD4(place.x * 2, -place.y * 2 / height, 0, 1), uv: uv(SIMD2(x, y), height), rim: .zero, look: SIMD4(1, 0, 0, 0))
                }
                let corners = [corner(low.x, low.y), corner(high.x, low.y), corner(high.x, high.y), corner(low.x, high.y)]
                result += [0, 1, 2, 0, 2, 3].map { corners[$0] }
            }
        }
        return result
    }

    // MARK: Glass

    /// The cells around scattered points, cut from the pane one neighbour at a time.
    private static func shards(_ height: Float) -> [[SIMD2<Float>]] {
        let seeds = (0..<34).map { index in
            // A low-discrepancy scatter with some disorder: sizes differ, but none is tiny.
            let number = Float(index), place = SIMD2((number * 0.7549 + 0.31).truncatingRemainder(dividingBy: 1), (number * 0.5698 + 0.17).truncatingRemainder(dividingBy: 1))
            let jitter = SIMD2(random(number, 20), random(number, 21)) - 0.5
            return (simd_clamp(place + jitter * 0.16, SIMD2(repeating: 0.01), SIMD2(repeating: 0.99)) - 0.5) * SIMD2(1, height)
        }
        return seeds.map { seed in
            var cell = [SIMD2(-0.5, -height / 2), SIMD2(0.5, -height / 2), SIMD2(0.5, height / 2), SIMD2(-0.5, height / 2)]
            for other in seeds where other != seed {
                let normal = other - seed, limit = simd_dot(normal, (other + seed) / 2)
                var cut: [SIMD2<Float>] = []
                for (index, a) in cell.enumerated() {
                    let b = cell[(index + 1) % cell.count], da = simd_dot(normal, a) - limit, db = simd_dot(normal, b) - limit
                    if da <= 0 { cut.append(a) }
                    if (da < 0) != (db < 0) { cut.append(a + (b - a) * (da / (da - db))) }
                }
                cell = cut
                if cell.count < 3 { break }
            }
            return cell
        }.filter { $0.count >= 3 }
    }

    private static func glass(_ progress: Float, _ height: Float, _ pixel: Float) -> [Vertex] {
        let time = max(0, progress - 0.4) / 0.6, eye: Float = 1.1
        var pieces: [(depth: Float, vertices: [Vertex])] = []
        for (index, cell) in shards(height).enumerated() {
            let number = Float(index), middle = cell.reduce(.zero, +) / Float(cell.count), away = simd_length(middle)
            let direction = away > 0.001 ? middle / away : SIMD2(0, -1)
            // Cracks spread from the middle in three jerks.
            let cracked: Float = progress > 0.29 ? 1 : progress > 0.11 ? (away < 0.19 ? 1 : 0) : progress > 0.03 ? (away < 0.08 ? 1 : 0) : 0
            let loose: Float = progress > 0.29 ? 1 : 0
            let pace = random(number, 3), speed = 0.3 + 1.1 * pace * pace
            let drift = direction * speed * (time + 2.2 * time * time * time) + SIMD2(0, 0.1 * time * time)
            let depth = (random(number, 5) * 0.9 - 0.2) * time
            let axis = simd_normalize(SIMD3(random(number, 7) - 0.5, random(number, 8) - 0.5, 0.35 * (random(number, 9) - 0.5)) + SIMD3(0.001, 0, 0))
            let turn = simd_quatf(angle: (4 + 7 * random(number, 10)) * time + loose * (random(number, 11) - 0.5) * 0.05, axis: axis)
            let normal = turn.act(SIMD3(0, 0, 1)), facing = abs(normal.z)
            let shine = time > 0 ? pow(abs(simd_dot(normal, simd_normalize(SIMD3(0.6, -0.7, 0.35)))), 9) * 1.3 : 0
            let tint = loose * (random(number, 12) - 0.4) * 0.05
            let look = SIMD4(time > 0 ? 0.35 + 0.65 * facing : 1, shine + tint, 0, loose * 0.0022)
            func place(_ point: SIMD2<Float>) -> SIMD4<Float> {
                let turned = turn.act(SIMD3(point - middle, 0)), scale = max(0.12, (eye - depth - turned.z) / eye)
                let at = middle + drift + SIMD2(turned.x, turned.y)
                return SIMD4(at.x * 2, -at.y * 2 / height, 0, scale)
            }
            let slide = loose * SIMD2(random(number, 13) - 0.5, random(number, 14) - 0.5) * 0.006
            var vertices: [Vertex] = []
            for (edge, a) in cell.enumerated() {
                let b = cell[(edge + 1) % cell.count], along = simd_normalize(b - a), out = SIMD2(along.y, -along.x)
                let reach = abs(simd_dot(middle - a, out))
                var shown = look
                // One side of a crack catches the light, the other is dark.
                shown.z = cracked * (simd_dot(out, SIMD2(-0.75, 0.66)) > 0.35 ? 0.85 : -0.8)
                let rim = max(pixel * 1.6, 0.0011)
                for (point, distance) in [(a, Float(0)), (b, 0), (middle, reach)] {
                    vertices.append(Vertex(position: place(point), uv: uv(point + slide, height), rim: SIMD2(distance, rim), look: shown))
                }
            }
            pieces.append((depth, vertices))
        }
        return pieces.sorted { $0.depth < $1.depth }.flatMap(\.vertices)
    }
}
