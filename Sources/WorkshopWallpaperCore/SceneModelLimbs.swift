import Foundation
import simd

/// Joints that work together so that the last one gets where it should be: arms, legs, ropes.
extension SceneModel {
    /// What a joint does as part of a chain.
    public struct Reach: Sendable, Equatable {
        /// How far it may bend beside the joint before it, in radians.
        public var low: Double?, high = 0.0
        /// The distance over which the last joint turns to a goal it cannot get to.
        public var turnsWithin: Double?
        public var stretches = false, isFree = false
        public var gravity = SIMD3<Double>(), friction = 0.0
        public init() {}
        init(_ settings: [String: Any]) {
            func flag(_ key: String) -> Bool { (settings[key] as? NSNumber)?.boolValue ?? false }
            func number(_ key: String) -> Double? { (settings[key] as? NSNumber)?.doubleValue ?? (settings[key] as? String).flatMap(Double.init) }
            let swings = (flag("r") || flag("t")) && (flag("se") || flag("re"))
            guard !swings else { return }
            if flag("ikr") { turnsWithin = max(1, number("ikrd") ?? 50) }
            if flag("ikce"), !flag("ik") { low = number("ikrminl") ?? 0; high = number("ikrmaxl") ?? 0 }
            stretches = flag("ikse"); isFree = flag("ikfe")
            if flag("ge") {
                let numbers: [Double] = (settings["gd"] as? String ?? "").split(separator: " ").map { Double($0) ?? 0 } + [0, 0, 0]
                gravity = SIMD3(numbers[0], numbers[1], numbers[2]) * (number("m") ?? 1000)
            }
            let part = (number("tf") ?? 0) / 100
            friction = min(1, max(0, part * part))
        }
    }

    /// Where the last joint of a chain should be, or the side it bends to.
    public struct Goal: Sendable {
        public let joint: Int, isPole: Bool, rest: Pose
        public init(joint: Int, isPole: Bool = false, rest: Pose) { self.joint = joint; self.isPole = isPole; self.rest = rest }
    }
    /// Holds a joint or a goal at another joint, as strongly as an animation says.
    public struct Constraint: Sendable { public let joint: Int, weight: Int, target: Int, flags: Int, start: Double, range: Double }
    public struct Chain: Sendable {
        public struct Branch: Sendable {
            public let end: Int, flags: Int, longest: Double, shortest: Double, joints: [Int]
            public init(end: Int, flags: Int, longest: Double, shortest: Double, joints: [Int]) {
                self.end = end; self.flags = flags; self.longest = longest; self.shortest = shortest; self.joints = joints
            }
            var hasGoal: Bool { flags & 1 != 0 }
            var isRope: Bool { flags & 4 != 0 }
        }
        public struct Segment: Sendable {
            public let start: Int, branches: [Branch]
            public init(start: Int, branches: [Branch]) { self.start = start; self.branches = branches }
        }
        public let first: Int, segments: [Segment]
        public init(first: Int, segments: [Segment]) { self.first = first; self.segments = segments }
    }
    public struct Limbs: Sendable {
        public var goals: [Goal] = [], constraints: [Constraint] = [], chains: [Chain] = []
        public var lengths: [Double] = [], ways: [[Int: SIMD3<Double>]] = []
        public init(goals: [Goal] = [], constraints: [Constraint] = [], chains: [Chain] = [], lengths: [Double] = [], ways: [[Int: SIMD3<Double>]] = []) {
            self.goals = goals; self.constraints = constraints; self.chains = chains; self.lengths = lengths; self.ways = ways
        }
    }

    /// What stays from one picture to the next, and what the animations say beside the places of the joints.
    public struct Stance: Sendable {
        public fileprivate(set) var places: [double4x4], swings: [SceneJointSwing]
        /// Where each joint would be if nothing swung.
        public fileprivate(set) var still: [double4x4]?
        fileprivate var before: [double4x4]?, ropes: [Int: SIMD3<Double>] = [:]
        public var alphas: [Double], channels = [Double](repeating: 0, count: 16), morphs: [Double]
        public fileprivate(set) var orders: [Double]?
        public fileprivate(set) var variants: [(choice: Int, strength: Double)]

