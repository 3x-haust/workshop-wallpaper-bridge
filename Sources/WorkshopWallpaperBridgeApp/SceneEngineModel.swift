import Foundation
import OpenGL.GL3
import simd
import WorkshopWallpaperCore

/// A mesh on the graphics card. Belongs to the engine's queue and context.
final class SceneEngineMesh {
    private var array: GLuint = 0, vertices: GLuint = 0, indices: GLuint = 0
    private let count: Int
    /// Whether joints move it.
    let isBent: Bool
    /// What it was made from, for whoever wants to touch it.
    var shape: SceneModel.Mesh?

    convenience init(_ mesh: SceneModel.Mesh) { self.init(layout: mesh.layout, vertices: mesh.vertices, indices: mesh.indices); shape = mesh }

    convenience init(layout: SceneModel.Layout, vertices: Data, indices: [UInt32]) {
        self.init(parts: SceneModel.Layout.named.compactMap { part, name, size in layout.offset(of: part).map { Part(name: name, size: max(1, size / 4), offset: $0) } }, stride: layout.stride, vertices: vertices, indices: indices)
    }

    /// One value of every vertex, by the name shaders know it by.
    struct Part { let name: String, size: Int, offset: Int }

    init(parts: [Part], stride: Int, vertices data: Data, indices numbers: [UInt32]) {
        count = numbers.count
        isBent = parts.contains { $0.name == "a_BlendIndices" }
        glGenVertexArrays(1, &array); glGenBuffers(1, &vertices); glGenBuffers(1, &indices)
        glBindVertexArray(array)
        glBindBuffer(GLenum(GL_ARRAY_BUFFER), vertices)
        data.withUnsafeBytes { glBufferData(GLenum(GL_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STATIC_DRAW)) }
        glBindBuffer(GLenum(GL_ELEMENT_ARRAY_BUFFER), indices)
        numbers.withUnsafeBytes { glBufferData(GLenum(GL_ELEMENT_ARRAY_BUFFER), $0.count, $0.baseAddress, GLenum(GL_STATIC_DRAW)) }
        for part in parts {
            guard let index = SceneEngineProgram.places[part.name] else { continue }
            glEnableVertexAttribArray(GLuint(index))
            let start = UnsafeRawPointer(bitPattern: part.offset)
            if part.name == "a_BlendIndices" { glVertexAttribIPointer(GLuint(index), GLint(part.size), GLenum(GL_UNSIGNED_INT), GLsizei(stride), start) }
            else if part.name == "a_Color4u" { glVertexAttribPointer(GLuint(index), 4, GLenum(GL_UNSIGNED_BYTE), GLboolean(GL_TRUE), GLsizei(stride), start) }
            else { glVertexAttribPointer(GLuint(index), GLint(part.size), GLenum(GL_FLOAT), 0, GLsizei(stride), start) }
        }
        glBindVertexArray(0)
    }

    /// Leaves its own vertex array bound; the caller goes back to the shared one.
    func draw(_ parts: [Range<Int>]? = nil) {
        glBindVertexArray(array)
        for part in parts ?? [0..<count] where !part.isEmpty {
            glDrawElements(GLenum(GL_TRIANGLES), GLsizei(part.count), GLenum(GL_UNSIGNED_INT), UnsafeRawPointer(bitPattern: part.lowerBound * 4))
        }
    }

    func delete() {
        glDeleteVertexArrays(1, &array); glDeleteBuffers(1, &vertices); glDeleteBuffers(1, &indices)
    }
}

