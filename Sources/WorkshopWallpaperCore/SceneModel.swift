import Foundation
import simd

/// A mesh with an optional skeleton, as scenes store 3D models and the pictures they move with joints.
/// Written from the files alone: every size is checked before it is used.
public struct SceneModel: Sendable {
    /// What one vertex holds, in the order it is stored.
    public struct Layout: OptionSet, Sendable, Hashable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let position = Layout(rawValue: 1)
        public static let wide = Layout(rawValue: 0x1_0000)
        public static let normal = Layout(rawValue: 2)
        public static let tangent = Layout(rawValue: 4)
        public static let textureCoordinate = Layout(rawValue: 8)
        public static let joints = Layout(rawValue: 0x80_0000)
        public static let weights = Layout(rawValue: 0x100_0000)

        /// Every part a vertex can have, in the order files keep them, with the name shaders know it by. Joints and packed colours are whole numbers.
        public static let named: [(part: Layout, name: String, size: Int)] = [
            (.position, "a_Position", 12), (.wide, "a_PositionVec4", 16), (Layout(rawValue: 0x200_0000), "a_PositionC1", 12), (.normal, "a_Normal", 12), (.tangent, "a_Tangent4", 16),
            (.joints, "a_BlendIndices", 16), (.weights, "a_BlendWeights", 16), (Layout(rawValue: 0x400_0000), "a_PuppetShadowData", 8),
            (.textureCoordinate, "a_TexCoord", 8), (Layout(rawValue: 0x10), "a_TexCoordVec3", 12), (Layout(rawValue: 0x20), "a_TexCoordVec4", 16),
            (Layout(rawValue: 0x40), "a_TexCoordC1", 8), (Layout(rawValue: 0x80), "a_TexCoordVec3C1", 12), (Layout(rawValue: 0x100), "a_TexCoordVec4C1", 16),
            (Layout(rawValue: 0x200), "a_TexCoordC2", 8), (Layout(rawValue: 0x400), "a_TexCoordVec3C2", 12), (Layout(rawValue: 0x800), "a_TexCoordVec4C2", 16),
            (Layout(rawValue: 0x1000), "a_TexCoordC3", 8), (Layout(rawValue: 0x2000), "a_TexCoordVec3C3", 12), (Layout(rawValue: 0x4000), "a_TexCoordVec4C3", 16),
            (Layout(rawValue: 0x2_0000), "a_TexCoordC4", 8), (Layout(rawValue: 0x4_0000), "a_TexCoordVec3C4", 12), (Layout(rawValue: 0x8_0000), "a_TexCoordVec4C4", 16),
            (Layout(rawValue: 0x10_0000), "a_TexCoordC5", 8), (Layout(rawValue: 0x20_0000), "a_TexCoordVec3C5", 12), (Layout(rawValue: 0x40_0000), "a_TexCoordVec4C5", 16),
            (Layout(rawValue: 0x8000), "a_Color", 16), (Layout(rawValue: 0x800_0000), "a_Color4u", 4)
        ]
        public static let parts = named.map { (part: $0.part, size: $0.size) }
        public var stride: Int { Self.parts.reduce(0) { $0 + (contains($1.part) ? $1.size : 0) } }
        /// Where a part starts inside a vertex, or nil when the mesh does not have it.
        public func offset(of part: Layout) -> Int? {
            guard contains(part) else { return nil }
            return Self.parts.prefix { $0.part != part }.reduce(0) { $0 + (contains($1.part) ? $1.size : 0) }
        }
    }

    /// Part of a mesh that goes with one joint: the joint and the number decide what lies in front.
    public struct Piece: Sendable, Equatable { public let joint: Int, order: Int, first: Int, count: Int }
    /// Pieces that only show where others are.
    public struct Clip: Sendable, Equatable {
        public let mask: String, flags: Int, contents: [Int], shapes: [Int]
        public var isAdditive: Bool { flags & 1 != 0 }
        public var isInverted: Bool { flags & 2 != 0 }
        public var hidesShapes: Bool { flags & 4 != 0 }
        public var staysInPlace: Bool { flags & 8 != 0 }
    }
    /// Other shapes a mesh can take, each as far away from the plain one as its weight says.
    public struct Morphs: Sendable {
        public struct Target: Sendable {
            public let name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>], alphas: [Float]
            /// How strong it is depends on where a point lies beside a joint.
            public let joint: Int?, isAlongAxis: Bool, from: Double, to: Double
        }
        public let scale: Double, count: Int, targets: [Target]
    }

    public struct Mesh: Sendable {
        /// One material for each look the model can have.
        public let materials: [String]
        public let layout: Layout
        public let vertices: Data
        public let indices: [UInt32]
        public var marks = 0, channelRows = 0
        public var bounds: (low: SIMD3<Double>, high: SIMD3<Double>)?
        public var pieces: [Piece] = [], clips: [Clip] = [], morphs: Morphs?
        public var vertexCount: Int { vertices.count / max(1, layout.stride) }
        /// This mesh paints the picture that the others show.
        public var isChannel: Bool { marks & 2 != 0 }

        public init(materials: [String], layout: Layout, vertices: Data, indices: [UInt32]) {
            self.materials = materials; self.layout = layout; self.vertices = vertices; self.indices = indices
        }

        public func positions() -> [SIMD3<Double>] {
            guard let offset = layout.offset(of: .position) ?? layout.offset(of: .wide) else { return [] }
            return vertices.withUnsafeBytes { bytes in
                (0..<vertexCount).map { index in
                    let place = index * layout.stride + offset
                    func number(_ part: Int) -> Double { Double(bytes.loadUnaligned(fromByteOffset: place + part * 4, as: Float.self)) }
                    return SIMD3(number(0), number(1), number(2))
                }
            }
        }

        /// The joint that holds each vertex the most.
        public func holders() -> [Int]? {
            guard let joints = layout.offset(of: .joints), let weights = layout.offset(of: .weights) else { return nil }
            return vertices.withUnsafeBytes { bytes in
                (0..<vertexCount).map { index in
                    let start = index * layout.stride
                    let best = (0..<4).max { bytes.loadUnaligned(fromByteOffset: start + weights + $0 * 4, as: Float.self) < bytes.loadUnaligned(fromByteOffset: start + weights + $1 * 4, as: Float.self) } ?? 0
                    return Int(bytes.loadUnaligned(fromByteOffset: start + joints + best * 4, as: UInt32.self))
                }
            }
        }
    }

    /// A joint's place inside its parent.
    public struct Pose: Sendable, Equatable {
        public var translation: SIMD3<Double>, rotation: simd_quatd, scale: SIMD3<Double>

        public init(translation: SIMD3<Double> = .zero, rotation: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), scale: SIMD3<Double> = .one) {
            self.translation = translation; self.rotation = rotation; self.scale = scale
        }

        init(angles: SIMD3<Double>, translation: SIMD3<Double>, scale: SIMD3<Double>) {
            self.init(translation: translation, rotation: simd_quatd(angle: angles.z, axis: SIMD3(0, 0, 1))
                * simd_quatd(angle: angles.y, axis: SIMD3(0, 1, 0)) * simd_quatd(angle: angles.x, axis: SIMD3(1, 0, 0)), scale: scale)
        }

        init(_ matrix: double4x4) {
            func column(_ index: Int) -> SIMD3<Double> { SIMD3(matrix[index].x, matrix[index].y, matrix[index].z) }
            var scale = SIMD3(length(column(0)), length(column(1)), length(column(2)))
            if simd_determinant(matrix) < 0 { scale.x = -scale.x }
            let safe = SIMD3(scale.x == 0 ? 1 : scale.x, scale.y == 0 ? 1 : scale.y, scale.z == 0 ? 1 : scale.z)
            self.init(translation: column(3), rotation: simd_quatd(double3x3(column(0) / safe.x, column(1) / safe.y, column(2) / safe.z)).normalized, scale: scale)
        }

        var matrix: double4x4 {
            let turn = double3x3(rotation)
            return double4x4(SIMD4(turn[0] * scale.x, 0), SIMD4(turn[1] * scale.y, 0), SIMD4(turn[2] * scale.z, 0), SIMD4(translation, 1))
        }

        func mixed(with other: Pose, _ amount: Double) -> Pose {
            Pose(translation: translation + (other.translation - translation) * amount, rotation: simd_slerp(rotation, other.rotation, amount),
                 scale: scale + (other.scale - scale) * amount)
        }

        /// Straight from one turn to the other, as animations are laid over each other.
        static func between(_ a: simd_quatd, _ b: simd_quatd, _ amount: Double) -> simd_quatd {
            let end = simd_dot(a.vector, b.vector) < 0 ? -b.vector : b.vector, mixed = a.vector + (end - a.vector) * amount
            return simd_length(mixed) > 1e-12 ? simd_quatd(vector: simd_normalize(mixed)) : a
        }

        func laid(under other: Pose, _ amount: Double) -> Pose {
            amount == 1 ? other : Pose(translation: translation + (other.translation - translation) * amount, rotation: Self.between(rotation, other.rotation, amount),
                                       scale: scale + (other.scale - scale) * amount)
        }

        /// Adds what changed between `rest` and `other`; an amount above one exaggerates it.
        func adding(from rest: Pose, to other: Pose, _ amount: Double) -> Pose {
            Pose(translation: translation + (other.translation - rest.translation) * amount,
                 rotation: rotation * Self.between(simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), rest.rotation.inverse * other.rotation, amount), scale: scale + (other.scale - rest.scale) * amount)
        }
    }

    public struct Joint: Sendable {
        public let name: String, parent: Int
        /// The place the mesh was drawn for, and the one it is in when nothing moves it.
        public let bind: Pose, rest: Pose
        /// Moved by the chain it is in, not by the joint above.
        public var isHelper = false
        public var sway: SceneJointSway? = nil
        public var reach = Reach()

        public init(name: String, parent: Int, bind: Pose, rest: Pose, isHelper: Bool = false, sway: SceneJointSway? = nil, reach: Reach = Reach()) {
            self.name = name; self.parent = parent; self.bind = bind; self.rest = rest; self.isHelper = isHelper; self.sway = sway; self.reach = reach
        }
    }

    public struct Attachment: Sendable { public let name: String, joint: Int, transform: double4x4 }

    public struct Animation: Sendable {
        public enum Mode: String, Sendable { case loop, mirror, single }
        /// One value that changes from frame to frame; nil frames leave it alone.
        public typealias Values = [Float]
        public let id: Int, name: String, mode: Mode
        public let framesPerSecond: Double, length: Int
        /// `tracks[joint][frame]`; empty for a joint the animation does not move.
        public let tracks: [[Pose]]
        public var goals: [[Pose]] = [], constraints: [Values] = [], channels: [Values] = [], alphas: [Values] = [], orders: [Values] = []
        public var morphs: [(target: Int, weights: Values)] = [], variants: [(set: Int, choices: [UInt16])] = []
        public var flags = 0, start = 0, end = 0, root: Int?
        public var events: [(time: Double, name: String)] = []
        public var duration: Double { Double(length) / framesPerSecond }

        public init(id: Int, name: String, mode: Mode, framesPerSecond: Double, length: Int, tracks: [[Pose]]) {
            self.id = id; self.name = name; self.mode = mode; self.framesPerSecond = framesPerSecond; self.length = length; self.tracks = tracks
        }

        /// How many frames in it is after so many seconds.
        public func position(_ time: Double) -> Double {
            let last = Double(max(1, length))
            var position = max(0, time) * framesPerSecond
            switch mode {
            case .loop: position = position.truncatingRemainder(dividingBy: last)
            case .mirror:
                position = position.truncatingRemainder(dividingBy: last * 2)
                if position > last { position = last * 2 - position }
            case .single: position = min(position, last)
            }
            return position
        }

        /// The frames before and after a time, and how far it is from one to the other.
        func moment(_ time: Double) -> (before: Int, after: Int, part: Double) {
            let position = position(time)
            let before = min(Int(position), max(0, length - 1)), after = before + 1
            return (before, after < length ? after : flags & 4 != 0 ? 0 : flags & 8 != 0 ? before : after, position - Double(before))
        }

        static func pose(_ frames: [Pose], _ moment: (before: Int, after: Int, part: Double)) -> Pose? {
            guard !frames.isEmpty else { return nil }
            let before = frames[min(moment.before, frames.count - 1)]
            return moment.part == 0 ? before : before.mixed(with: frames[min(moment.after, frames.count - 1)], moment.part)
        }

        static func value(_ frames: Values, _ moment: (before: Int, after: Int, part: Double)) -> Double? {
            guard !frames.isEmpty else { return nil }
            let before = Double(frames[min(moment.before, frames.count - 1)])
            return before + (Double(frames[min(moment.after, frames.count - 1)]) - before) * moment.part
        }
    }

    /// One animation as a layer of the scene plays it.
    public struct Playing: Sendable {
        public var animation: Int, time: Double, blend: Double, isAdditive: Bool
        public init(animation: Int, time: Double, blend: Double = 1, isAdditive: Bool = false) {
            self.animation = animation; self.time = time; self.blend = blend; self.isAdditive = isAdditive
        }
    }

    public let meshes: [Mesh]
    public let joints: [Joint]
    public let animations: [Animation]
    public let attachments: [Attachment]
    public let limbs: Limbs
    /// The box around what each joint holds: half its size and its place beside the joint.
    public let boxes: [(half: SIMD3<Double>, place: double4x4)]
    /// Which joints lie in front of which, if the file says so.
    public let orders: [Int]?
    public let variants: Variants?
    public let bindPlaces: [double4x4]
    let inverseBind: [double4x4]

    /// Parts of a picture of which only one of several is there at a time.
    public struct Variants: Sendable {
        public let names: [(id: UInt64, name: String, usual: Int)], choices: [[(id: UInt64, name: String)]], pieces: [UInt32]
    }

    public init(meshes: [Mesh] = [], joints: [Joint] = [], animations: [Animation] = [], attachments: [Attachment] = [], limbs: Limbs = Limbs(),
                boxes: [(half: SIMD3<Double>, place: double4x4)] = [], orders: [Int]? = nil, variants: Variants? = nil) {
        self.meshes = meshes; self.joints = joints; self.animations = animations; self.attachments = attachments
        self.limbs = limbs; self.boxes = boxes; self.orders = orders; self.variants = variants
        bindPlaces = Self.world(joints, joints.map(\.bind))
        inverseBind = bindPlaces.map { abs(simd_determinant($0)) > 1e-30 ? $0.inverse : matrix_identity_double4x4 }
    }

    /// The box around everything, as the file tells it. Where it tells none, it counts as far larger than any scene.
    public var bounds: (half: SIMD3<Double>, place: double4x4) {
        let own = meshes.map { $0.bounds ?? (.zero, .zero) }
        var low = own.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1.low) }, high = own.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1.high) }
        if !(low.x < high.x) { low = SIMD3(repeating: -131_072); high = -low }
        var place = matrix_identity_double4x4
        place.columns.3 = SIMD4((low + high) / 2, 1)
        return ((high - low) / 2, place)
    }

    static func world(_ joints: [Joint], _ poses: [Pose]) -> [double4x4] {
        var output: [double4x4] = []
        output.reserveCapacity(joints.count)
        for (index, joint) in joints.enumerated() {
            let local = poses[index].matrix
            output.append(joint.parent >= 0 && joint.parent < index ? output[joint.parent] * local : local)
        }
        return output
    }

    /// Where every joint is while the given animations play, in the model's own space.
    public func placements(_ playing: [Playing]) -> [double4x4] {
        var stance = Stance(self)
        return stand(playing, &stance)
    }

    /// The same joints with some of them held at a place beside the joint above; what hangs on them comes along.
    public func placements(_ placements: [double4x4], holding held: [Int: double4x4]) -> [double4x4] {
        var output = placements
        for (index, joint) in joints.enumerated() {
            let hasParent = joint.parent >= 0 && joint.parent < index
            let above = hasParent ? placements[joint.parent] : matrix_identity_double4x4
            let own = held[index] ?? (abs(simd_determinant(above)) > 1e-30 ? above.inverse * placements[index] : placements[index])
            output[index] = hasParent ? output[joint.parent] * own : own
        }
        return output
    }

    /// The matrices that move the mesh from where it was drawn to where the joints are.
    public func skin(_ placements: [double4x4]) -> [double4x4] { zip(placements, inverseBind).map { $0 * $1 } }

    public func attachment(named name: String, _ placements: [double4x4]) -> double4x4? {
        attachments.first { $0.name == name }.map { placements[$0.joint] * $0.transform }
    }
}