        public init(_ model: SceneModel) {
            places = SceneModel.world(model.joints, model.joints.map(\.rest)); swings = model.joints.map { _ in SceneJointSwing() }
            alphas = model.joints.map { _ in 1 }; morphs = model.meshes.first?.morphs?.targets.map { _ in 0 } ?? []
            variants = model.variants?.names.map { ($0.usual, 1) } ?? []
        }

        public mutating func push(_ joint: Int, move: SIMD3<Double>, turn: SIMD3<Double>) { swings[joint].push(move, turn: turn) }
        /// Joints that were put somewhere else after the picture's own step swing on from there.
        public mutating func settle(_ placements: [double4x4], in layer: double4x4) {
            places = placements
            if before != nil { before = placements.map { layer * $0 } }
        }
        public mutating func rest(_ joint: Int) { swings[joint] = SceneJointSwing() }
    }

    private static let tiny = 1.1920929e-7

    /// Lays the animations over each other and puts every joint where it belongs.
    @discardableResult
    public func stand(_ playing: [Playing], _ stance: inout Stance, in layer: double4x4 = matrix_identity_double4x4, _ delta: Double = 0) -> [double4x4] {
        var poses = joints.map(\.rest), goals = limbs.goals.map(\.rest), weights = limbs.constraints.map { _ in 0.0 }
        let base = orders?.map(Double.init)
        stance.alphas = joints.map { _ in 1 }; stance.channels = [Double](repeating: 0, count: 16); stance.morphs = stance.morphs.map { _ in 0 }; stance.orders = nil
        var isMoved = false
        for layer in playing {
            guard let animation = animations.first(where: { $0.id == layer.animation }) else { continue }
            isMoved = true
            guard layer.blend != 0 else { continue }
            let moment = animation.moment(layer.time), blend = layer.blend
            func lay(_ pose: inout Pose, _ rest: Pose, _ frames: [Pose]) {
                guard let sample = Animation.pose(frames, moment) else { return }
                pose = layer.isAdditive ? pose.adding(from: rest, to: sample, blend) : pose.laid(under: sample, blend)
            }
            for index in joints.indices where animation.tracks.indices.contains(index) { lay(&poses[index], joints[index].rest, animation.tracks[index]) }
            hold(animation, &poses, blend)
            for index in goals.indices where animation.goals.indices.contains(index) { lay(&goals[index], limbs.goals[index].rest, animation.goals[index]) }
            func lay(_ values: inout [Double], _ tracks: [Animation.Values], _ add: (Double, Double) -> Double) {
                for index in values.indices where tracks.indices.contains(index) {
                    guard let sample = Animation.value(tracks[index], moment) else { continue }
                    values[index] = layer.isAdditive ? add(values[index], sample) : values[index] + (sample - values[index]) * blend
                }
            }
            func kept(_ value: Double, _ a: Double, _ b: Double) -> Double { min(max(a, b), max(min(a, b), value)) }
            lay(&weights, animation.constraints) { $0 + $1 * blend }
            lay(&stance.channels, animation.channels) { $0 + $1 * blend }
            lay(&stance.alphas, animation.alphas) { kept($0 + ($1 - 1) * blend, $0, $1) }
            for (target, track) in animation.morphs where stance.morphs.indices.contains(target) {
                guard let sample = Animation.value(track, moment) else { continue }
                let now = stance.morphs[target], own = sample * blend
                stance.morphs[target] = !layer.isAdditive ? now + (sample - now) * blend : abs(sample) >= Self.tiny ? kept(now + own, now, own) : now
            }
            if let base, !animation.orders.isEmpty {
                var orders = stance.orders ?? base
                for index in orders.indices where animation.orders.indices.contains(index) && !animation.orders[index].isEmpty {
                    let track = animation.orders[index], sample = Double(track[min(moment.before, track.count - 1)])
                    orders[index] = layer.isAdditive ? kept(orders[index] + (sample - base[index]) * blend, orders[index], sample) : orders[index] + (sample - orders[index]) * blend
                }
                stance.orders = orders
            }
            if !layer.isAdditive {
                for (set, choices) in animation.variants where stance.variants.indices.contains(set) && !choices.isEmpty {
                    let strength = stance.variants[set].strength * (1 - blend)
                    stance.variants[set] = strength <= blend ? (Int(choices[min(moment.before, choices.count - 1)]), blend) : (stance.variants[set].choice, strength)
                }
            }
        }

        let scale = (0..<3).reduce(0) { $0 + length(layer[$1]) } / 3, sways = joints.contains { $0.sway != nil }
        var goalPlaces = goals.map { Pose(translation: $0.translation, rotation: $0.rotation).matrix }, still: [double4x4] = []
        for (index, joint) in joints.enumerated() {
            let hasParent = joint.parent >= 0 && joint.parent < index, chain = isMoved ? limbs.chains.first { $0.first == index } : nil
            if isMoved, joint.isHelper, chain == nil {
                // Where its chain has put it.
                if sways { still.append(stance.places[index]) }
                continue
            }
            let local = poses[index].matrix
            var place = hasParent ? stance.places[joint.parent] * local : local
            if isMoved {
                for constraint in limbs.constraints where constraint.joint == index && !joint.isHelper && stance.places.indices.contains(constraint.target) {
                    place = Self.mix(place, stance.places[constraint.target], weights.indices.contains(constraint.weight) ? weights[constraint.weight] : 0)
                }
            }
            if sways { still.append(hasParent ? still[joint.parent] * local : local) }
            if let sway = joint.sway, let before = stance.before {
                place = place * stance.swings[index].step(sway, delta, now: layer * place, before: before[index], scale: scale)
            }
            stance.places[index] = place
            if let chain { bend(chain, &stance, &goalPlaces, weights, delta) }
        }
        if sways { stance.before = stance.places.map { layer * $0 }; stance.still = still }
        return stance.places
    }

