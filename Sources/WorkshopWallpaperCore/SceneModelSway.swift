import Foundation
import simd

/// How a joint swings after what it hangs on, as a scene describes it.
public struct SceneJointSway: Sendable, Equatable {
    public struct Axes: Sendable, Equatable {
        public var x = false, y = false, z = false
        public init(_ x: Bool = false, _ y: Bool = false, _ z: Bool = false) { self.x = x; self.y = y; self.z = z }
        public subscript(index: Int) -> Bool {
            get { index == 0 ? x : index == 1 ? y : z }
            set { if index == 0 { x = newValue } else if index == 1 { y = newValue } else { z = newValue } }
        }
    }
    public struct Limits: Sendable, Equatable { public var least: SIMD3<Double>, most: SIMD3<Double> }

    public var isTurning = false, isMoving = false
    /// A joint that is not stiff keeps the way it was pushed; a stiff one is drawn back to its place.
    public var isLoose = false
    public var gravity: SIMD3<Double>?
    public var mass = 1000.0, tip = SIMD3<Double>()
    public var turnStiffness = 0.0, moveStiffness = 0.0, turnFriction = 0.0, moveFriction = 0.0
    /// How much of the movement of what it hangs on it lags behind.
    public var turnLag = 1.0, moveLag = 1.0
    public var reach = 0.0
    public var angles: Limits?
    /// The most it turns in one picture, in degrees.
    public var speedLimit: Double?
    public var heldTurns = Axes(), heldMoves = Axes()

    public init() {}

    /// Files of format 25 and before were made for joints that turn faster.
    mutating func adaptFromOlderFile() {
        guard isTurning else { return }
        guard isLoose else { turnLag *= 0.7; turnStiffness *= 0.75; return }
        if gravity != nil {
            if !isMoving { mass *= turnLag * 6 }
            turnFriction *= 2 / 3
        }
        turnLag *= 0.5
    }

    public init?(_ settings: [String: Any]) {
        func flag(_ key: String) -> Bool { settings[key] as? Bool == true }
        func number(_ key: String) -> Double? { (settings[key] as? NSNumber)?.doubleValue }
        func vector(_ key: String) -> SIMD3<Double>? {
            guard let text = settings[key] as? String else { return nil }
            let numbers: [Double] = text.split(separator: " ").map { Double($0) ?? 0 } + [0, 0, 0]
            return SIMD3(numbers[0], numbers[1], numbers[2])
        }
        func held(_ keys: [String]) -> Axes {
            let values = keys.map { settings[$0] as? Bool }
            guard !values.contains(nil) else { return Axes() }
            return Axes(values[0] == false, values[1] == false, values[2] == false)
        }
        isTurning = flag("r"); isMoving = flag("t"); isLoose = flag("re")
        guard isTurning || isMoving, isLoose || flag("se") else { return nil }
        if flag("ge") { gravity = vector("gd") ?? .zero }
        mass = number("m") ?? mass; tip = vector("tp") ?? tip; reach = number("tm") ?? reach
        turnStiffness = number("rs") ?? 0; moveStiffness = number("ts") ?? 0
        turnFriction = number("rf") ?? 0; moveFriction = number("tf") ?? 0
        turnLag = number("ri").map { min(1, max(0, 1 - $0 / 100)) } ?? 1; moveLag = number("ti").map { min(1, max(0, 1 - $0 / 100)) } ?? 1
        if flag("la") { angles = Limits(least: vector("lamin") ?? .zero, most: vector("lamax") ?? .zero) }
        if flag("lt") { speedLimit = number("ltmax") ?? 0 }
        heldTurns = held(["rax", "ray", "raz"]); heldMoves = held(["tax", "tay", "taz"])
        guard ([mass, reach, turnStiffness, moveStiffness, turnFriction, moveFriction] + [tip.x, tip.y, tip.z]).allSatisfy(\.isFinite) else { return nil }
    }

}

