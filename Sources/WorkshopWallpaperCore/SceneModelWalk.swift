import Foundation
import simd

/// Animations that walk: the way they go moves the layer, and the model stays where it stands.
extension SceneModel {
    private struct Stride {
        let place: SIMD3<Double>, facing: SIMD3<Double>
        /// Turns a point from the start's facing to this one's.
        var turn: double3x3 { double3x3(SIMD3(facing.z, 0, -facing.x), SIMD3(0, 1, 0), facing) }
    }

    private static func position(_ matrix: double4x4) -> SIMD3<Double> { SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z) }

    private static func facing(_ turn: simd_quatd, from start: simd_quatd) -> SIMD3<Double> {
        var way = (turn * start.inverse).act(SIMD3(0, 0, 1))
        way.y = 0
        return length(way) > 1e-9 ? normalize(way) : SIMD3(0, 0, 1)
    }

    /// Where the joint that leads is at a frame, in the model's own space.
    private func lead(_ animation: Animation, _ root: Int, _ time: Double) -> Pose {
        var output = matrix_identity_double4x4, next = root
        let moment = animation.moment(time)
        while joints.indices.contains(next) {
            let pose = animation.tracks.indices.contains(next) ? Animation.pose(animation.tracks[next], moment) ?? joints[next].rest : joints[next].rest
            output = pose.matrix * output
            next = joints[next].parent
        }
        return Pose(output)
    }

    private static func parts(_ flags: Int) -> (mask: SIMD3<Double>, turns: Bool) {
        (SIMD3(flags & 0x800 != 0 ? 1 : 0, flags & 0x1000 != 0 ? 1 : 0, flags & 0x2000 != 0 ? 1 : 0), flags & 0x8000 != 0)
    }

    /// How far the animations have walked from one time to another.
    public func walk(_ playing: [Playing], _ steps: [(from: Double, to: Double)]) -> (move: SIMD3<Double>, turn: Double) {
        var move = SIMD3<Double>(), turn = 0.0
        for (number, (layer, step)) in zip(playing, steps).enumerated() {
            guard let animation = animations.first(where: { $0.id == layer.animation }), let root = animation.root, joints.indices.contains(root), step.from != step.to else { continue }
            let (mask, turns) = Self.parts(animation.flags)
            guard turns || mask != .zero else { continue }
            var share = layer.blend
            for later in playing[(number + 1)...] where !later.isAdditive { share *= 1 - later.blend }
            guard abs(share) > 0.0001 else { continue }
            let start = Double(animation.start) / animation.framesPerSecond, end = Double(animation.end) / animation.framesPerSecond, reference = lead(animation, root, start)
            func stride(_ time: Double) -> Stride {
                let pose = lead(animation, root, time)
                return Stride(place: pose.translation, facing: Self.facing(pose.rotation, from: reference.rotation))
            }
            func between(_ a: Stride, _ b: Stride) -> (SIMD3<Double>, Double) {
                let way = b.turn.transpose * ((b.place - a.place) - b.turn * reference.translation + a.turn * reference.translation)
                return (way * mask, turns ? atan2(b.facing.x * a.facing.z - b.facing.z * a.facing.x, a.facing.x * b.facing.x + a.facing.z * b.facing.z) : 0)
            }
            let duration = animation.duration, rounds = animation.mode == .loop && duration > 0 ? Int((step.to / duration).rounded(.down) - (step.from / duration).rounded(.down)) : 0
            let before = stride(step.from), now = stride(step.to)
            var parts: [(SIMD3<Double>, Double)] = []
            if rounds == 0 { parts = [between(before, now)] } else {
                // The last frame itself, not the first one after it.
                let first = stride(start), last = stride(max(0, end - 1e-9)), (out, back) = rounds > 0 ? (last, first) : (first, last)
                parts = [between(before, out), between(back, now)]
                let whole = between(back, out)
                parts.append((whole.0 * Double(abs(rounds) - 1), whole.1 * Double(abs(rounds) - 1)))
            }
            for part in parts { move += part.0 * share; turn += part.1 * share }
        }
        return (move, turn)
    }

    /// Takes the way an animation goes out of the pose of the joint that leads.
    func hold(_ animation: Animation, _ poses: inout [Pose], _ blend: Double) {
        guard let root = animation.root, poses.indices.contains(root), animation.tracks.indices.contains(root) else { return }
        let (mask, turns) = Self.parts(animation.flags)
        guard turns || mask != .zero, let start = Animation.pose(animation.tracks[root], animation.moment(Double(animation.start) / animation.framesPerSecond)) else { return }
        let back = Stride(place: .zero, facing: Self.facing(poses[root].rotation, from: start.rotation)).turn.transpose
        poses[root].translation += mask * (start.translation - poses[root].translation) * blend
        guard turns else { return }
        if mask.x == 0, mask.z == 0 { poses[root].translation = back * poses[root].translation }
        poses[root].rotation = Pose.between(simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), simd_quatd(back), blend) * poses[root].rotation
    }
}