extension SceneEngineMesh {
    /// Shapes around the light of a lamp, seen from outside counterclockwise: a ball of radius one and a cone from its tip to z = 1.
    static func ball(sides: Int = 32, rows: Int = 16) -> SceneEngineMesh {
        // Its flat faces lie outside the ball, never inside.
        let reach = 1 / (cos(Double.pi / Double(sides)) * cos(Double.pi / Double(rows) / 2))
        var points: [Double] = [], indices: [UInt32] = []
        for row in 0...rows {
            let tilt = Double(row) / Double(rows) * .pi
            for side in 0...sides {
                let turn = Double(side) / Double(sides) * 2 * .pi
                points += [sin(tilt) * cos(turn) * reach, sin(tilt) * sin(turn) * reach, cos(tilt) * reach]
                guard row < rows, side < sides else { continue }
                let a = UInt32(row * (sides + 1) + side), b = a + UInt32(sides + 1)
                indices += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        return shape(points, indices)
    }

    static func cone(sides: Int = 32) -> SceneEngineMesh {
        let reach = 1 / cos(Double.pi / Double(sides))
        var points: [Double] = [0, 0, 0, 0, 0, 1], indices: [UInt32] = []
        for side in 0..<sides {
            let turn = Double(side) / Double(sides) * 2 * .pi
            points += [cos(turn) * reach, sin(turn) * reach, 1]
            let a = UInt32(2 + side), b = UInt32(2 + (side + 1) % sides)
            indices += [0, b, a, 1, a, b]
        }
        return shape(points, indices)
    }

    private static func shape(_ points: [Double], _ indices: [UInt32]) -> SceneEngineMesh {
        SceneEngineMesh(layout: .position, vertices: points.map(Float.init).withUnsafeBytes { Data($0) }, indices: indices)
    }
}

/// The joints of one layer and the animations playing on them.
final class SceneEngineRig {
    struct Track {
        /// What scripts call it by, and what identifies its values.
        let name: String, key: String
        let animation: Int, isAdditive: Bool
        let rate: SceneEngineValue, blend: SceneEngineValue, visible: Bool
        /// It comes and goes softly over some seconds.
        var comesSoftly = false, goesSoftly = false, blendTime = 0.5
        var time = 0.0, hasCome = false
    }

    let model: SceneModel
    private(set) var tracks: [Track]
    /// Whether scripts moved something in the last picture.
    private var isAdjusted = false
    private(set) var placements: [double4x4]
    /// Where the joints were before scripts moved them; what other layers take from this one keeps to that.
    private(set) var free: [double4x4]
    /// Twelve numbers for each joint, as `mat4x3` takes them.
    private(set) var bones: [Float] = []
    /// Where the joints would be if none of them swung; nil when none can.
    var still: [double4x4]? { stance.still }
    private var stance: SceneModel.Stance
    private let sways: Bool
    /// How much of each joint's part of the picture is there, and how strong each other shape of the mesh is.
    private(set) var alphas: [Float] = [], morphs: [Double] = [], channels: [Float] = [Float](repeating: 0, count: 16)
    /// How far the joint that leads the way has gone since the last picture: the move and the turn about the upright.
    private(set) var walk = (move: SIMD3<Double>.zero, turn: 0.0)
    private var came: Set<String> = [], times: [String: Double] = [:]

    init(model: SceneModel, tracks: [Track]) {
        sways = model.joints.contains { $0.sway != nil }
        self.model = model; self.tracks = tracks
        stance = SceneModel.Stance(model)
        placements = model.stand([], &stance)
        free = placements
        bones = Self.floats(model.skin(placements)); alphas = stance.alphas.map(Float.init); morphs = stance.morphs
    }

    /// How strong an animation is while it comes or goes.
    static func strength(_ time: Double, of duration: Double, comes: Bool, goes: Bool, over seconds: Double) -> (Double, hasCome: Bool) {
        let most = min(seconds, duration), half = min(seconds, duration / 2)
        guard most > 1.1920929e-7, half > 0 else { return (1, true) }
        let start = comes ? min(1, time / half) : 1
        return (start * (goes ? min(1, (duration - time) / half) : 1), start >= 1)
    }

    /// `added` are animations scripts play beside the scene's own, `bends` joints they hold themselves: a number and its place beside the joint above.
    func step(_ delta: Double, time: Double, objects: [String: [String: Any]], added: [[String: Any]] = [], bends: [[Any]] = [], shapes: [[Any]] = [], walks: Bool = false, in place: () -> double4x4 = { matrix_identity_double4x4 }) {
        walk = (.zero, 0)
        guard !tracks.isEmpty || !added.isEmpty || !bends.isEmpty || !shapes.isEmpty || isAdjusted || sways else { return }
        isAdjusted = !added.isEmpty || !bends.isEmpty || !shapes.isEmpty
        var playing: [SceneModel.Playing] = [], steps: [(from: Double, to: Double)] = []
        func play(_ number: Int, _ key: String, _ changed: [String: Any]?, from: Double, to: Double, blend: Double, isAdditive: Bool, comes: Bool, goes: Bool, over seconds: Double) {
            guard let animation = model.animations.first(where: { $0.id == number }) else { return }
            var share = 1.0
            if comes || goes {
                let position = animation.position(to) / animation.framesPerSecond
                let (now, hasCome) = Self.strength(position, of: animation.duration, comes: comes && !came.contains(key), goes: goes, over: seconds)
                share = now
                if hasCome, animation.mode != .single { came.insert(key) }
            }
            playing.append(SceneModel.Playing(animation: number, time: to, blend: blend * share, isAdditive: isAdditive)); steps.append((from, to))
        }
        for index in tracks.indices {
            let track = tracks[index], changed = objects[track.key], from = track.time
            tracks[index].time += delta * (SceneEngineValue.number(changed?["rate"]) ?? track.rate.value(at: time)[0])
            if let at = SceneEngineValue.number(changed?["time"]) { tracks[index].time = at }
            guard changed?["removed"] == nil, changed?["visible"] as? Bool ?? track.visible else { continue }
            play(track.animation, track.key, changed, from: from, to: tracks[index].time, blend: SceneEngineValue.number(changed?["blend"]) ?? track.blend.value(at: time)[0],
                 isAdditive: changed?["additive"] as? Bool ?? track.isAdditive, comes: changed?["blendin"] as? Bool ?? track.comesSoftly, goes: changed?["blendout"] as? Bool ?? track.goesSoftly,
                 over: SceneEngineValue.number(changed?["blendtime"]) ?? track.blendTime)
        }
        for item in added.prefix(64) {
            guard let key = item["id"] as? String, let animation = SceneEngineValue.number(item["animation"]), let values = objects[key], values["visible"] as? Bool != false else { continue }
            let to = SceneEngineValue.number(values["time"]) ?? 0
            play(Int(animation), key, values, from: times[key] ?? to, to: to, blend: SceneEngineValue.number(values["blend"]) ?? SceneEngineValue.number(item["blend"]) ?? 1,
                 isAdditive: values["additive"] as? Bool ?? item["additive"] as? Bool ?? false, comes: values["blendin"] as? Bool ?? item["blendin"] as? Bool ?? true,
                 goes: values["blendout"] as? Bool ?? item["blendout"] as? Bool ?? true, over: SceneEngineValue.number(values["blendtime"]) ?? SceneEngineValue.number(item["blendtime"]) ?? 0.5)
            times[key] = to
        }
        let layer = sways ? place() : matrix_identity_double4x4
        placements = model.stand(playing, &stance, in: layer, delta)
        free = placements
        walk = model.walk(playing, steps)
        let held = Dictionary(bends.prefix(1024).compactMap { item -> (Int, double4x4)? in
            let numbers = item.compactMap(SceneEngineValue.number)
            guard numbers.count == 17, numbers.allSatisfy({ abs($0) < 1e9 }) else { return nil }
            return (Int(numbers[0]), double4x4((0..<4).map { SIMD4(numbers[1 + $0 * 4], numbers[2 + $0 * 4], numbers[3 + $0 * 4], numbers[4 + $0 * 4]) }))
        }) { $1 }
        if !held.isEmpty { placements = model.placements(placements, holding: held); stance.settle(placements, in: layer) }
        for item in shapes {
            guard item.count == 2, let index = SceneEngineValue.number(item[0]).map({ Int($0) }), let weight = SceneEngineValue.number(item[1]), stance.morphs.indices.contains(index) else { continue }
            stance.morphs[index] = weight
        }
        bones = Self.floats(model.skin(placements)); alphas = stance.alphas.map(Float.init); morphs = stance.morphs; channels = stance.channels.map(Float.init)
    }

    /// The pieces of a mesh that show now, from the back to the front.
    func pieces(of mesh: SceneModel.Mesh) -> [Int] {
        let base = model.orders ?? []
        func value(_ piece: SceneModel.Piece) -> Int {
            let own = piece.order + (base.indices.contains(piece.joint) ? base[piece.joint] : 0)
            guard let now = stance.orders, now.indices.contains(piece.joint) else { return own }
            return Int(Double(own) + now[piece.joint])
        }
        let shown = mesh.pieces.indices.filter { index in
            guard let variants = model.variants, variants.pieces.indices.contains(index), variants.pieces[index] != .max else { return true }
            let set = Int(variants.pieces[index] >> 16), choice = Int(variants.pieces[index] & 0xFFFF)
            return !stance.variants.indices.contains(set) || stance.variants[set].choice == choice
        }
        return shown.map { ($0, value(mesh.pieces[$0])) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.0)
    }

    /// The joints a script means: one of them by number or name, or all.
    private func swinging(_ joint: Any?) -> [Int] {
        guard sways else { return [] }
        if let number = SceneEngineValue.number(joint) { return model.joints.indices.contains(Int(number)) ? [Int(number)] : [] }
        guard let name = joint as? String, !name.isEmpty else { return Array(model.joints.indices) }
        return model.joints.firstIndex { $0.name == name }.map { [$0] } ?? []
    }

    func push(_ joint: Any?, move: SIMD3<Double>, turn: SIMD3<Double>) { for index in swinging(joint) { stance.push(index, move: move, turn: turn) } }

    func rest(_ joint: Any?) { for index in swinging(joint) { stance.rest(index) } }

    static func floats(_ matrices: [double4x4]) -> [Float] {
        matrices.flatMap { matrix in (0..<4).flatMap { [Float(matrix[$0].x), Float(matrix[$0].y), Float(matrix[$0].z)] } }
    }
}

/// How the pieces of a cut-out are drawn: some freely, some only where others are.
struct SceneEngineCutting {
    struct Run: Equatable { var pieces: [Int], clip: Int? }
    /// Which clip lies inside which: the first other one that holds everything its own shape is made of.
    static func parents(_ clips: [SceneModel.Clip]) -> [Int?] {
        var parents: [Int?] = clips.indices.map { index in
            guard !clips[index].shapes.isEmpty else { return nil }
            return clips.indices.first { $0 != index && Set(clips[$0].contents).isSuperset(of: clips[index].shapes) }
        }
        for index in clips.indices {
            var seen: Set<Int> = [index], next = parents[index]
            while let now = next { if !seen.insert(now).inserted { parents[index] = nil; break }; next = parents[now] }
        }
        return parents
    }

    static func ancestors(_ index: Int, _ parents: [Int?]) -> [Int] {
        var output: [Int] = [], next = parents[index]
        while let now = next, output.count < 64 { output.insert(now, at: 0); next = parents[now] }
        return output
    }

    /// `order` holds the pieces that show, from back to front. `shapes` are the pieces that make each clip's shape.
    static func plan(_ order: [Int], _ clips: [SceneModel.Clip]) -> (runs: [Run], shapes: [[Int]]) {
        let parents = parents(clips), places = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let ends = clips.map { $0.shapes.compactMap { places[$0] }.max() }
        let shapes = clips.map { clip -> [Int] in
            let own = clip.shapes.compactMap { places[$0] }, inside = Set(clip.contents)
            guard let first = own.min(), let last = own.max() else { return [] }
            return order[first...last].filter { !inside.contains($0) }
        }
        let last = clips.indices.map { index in ([ends[index]] + ancestors(index, parents).map { ends[$0] }).compactMap { $0 }.max() }
        var owner: [Int: Int] = [:], hidden: Set<Int> = []
        for (index, clip) in clips.enumerated() {
            for piece in clip.contents where owner[piece] == nil || clip.shapes.isEmpty == false && parents[index] == owner[piece] { owner[piece] = index }
            if clip.hidesShapes { hidden.formUnion(clip.shapes) }
        }
        let borders = Set(clips.flatMap(\.shapes))
        var runs: [Run] = [], done: Set<Int> = []
        func flush(_ index: Int) {
            guard done.insert(index).inserted else { return }
            let own = order.filter { owner[$0] == index && !hidden.contains($0) }
            if !own.isEmpty { runs.append(Run(pieces: own, clip: index)) }
        }
        var isOpen = false
        for (place, piece) in order.enumerated() {
            if let clip = owner[piece] {
                if clips[clip].staysInPlace {
                    if !hidden.contains(piece) {
                        if isOpen, runs.last?.clip == clip { runs[runs.count - 1].pieces.append(piece) } else { runs.append(Run(pieces: [piece], clip: clip)) }
                        isOpen = true
                    }
                } else if last[clip] == nil { flush(clip); isOpen = false }
            } else if !hidden.contains(piece) {
                if isOpen, runs.last.map({ $0.clip == nil }) == true { runs[runs.count - 1].pieces.append(piece) } else { runs.append(Run(pieces: [piece], clip: nil)) }
                isOpen = true
            }
            if borders.contains(piece) { isOpen = false }
            for index in clips.indices where last[index] == place && !clips[index].staysInPlace { flush(index); isOpen = false }
        }
        return (runs, shapes)
    }

    /// Neighbouring pieces in one go.
    static func ranges(_ pieces: [Int], of mesh: SceneModel.Mesh) -> [Range<Int>] {
        var output: [Range<Int>] = []
        for piece in pieces.map({ mesh.pieces[$0] }) {
            if let last = output.last, last.upperBound == piece.first { output[output.count - 1] = last.lowerBound..<(piece.first + piece.count) } else { output.append(piece.first..<(piece.first + piece.count)) }
        }
        return output
    }
}

/// How the scene is looked at.
struct SceneEngineView {
    var matrix = matrix_identity_double4x4
    var eye = SIMD3<Double>(), right = SIMD3<Double>(1, 0, 0), up = SIMD3<Double>(0, 1, 0), forward = SIMD3<Double>(0, 0, 1)

    /// How to tell from the depth of a pixel how far away it is: (depth * z + w) / (depth * x + y).
    var depthShape: [Double] {
        func look(_ distance: Double) -> (depth: Double, reach: Double) {
            let clip = matrix * SIMD4(eye - forward * distance, 1)
            return (clip.z, clip.w)
        }
        let near = look(1), far = look(2)
        guard abs(far.reach - near.reach) > 1e-9 else {
            let slope = (far.depth - near.depth) / near.reach / 2, start = near.depth / near.reach / 2 + 0.5 - slope
            return abs(slope) > 1e-12 ? [0, 1, 1 / slope, -start / slope] : [0, 1, 1, 0]
        }
        let slope = (far.depth - near.depth) / (far.reach - near.reach), start = near.depth - slope * near.reach
        return [1, -(slope + 1) / 2, 0, start / 2]
    }

    /// A flat scene: one unit is one pixel, and what has the larger z lies in front.
    static func flat(_ part: CGRect, about center: SIMD2<Double> = .zero, zoom: Double = 1) -> SceneEngineView {
        // The middle of the canvas stays where it is; everything else grows about it.
        let scale = SIMD2(2 / part.width, 2 / part.height), place = (center - center * zoom - SIMD2(part.midX, part.midY)) * scale
        let matrix = double4x4(SIMD4(scale.x * zoom, 0, 0, 0), SIMD4(0, scale.y * zoom, 0, 0), SIMD4(0, 0, -1.0 / 2000, 0), SIMD4(place.x, place.y, 0, 1))
        return SceneEngineView(matrix: matrix, eye: SIMD3(center, 2000))
    }

    /// The same for a camera of a flat scene that was moved and turned; it starts at the corner of the canvas and looks along -z.
    func moved(_ pose: SceneEnginePose) -> SceneEngineView {
        let camera = SceneEngineView.camera(eye: .zero, center: pose.center - pose.eye, up: pose.up, fieldOfView: 50, aspect: 1, near: 1, far: 2)
        let turn = double3x3(camera.right, camera.up, camera.forward)
        let back = turn.transpose, from = back * -pose.eye
        let place = double4x4(SIMD4(back.columns.0, 0), SIMD4(back.columns.1, 0), SIMD4(back.columns.2, 0), SIMD4(from, 1))
        return SceneEngineView(matrix: matrix * place, eye: turn * eye + pose.eye, right: turn * right, up: turn * up, forward: turn * forward)
    }

    /// A camera; `fieldOfView` is the height of what it sees, in degrees.
    static func camera(eye: SIMD3<Double>, center: SIMD3<Double>, up: SIMD3<Double>, fieldOfView: Double, aspect: Double, near: Double, far: Double) -> SceneEngineView {
        var back = eye - center
        back = length(back) > 1e-12 ? normalize(back) : SIMD3(0, 0, 1)
        var right = cross(up, back)
        right = length(right) > 1e-9 ? normalize(right) : SIMD3(1, 0, 0)
        let above = cross(back, right)
        let view = double4x4(SIMD4(right.x, above.x, back.x, 0), SIMD4(right.y, above.y, back.y, 0), SIMD4(right.z, above.z, back.z, 0),
                             SIMD4(-dot(right, eye), -dot(above, eye), -dot(back, eye), 1))
        let near = max(1e-4, near), far = max(near * 2, far), scale = 1 / tan(min(179.9, max(0.1, fieldOfView)) * .pi / 360)
        let projection = double4x4(SIMD4(scale / aspect, 0, 0, 0), SIMD4(0, scale, 0, 0), SIMD4(0, 0, -(far + near) / (far - near), -1),
                                   SIMD4(0, 0, -2 * far * near / (far - near), 0))
        return SceneEngineView(matrix: projection * view, eye: eye, right: right, up: above, forward: back)
    }

    /// What a floor at height zero shows of the scene, turned over so that it is upright and its fronts stay fronts.
    var mirrored: SceneEngineView {
        let turn = double4x4(diagonal: SIMD4(1, -1, 1, 1))
        return SceneEngineView(matrix: turn * matrix * turn, eye: SIMD3(eye.x, -eye.y, eye.z), right: SIMD3(right.x, -right.y, right.z),
                               up: SIMD3(-up.x, up.y, -up.z), forward: SIMD3(forward.x, -forward.y, forward.z))
    }

    /// Shows the canvas of a flat scene exactly where it was, with depth.
    static func overlooking(_ part: CGRect, fieldOfView: Double, zoom: Double = 1) -> SceneEngineView {
        let distance = part.height / 2 / zoom / tan(min(179.9, max(0.1, fieldOfView)) * .pi / 360), middle = SIMD3(Double(part.midX), Double(part.midY), 0)
        return camera(eye: middle + SIMD3(0, 0, distance), center: middle, up: SIMD3(0, 1, 0), fieldOfView: fieldOfView, aspect: part.width / part.height,
                      near: distance / 100, far: distance + 20_000)
    }
}