    // MARK: Chains

    private static func place(_ matrix: double4x4) -> SIMD3<Double> { SIMD3(matrix.columns.3.x, matrix.columns.3.y, matrix.columns.3.z) }
    private static func axis(_ matrix: double4x4, _ index: Int) -> SIMD3<Double> { SIMD3(matrix[index].x, matrix[index].y, matrix[index].z) }
    private static func unit(_ way: SIMD3<Double>) -> SIMD3<Double> { let size = length(way); return size > 1e-12 ? way / size : .zero }
    private static func arc(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_quatd {
        guard length(a) > 0, length(b) > 0 else { return simd_quatd(ix: 0, iy: 0, iz: 0, r: 1) }
        if dot(a, b) < -0.9999999 {
            var side = cross(a, SIMD3(0, 0, 1))
            if length_squared(side) < 1e-7 { side = cross(a, SIMD3(1, 0, 0)) }
            return simd_quatd(angle: .pi, axis: normalize(side))
        }
        return simd_quatd(from: a, to: b)
    }

    /// Between two places, each taken apart into size, angles and position.
    static func mix(_ a: double4x4, _ b: double4x4, _ amount: Double) -> double4x4 {
        guard amount != 0 else { return a }
        func parts(_ matrix: double4x4) -> (size: SIMD3<Double>, angles: SIMD3<Double>) {
            let size = SIMD3(length(axis(matrix, 0)), length(axis(matrix, 1)), length(axis(matrix, 2)))
            let m = (0..<3).map { size[$0] > 0 ? axis(matrix, $0) / size[$0] : .zero }
            let z = atan2(m[0].y, m[0].x), y = atan2(-m[0].z, (m[1].z * m[1].z + m[2].z * m[2].z).squareRoot())
            return (size, SIMD3(atan2(sin(z) * m[2].x - cos(z) * m[2].y, cos(z) * m[1].y - sin(z) * m[1].x), y, z))
        }
        let from = parts(a)
        var to = parts(b)
        for index in 0..<3 where to.angles[index] - from.angles[index] > .pi { to.angles[index] -= .pi }
        return Pose(angles: from.angles + (to.angles - from.angles) * amount, translation: place(a) + (place(b) - place(a)) * amount, scale: from.size + (to.size - from.size) * amount).matrix
    }

    private func bend(_ chain: Chain, _ stance: inout Stance, _ goals: inout [double4x4], _ weights: [Double], _ delta: Double) {
        let branches = chain.segments.flatMap(\.branches)
        guard !branches.isEmpty, limbs.lengths.count == joints.count else { return }
        var spots = stance.places.map(Self.place)
        func goal(_ joint: Int, isPole: Bool) -> Int? { limbs.goals.firstIndex { $0.joint == joint && $0.isPole == isPole } }
        func moved(_ matrix: double4x4, to place: SIMD3<Double>) -> double4x4 { var output = matrix; output.columns.3 = SIMD4(place, 1); return output }

        var hasRail = false
        for constraint in limbs.constraints {
            guard let index = goal(constraint.joint, isPole: false), let branch = branches.first(where: { $0.end == constraint.joint }), joints[constraint.joint].isHelper,
                  stance.places.indices.contains(constraint.target), weights.indices.contains(constraint.weight) else { continue }
            let target = stance.places[constraint.target], weight = weights[constraint.weight], from = Self.place(goals[index]), there = Self.place(target)
            if constraint.flags & 0x10000 != 0 {
                hasRail = true
                let way = Self.unit(Self.axis(target, 0)), distance = length(there - spots[chain.first]), along = dot(from - there, way)
                if distance >= branch.longest || along < 0 { goals[index] = moved(goals[index], to: from + (there - from) * weight); continue }
                var left = along, end = min(along, branch.longest - distance)
                goals[index] = Self.mix(goals[index], moved(target, to: there + way * end), weight)
                for number in stride(from: branch.joints.count - 2, through: 1, by: -1) {
                    let step = limbs.lengths[branch.joints[number + 1]]
                    left -= step
                    guard left >= 0 else { break }
                    let part = min(1, max(0, (left - constraint.start) / constraint.range))
                    guard part > 0 else { break }
                    end -= step
                    guard end >= 0 else { break }
                    let joint = branch.joints[number]
                    stance.places[joint] = Self.mix(stance.places[joint], moved(target, to: there + way * end), part * weight)
                    spots[joint] = Self.place(stance.places[joint])
                }
            } else if constraint.flags & 1 != 0 { goals[index] = moved(goals[index], to: from + (there - from) * weight) }
            else if constraint.flags & 2 != 0 {
                let way = Self.unit(Self.axis(target, 0))
                goals[index] = moved(goals[index], to: from + (there + way * dot(from - there, way) - from) * weight)
            } else { goals[index] = Self.mix(goals[index], target, weight) }
        }

        for branch in branches where branch.isRope { hang(branch, &spots, &stance, goal(branch.end, isPole: false).map { Self.place(goals[$0]) }, delta) }
        let anchor = spots[chain.first], isHung = joints[chain.first].parent >= 0
        func limited(_ joint: Int, _ way: SIMD3<Double>) -> SIMD3<Double> {
            guard let low = joints[joint].reach.low, joints[joint].parent >= 0 else { return way }
            let frame = Self.arc(SIMD3(1, 0, 0), Self.unit(spots[joint] - spots[joints[joint].parent]))
            var inside = frame.inverse.act(way)
            let flat = SIMD2(inside.x, inside.y), size = length(flat), angle = atan2(flat.y, flat.x), kept = min(max(angle, low), joints[joint].reach.high)
            inside.x = size * cos(kept); inside.y = size * sin(kept)
            return frame.act(inside)
        }
        for round in 0..<10 {
            for segment in chain.segments.reversed() {
                var wanted = SIMD3<Double>(), count = 0.0
                for branch in segment.branches.reversed() {
                    let list = branch.joints, last = list.count - 1
                    if branch.isRope { pull(branch, &spots, forward: false); wanted += spots[segment.start]; count += 1; continue }
                    var target = branch.hasGoal ? goal(branch.end, isPole: false).map { Self.place(goals[$0]) } ?? spots[branch.end] : spots[branch.end]
                    var distance = length(target - spots[segment.start])
                    let way = Self.unit(target - spots[segment.start])
                    if branch.shortest > 0, distance < branch.shortest { target = spots[segment.start] + way * branch.shortest; distance = branch.shortest }
                    var side = SIMD3<Double>()
                    if let pole = goal(branch.end, isPole: true) { let away = Self.place(goals[pole]) - target; side = away - way * dot(away, way) }
                    spots[branch.end] = target
                    if distance < branch.longest || branch.flags & 2 != 0 {
                        var gone = 0.0
                        let across = Self.unit(cross(way, side))
                        for number in stride(from: last, through: 1, by: -1) {
                            let own = spots[list[number]], size = limbs.lengths[list[number]]
                            var step = spots[list[number - 1]] - own
                            if number > 1, joints[list[number - 1]].reach.low != nil { step = -limited(list[number - 1], -Self.unit(step)) }
                            if number == last || gone + size < branch.longest / 2 {
                                if length_squared(side) > 0.01 { step -= across * dot(step, across) }
                                let lean = dot(side, step)
                                if lean < 0, length_squared(side) > 0.01 { step -= side * (2 * lean) }
                            }
                            spots[list[number - 1]] = own + Self.unit(step) * size
                            gone += size
                        }
                    } else { for number in stride(from: last, through: 1, by: -1) { spots[list[number - 1]] = spots[list[number]] - way * limbs.lengths[list[number]] } }
                    wanted += spots[segment.start]; count += 1
                }
                if count > 0 { spots[segment.start] = wanted / count }
            }
            if round == 0, hasRail {
                for constraint in limbs.constraints where constraint.flags & 0x10000 != 0 {
                    guard let branch = branches.first(where: { $0.end == constraint.joint }), stance.places.indices.contains(constraint.target) else { continue }
                    let target = stance.places[constraint.target], reach = length(Self.place(target) - anchor), way = Self.unit(Self.axis(target, 0))
                    var gone = 0.0
                    for number in 1..<max(2, min(32, branch.joints.count - 1)) where branch.joints.count > 2 {
                        gone += limbs.lengths[branch.joints[number]]
                        guard gone < reach else { break }
                        let step = spots[branch.joints[number + 1]] - spots[branch.joints[number - 1]]
                        var out = cross(cross(way, step), step)
                        if length_squared(out) >= 0.01 { out = normalize(out) }
                        let height = dot(out, spots[branch.joints[number]] - spots[branch.joints[number - 1]])
                        if height > Self.tiny { spots[branch.joints[number]] -= out * (2 * height) }
                    }
                }
            }
            if isHung { spots[chain.first] = anchor }
            var isDone = true
            for segment in chain.segments {
                for branch in segment.branches {
                    if branch.isRope { pull(branch, &spots, forward: true); continue }
                    for number in 0..<branch.joints.count - 1 {
                        let joint = branch.joints[number], next = branch.joints[number + 1]
                        var way = Self.unit(spots[next] - spots[joint])
                        if number > 0 { way = limited(joint, way) }
                        spots[next] = spots[joint] + way * limbs.lengths[next]
                    }
                    if branch.hasGoal, let goal = goal(branch.end, isPole: false), length_squared(spots[branch.end] - Self.place(goals[goal])) > 0.1 { isDone = false }
                }
            }
            if isDone { break }
        }

        // The joints lie along what is between them now.
        func put(_ joint: Int, _ axes: double3x3) {
            stance.places[joint] = double4x4(SIMD4(axes[0], 0), SIMD4(axes[1], 0), SIMD4(axes[2], 0), SIMD4(spots[joint], 1))
        }
        func bound(_ joint: Int, _ turn: simd_quatd) -> double3x3 {
            let bind = bindPlaces[joint]
            return double3x3(turn) * double3x3(Self.axis(bind, 0), Self.axis(bind, 1), Self.axis(bind, 2))
        }
        func turn(_ joint: Int, _ next: Int) -> simd_quatd { Self.arc(limbs.ways.indices.contains(joint) ? limbs.ways[joint][next] ?? .zero : .zero, Self.unit(spots[next] - spots[joint])) }
        for segment in chain.segments {
            var start = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
            for branch in segment.branches where branch.joints.count > 1 {
                start = segment.branches.count == 1 ? turn(segment.start, branch.joints[1]) : simd_slerp(start, turn(segment.start, branch.joints[1]), 1 / Double(segment.branches.count))
            }
            put(segment.start, bound(segment.start, start))
            for branch in segment.branches {
                for number in 1..<max(1, branch.joints.count - 1) { put(branch.joints[number], bound(branch.joints[number], turn(branch.joints[number], branch.joints[number + 1]))) }
                let end = joints[branch.end].reach
                if branch.hasGoal, !end.isFree, let index = goal(branch.end, isPole: false) {
                    var way = Pose(goals[index]).rotation
                    if let within = end.turnsWithin {
                        let missing = Self.place(goals[index]) - spots[branch.end], distance = length(missing)
                        if distance > 1 { way = simd_slerp(way, Self.arc(SIMD3(1, 0, 0), missing / distance), min(1, (distance - 1) / within)) }
                    }
                    put(branch.end, double3x3(way))
                } else if branch.joints.count > 2 {
                    let before = stance.places[branch.joints[branch.joints.count - 2]]
                    put(branch.end, double3x3(Self.axis(before, 0), Self.axis(before, 1), Self.axis(before, 2)))
                } else { stance.places[branch.end].columns.3 = SIMD4(spots[branch.end], 1) }
            }
        }
    }

    /// Lets the joints of a loose end fall and fly on.
    private func hang(_ branch: Chain.Branch, _ spots: inout [SIMD3<Double>], _ stance: inout Stance, _ goal: SIMD3<Double>?, _ delta: Double) {
        let list = branch.joints, settings = joints[branch.end].reach, start = spots[list[0]]
        for (number, joint) in list.enumerated().dropFirst() {
            var place = spots[joint]
            if number == list.count - 1 {
                if branch.hasGoal, let goal { place = goal }
                let away = place - start, size = length(away)
                if !settings.stretches, size > branch.longest, size > 0 { place = start + away / size * branch.longest }
            }
            let before = stance.ropes[joint] ?? place
            stance.ropes[joint] = place
            if number < list.count - 1 || settings.isFree {
                let speed = place - before
                var next = place + speed
                if delta * delta > Self.tiny {
                    if settings.friction > 0.01, length_squared(speed) > 1e-4 { next -= speed * settings.friction }
                    next += settings.gravity * (delta * delta)
                }
                place = next
            }
            spots[joint] = place
        }
    }

    /// Brings neighbours on a loose end back to their distance.
    private func pull(_ branch: Chain.Branch, _ spots: inout [SIMD3<Double>], forward: Bool) {
        let list = branch.joints, settings = joints[branch.end].reach, far = length(spots[branch.end] - spots[list[0]])
        let stretch = settings.stretches && far > branch.longest && branch.longest > 0 ? far / branch.longest : 1
        let pairs = Array(1..<list.count)
        for number in forward ? pairs : pairs.reversed() {
            let a = list[number - 1], b = list[number], step = spots[b] - spots[a], size = length(step), error = size - limbs.lengths[b] * stretch
            guard abs(error) > 0.001 else { continue }
            let way = size < 0.01 ? SIMD3(0.707, 0.707, 0) : step / size
            let isHeldA = number == 1, isHeldB = number == list.count - 1 && !settings.isFree
            if isHeldA, isHeldB { continue }
            spots[a] += way * (isHeldA ? 0 : isHeldB ? error : error / 2)
            spots[b] -= way * (isHeldB ? 0 : isHeldA ? error : error / 2)
        }
    }
}