/// How far a joint has swung, and how it goes on from there.
public struct SceneJointSwing: Sendable {
    var spin = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), angles = SIMD3<Double>()
    var offset = SIMD3<Double>(), speed = SIMD3<Double>()

    public init() {}

    /// A push from a script; the turn is in degrees.
    public mutating func push(_ move: SIMD3<Double>, turn: SIMD3<Double>) {
        speed += move
        spin = spin * Self.turn(turn * .pi / 180)
    }

    private static let still = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)

    private static func turn(_ angles: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: angles.z, axis: SIMD3(0, 0, 1)) * simd_quatd(angle: angles.y, axis: SIMD3(0, 1, 0)) * simd_quatd(angle: angles.x, axis: SIMD3(1, 0, 0))
    }

    private static func angles(_ turn: simd_quatd) -> SIMD3<Double> {
        let m = double3x3(turn), x = atan2(m[1].z, m[2].z), y = atan2(-m[0].z, (m[1].z * m[1].z + m[2].z * m[2].z).squareRoot())
        return SIMD3(x, y, atan2(sin(x) * m[2].x - cos(x) * m[1].x, cos(x) * m[1].y - sin(x) * m[2].y))
    }

    /// The shorter way from one turn to another; an amount above one goes past it.
    private static func between(_ a: simd_quatd, _ b: simd_quatd, _ amount: Double) -> simd_quatd {
        var near = simd_dot(a.vector, b.vector), end = b.vector
        if near < 0 { near = -near; end = -end }
        if near > 0.9999999 { return simd_quatd(vector: a.vector * (1 - amount) + end * amount) }
        let angle = acos(near)
        return simd_quatd(vector: (a.vector * sin((1 - amount) * angle) + end * sin(amount * angle)) / sin(angle))
    }

    private static func turn(from a: SIMD3<Double>, to b: SIMD3<Double>) -> simd_quatd {
        let near = dot(a, b)
        if near >= 0.9999999 { return still }
        if near < -0.9999999 {
            var axis = cross(a, SIMD3(0, 0, 1))
            if length_squared(axis) < 1e-7 { axis = cross(a, SIMD3(1, 0, 0)) }
            return simd_quatd(angle: .pi, axis: normalize(axis))
        }
        let size = (2 * (1 + near)).squareRoot()
        return simd_quatd(real: size / 2, imag: cross(a, b) / size)
    }

    private static func wrapped(_ angle: Double) -> Double {
        angle >= 0 ? fmod(angle + .pi, 2 * .pi) - .pi : fmod(angle - .pi, 2 * .pi) + .pi
    }

    /// Where the joint is after `delta` seconds, seen from where it would be without swinging.
    /// `now` is that place in the scene, `before` where it was in the last picture, swing and all; `scale` how large the layer is.
    mutating func step(_ sway: SceneJointSway, _ delta: Double, now: double4x4, before: double4x4, scale: Double) -> double4x4 {
        func turning(_ matrix: double4x4) -> double3x3 { double3x3(SIMD3(matrix[0].x, matrix[0].y, matrix[0].z), SIMD3(matrix[1].x, matrix[1].y, matrix[1].z), SIMD3(matrix[2].x, matrix[2].y, matrix[2].z)) }
        func place(_ matrix: double4x4) -> SIMD3<Double> { SIMD3(matrix[3].x, matrix[3].y, matrix[3].z) }
        let time = min(delta, 1.0 / 15), axes = turning(now), size = abs(axes.determinant)
        guard time > 0, size > 1e-30, size.isFinite else { return matrix_identity_double4x4 }
        let inside = axes.inverse, moved = place(now) - place(before)
        if sway.isMoving { move(sway, time, axes, moved, scale) }
        let shift = inside * offset
        if sway.isTurning {
            let tip = inside * (turning(before) * sway.tip - moved) - shift
            turn(sway, time, tip: tip, pull: sway.gravity.map { inside * $0 * sway.mass })
        }
        guard [shift.x, shift.y, shift.z, angles.x, angles.y, angles.z, spin.real, speed.x, speed.y, speed.z].allSatisfy({ $0.isFinite && abs($0) < 1e9 }) else {
            self = SceneJointSwing()
            return matrix_identity_double4x4
        }
        return SceneModel.Pose(translation: shift, rotation: Self.turn(angles)).matrix
    }

    private mutating func move(_ sway: SceneJointSway, _ time: Double, _ axes: double3x3, _ moved: SIMD3<Double>, _ scale: Double) {
        if let gravity = sway.gravity { speed += gravity * (time * sway.mass * 1000) }
        offset -= (offset + moved) * sway.moveLag
        var half = speed
        if !sway.isLoose, sway.moveStiffness > 0 {
            let pull = sway.moveStiffness * time / 2, ease = 1 / (pull * time / 2 + 1)
            half = speed * ease - offset * (pull * ease)
            speed = half * 2 - speed
        }
        offset += half * time
        let held = sway.heldMoves
        switch (0..<3).filter({ held[$0] }).count {
        case 1:
            let across = held.x ? cross(axes[1], axes[2]) : held.y ? cross(axes[2], axes[0]) : cross(axes[0], axes[1]), size = length_squared(across)
            offset -= across * (dot(across, offset) / size); speed -= across * (dot(across, speed) / size)
        case 2:
            let along = normalize(!held.x ? axes[0] : !held.y ? axes[1] : axes[2])
            offset = along * dot(along, offset); speed = along * dot(along, speed)
        case 3: offset = .zero; speed = .zero
        default: break
        }
        let reach = sway.reach * scale, far = length(offset)
        if reach > 0, far > 0, far >= reach {
            let away = offset / far
            offset = away * reach
            speed -= away * max(0, dot(away, speed))
        }
        speed -= speed * min(1, time * sway.moveFriction)
    }

    private mutating func turn(_ sway: SceneJointSway, _ time: Double, tip: SIMD3<Double>, pull: SIMD3<Double>?) {
        let held = sway.heldTurns, free = SIMD3(held.x ? 0.0 : 1, held.y ? 0 : 1, held.z ? 0 : 1)
        let turnsOneWay = free.sum() == 1, isHinge = turnsOneWay && sway.angles != nil
        // The same for every number of pictures a second.
        let ratio = time * 60, once = min(1, sway.turnFriction / 60)
        var friction = once * ratio, pace = ratio
        if ratio != 1, once > 1.1920929e-07 { friction = 1 - pow(1 - once, ratio); pace = friction / once }

        // Its tip stays behind while the rest of it goes on.
        let own = simd_act(Self.turn(angles), sway.tip), least = 1.1754944e-38
        if turnsOneWay {
            let a = own * (1 - free), b = tip * (1 - free)
            if length_squared(a) > max(least, length_squared(own) * 1.4210855e-14), length_squared(b) > max(least, length_squared(tip) * 1.4210855e-14) {
                angles += free * (atan2(dot(free, cross(a, b)), dot(a, b)) * sway.turnLag)
            }
        } else if length_squared(own) > least, length_squared(tip) > least {
            angles = Self.angles(Self.between(Self.still, Self.turn(from: normalize(own), to: normalize(tip)), sway.turnLag) * Self.turn(angles))
        }
        limit(sway, isHinge)

        if let pull, length_squared(sway.tip) > least {
            let hangs = simd_act(Self.turn(angles), sway.tip), way = normalize(hangs), leaning = hangs - (pull - way * dot(pull, way))
            if length_squared(leaning) > least { spin = Self.between(Self.still, Self.turn(from: normalize(leaning), to: way), time) * spin }
        }
        if isHinge {
            let vector = SIMD4(free * spin.imag, spin.real)
            spin = length_squared(vector) > 1.4210855e-14 ? simd_quatd(vector: normalize(vector)) : Self.still
        }
        if !sway.isLoose { spin = Self.between(Self.still, Self.turn(angles).conjugate, min(1, sway.turnStiffness * .pi / 180 * time)) * spin }
        if let most = sway.speedLimit {
            if most < 180 {
                let real = copysign(max(abs(spin.real), 1e-6), spin.real), edge = tan(max(0, most) * .pi / 360) * abs(real)
                spin = simd_quatd(real: real, imag: simd_clamp(spin.imag, SIMD3(repeating: -edge), SIMD3(repeating: edge)))
            }
            spin = length_squared(spin.vector) > 0 ? spin.normalized : Self.still
        }

        let start = angles
        if isHinge {
            let along = dot(free, spin.imag)
            angles += free * (2 * atan2(spin.real < 0 ? -along : along, abs(spin.real)) * pace)
        } else { angles = Self.angles(Self.between(Self.still, spin, pace) * Self.turn(angles)) }
        let wanted = limit(sway, isHinge)
        if let wanted {
            var stopped = SceneJointSway.Axes(wanted.x != angles.x, wanted.y != angles.y, wanted.z != angles.z)
            if let limits = sway.angles {
                for index in 0..<3 where start[index] != angles[index] && (angles[index] == limits.least[index] || angles[index] == limits.most[index]) { stopped[index] = true }
            }
            if stopped.x || stopped.y || stopped.z, pace > 0 {
                // What ran into its limit has no speed left there.
                let from = SIMD3(stopped.x ? angles.x : start.x, stopped.y ? angles.y : start.y, stopped.z ? angles.z : start.z)
                spin = Self.between(Self.still, Self.turn(angles) * Self.turn(from).conjugate, 1 / pace)
            }
        }
        spin = Self.between(spin, Self.still, friction)
    }

    /// Keeps the angles where they may be. Returns what they were before, or nil when nothing limits them.
    @discardableResult private mutating func limit(_ sway: SceneJointSway, _ isHinge: Bool) -> SIMD3<Double>? {
        let held = sway.heldTurns
        guard sway.angles != nil || held.x || held.y || held.z else { return nil }
        if held.x, !held.y, held.z, abs(angles.x) > .pi / 2, abs(angles.z) > .pi / 2 {
            angles = SIMD3(Self.wrapped(angles.x + .pi), Self.wrapped(.pi - angles.y), Self.wrapped(angles.z + .pi))
        }
        if !sway.isLoose, !isHinge { for index in 0..<3 where !held[index] { angles[index] = Self.wrapped(angles[index]) } }
        let wanted = angles
        if let limits = sway.angles { angles = simd_min(simd_max(angles, limits.least), limits.most) }
        for index in 0..<3 where held[index] { angles[index] = 0 }
        return wanted
    }
}
