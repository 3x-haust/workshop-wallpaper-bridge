import Foundation
import simd
import WorkshopWallpaperCore

/// A path where the particles of one system see it.
struct SceneEngineWay {
    let path: ScenePath, places: [SIMD3<Double>], matrix: double4x4
    init?(_ path: ScenePath, _ matrix: double4x4) {
        guard path.length.isFinite, path.length > 1e-6, (0..<4).allSatisfy({ column in (0..<4).allSatisfy { matrix[column][$0].isFinite } }) else { return nil }
        self.path = path; self.matrix = matrix; places = path.placed(matrix)
    }
    func at(_ share: Double) -> (position: SIMD3<Double>, way: SIMD3<Double>) {
        let own = path.at(share, wraps: false)
        return (SceneEngineParticles.apply(matrix, own.position, 1), SceneEngineParticles.apply(matrix, own.way, 0))
    }
    func nearest(_ point: SIMD3<Double>, _ from: Double, _ to: Double) -> Double { path.nearest(point, in: places, from: from, to: to) }
}

/// The parts of another layer's picture that can be seen, for particles that start there.
struct SceneEngineCutout {
    struct Spot { var place: SIMD2<Double>, color: SIMD3<Double>, joint = 0 }
    var spots: [Spot] = []
    /// From the layer to the scene, one for each joint, now and in the picture before.
    var matrices: [double4x4] = [matrix_identity_double4x4], before: [double4x4] = [matrix_identity_double4x4]

    /// What can be seen of a small copy of a picture that is `size` large; the first row is the top.
    static func spots(_ bytes: [UInt8], _ width: Int, _ height: Int, of size: SIMD2<Double>) -> [Spot] {
        let step = size.x / Double(width), left = (size.x / 2).rounded(.down), top = (size.y / 2).rounded(.down)
        var output: [Spot] = []
        for column in 0..<width {
            for row in 0..<height {
                let start = (row * width + column) * 4
                guard bytes[start + 3] >= 127 else { continue }
                let x = (step * Double(column) - left + step / 2).rounded(.towardZero), y = (step * Double(row) - top + step / 2).rounded(.towardZero)
                output.append(Spot(place: SIMD2(x, -y), color: SIMD3(Double(bytes[start]), Double(bytes[start + 1]), Double(bytes[start + 2])) / 255))
            }
        }
        return output
    }

    /// Finds the joint that carries each dot. What lies in one joint's box is its own; what lies in more than one goes with its neighbours.
    static func hold(_ spots: inout [Spot], _ boxes: [(half: SIMD3<Double>, place: double4x4)], _ joints: [double4x4]) {
        var isInside = [Bool](repeating: false, count: spots.count), isShared = isInside, distances = [Double](repeating: 0, count: spots.count)
        for (joint, box) in boxes.enumerated() where joints.indices.contains(joint) {
            func corner(_ x: Double, _ y: Double) -> SIMD2<Double> { let whole: double4x4 = joints[joint] * box.place, place = whole * SIMD4<Double>(box.half.x * x, box.half.y * y, 0, 1); return SIMD2(place.x, place.y) }
            let a = corner(1, 1), b = corner(-1, 1), c = corner(-1, -1), across = b - a, down = c - b, wide = simd_length_squared(across), tall = simd_length_squared(down)
            for index in spots.indices {
                let u = simd_dot(spots[index].place - a, across), v = simd_dot(spots[index].place - b, down)
                if u >= 0, u <= wide, v >= 0, v <= tall {
                    if isInside[index] { isShared[index] = true }
                    isInside[index] = true; spots[index].joint = joint
                } else if !isInside[index] {
                    let away = max(0, -u, u - wide, -v, v - tall)
                    if distances[index] == 0 || away < distances[index] { distances[index] = away; spots[index].joint = joint }
                }
            }
        }
        guard isShared.contains(true) else { return }
        // Dots sorted into squares, so that only near ones have to be compared.
        let own = spots.indices.filter { !isShared[$0] }, side = 32.0
        guard !own.isEmpty else { return }
        func square(_ place: SIMD2<Double>) -> SIMD2<Int> { SIMD2(Int((place.x / side).rounded(.down)), Int((place.y / side).rounded(.down))) }
        let squares = Dictionary(grouping: own) { square(spots[$0].place) }
        let low = squares.keys.reduce(SIMD2(Int.max, .max)) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }, high = squares.keys.reduce(SIMD2(Int.min, .min)) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
        for index in spots.indices where isShared[index] {
            let place = spots[index].place, middle = square(place), most = max(abs(middle.x - low.x), abs(middle.x - high.x), abs(middle.y - low.y), abs(middle.y - high.y))
            var best = Double.infinity
            for ring in 0...most {
                if Double(ring - 1) * side > best.squareRoot() { break }
                for x in middle.x - ring...middle.x + ring {
                    let isEdge = abs(x - middle.x) == ring
                    for y in isEdge ? Array(middle.y - ring...middle.y + ring) : [middle.y - ring, middle.y + ring] {
                        for other in squares[SIMD2(x, y)] ?? [] {
                            let away = simd_length_squared(spots[other].place - place)
                            if away < best { best = away; spots[index].joint = spots[other].joint }
                        }
                    }
                }
            }
        }
    }
}

/// What particles meet on another layer: a rounded stick for every joint.
struct SceneEngineStick {
    var start: SIMD3<Double>, axis: SIMD3<Double>, length: Double, radius: Double
    /// `half` is as large as the box around what the joint holds, from its middle.
    init?(half: SIMD3<Double>, _ matrix: double4x4) {
        let longest = half.x >= half.y && half.x >= half.z ? 0 : half.y >= half.z ? 1 : 2, thick = (0..<3).filter { $0 != longest }.max { half[$0] < half[$1] }!
        func column(_ index: Int) -> SIMD3<Double> { SIMD3(matrix[index].x, matrix[index].y, matrix[index].z) }
        let way = column(longest) * (half[longest] - half[thick]), middle = column(3)
        start = middle - way; length = 2 * simd_length(way); radius = simd_length(column(thick) * half[thick])
        axis = length > 1e-9 ? way * 2 / length : SceneEngineParticles.unit(column(longest))
        guard radius.isFinite, radius > 0, start.isFinite else { return nil }
    }
    func moved(_ matrix: double4x4) -> SceneEngineStick {
        var output = self
        let way = SceneEngineParticles.apply(matrix, axis, 0), size = simd_length(way)
        output.start = SceneEngineParticles.apply(matrix, start, 1); output.length = length * size; output.radius = radius * size
        output.axis = size > 0 ? way / size : axis
        return output
    }
}

/// The triangles of a model that particles bounce off, sorted so that only a few have to be looked at.
final class SceneEngineGround: @unchecked Sendable {
    private struct Box { var low = SIMD3(repeating: Double.infinity), high = SIMD3(repeating: -Double.infinity), first = 0, count = 0, next = 0 }
    private var corners: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)], boxes: [Box] = []

    init(_ corners: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]) {
        self.corners = corners
        if !corners.isEmpty { build(0, corners.count) }
    }

    @discardableResult private func build(_ first: Int, _ end: Int) -> Int {
        var box = Box(first: first, count: end - first)
        for (a, b, c) in corners[first..<end] { box.low = simd_min(box.low, simd_min(a, simd_min(b, c))); box.high = simd_max(box.high, simd_max(a, simd_max(b, c))) }
        let index = boxes.count
        boxes.append(box)
        if end - first > 8 {
            let size = box.high - box.low, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2, middle = (first + end) / 2
            corners[first..<end].sort { $0.0[axis] + $0.1[axis] + $0.2[axis] < $1.0[axis] + $1.1[axis] + $1.2[axis] }
            build(first, middle)
            boxes[index].next = build(middle, end); boxes[index].count = 0
        }
        return index
    }

    /// How far along the way the first triangle is met, and which way it faces.
    func hit(_ from: SIMD3<Double>, _ way: SIMD3<Double>) -> (part: Double, normal: SIMD3<Double>)? {
        guard !boxes.isEmpty else { return nil }
        var best = 1.0, normal: SIMD3<Double>?, waiting = [0]
        while let index = waiting.popLast() {
            let box = boxes[index]
            var enter = 0.0, leave = best
            for axis in 0..<3 {
                if abs(way[axis]) < 1e-12 { if from[axis] < box.low[axis] || from[axis] > box.high[axis] { leave = -1 }; continue }
                let a = (box.low[axis] - from[axis]) / way[axis], b = (box.high[axis] - from[axis]) / way[axis]
                enter = max(enter, min(a, b)); leave = min(leave, max(a, b))
            }
            guard enter <= leave else { continue }
            guard box.count > 0 else { waiting.append(box.next); waiting.append(index + 1); continue }
            for (a, b, c) in corners[box.first..<box.first + box.count] {
                let one = b - a, two = c - a, across = simd_cross(way, two), size = simd_dot(one, across)
                guard abs(size) > 1e-15 else { continue }
                let away = from - a, u = simd_dot(away, across) / size
                guard u >= 0, u <= 1 else { continue }
                let other = simd_cross(away, one), v = simd_dot(way, other) / size, part = simd_dot(two, other) / size
                guard v >= 0, u + v <= 1, part >= 0, part <= best else { continue }
                best = part; normal = simd_cross(one, two)
            }
        }
        return normal.map { (best, $0) }
    }
}

extension SceneEngineParticles {
    /// How far a particle has come on its path.
    struct Walk {
        /// Less than nothing until it is known where it starts.
        var share = -1.0, pace = 0.0, last = SIMD3<Double>()
        var hasBegun = false, isHeld = false, isFree = false
        /// What the path adds to the speed of its own.
        var push = SIMD3<Double>()
    }

    /// Keeps particles on a path, or takes them along beside whatever else moves them.
    struct Route {
        enum Measure: Int { case units, percent, lifetime }
        enum Ending: Int { case automatic, stop, again, back, die, free }
        let gravity: SIMD3<Double>, drag: Double, isInScene: Bool, start: Double, end: Double, slow: Double, fast: Double
        let measure: Measure, isBeside: Bool, ending: Ending, laps: Double

        func step(_ particle: inout Particle, _ world: Surroundings) {
            let seconds = world.seconds
            guard seconds > 0, var walk = particle.walk else { return }
            defer { particle.walk = walk }
            if isBeside || walk.isFree {
                particle.velocity += (isInScene ? world.toWorld.transpose * gravity : gravity) * (world.speed * seconds)
                particle.position += particle.velocity * seconds
                particle.velocity *= 1 - min(0.9999999, drag * world.force)
            } else { particle.velocity = .zero }
            guard let way = world.way, !walk.isFree else { return }
            let low = min(start, end), high = max(start, end), span = high - low, length = way.path.length
            let ending = ending == .automatic ? (way.path.isClosed ? .again : .stop) : ending
            if !walk.hasBegun {
                walk.hasBegun = true
                if walk.share < 0 { walk.share = way.nearest(particle.position, low, high) }
                walk.share = min(high, max(low, walk.share))
                if measure == .lifetime {
                    let whole = !way.path.isClosed && ending != .again && ending != .back ? end - walk.share : (end - start) * laps
                    walk.pace = whole / max(0.001, particle.life - particle.age)
                } else if start > end { walk.pace = -walk.pace }
                walk.last = way.at(walk.share).position
                if !isBeside { particle.position = walk.last; particle.forget() }
            }
            let rate = walk.isHeld ? 0 : measure == .units ? walk.pace / length : measure == .percent ? walk.pace * 0.01 : walk.pace, step = rate * seconds
            var next = walk.share + step, hasJumped = false, isLeaving = false
            if span <= 1.19e-7 { next = low; walk.isHeld = true }
            else if next >= high && step > 0 || next <= low && step < 0 {
                func rest(_ whole: Double) -> Double { let rest = (next - low).truncatingRemainder(dividingBy: whole); return rest < 0 ? rest + whole : rest }
                switch ending {
                case .again:
                    let part = rest(span)
                    next = part == 0 && step < 0 ? high : low + part
                    hasJumped = !(way.path.isClosed && low == 0 && high == 1)
                case .back:
                    let part = rest(2 * span)
                    if part > span || part == span && step > 0 || part == 0 && step < 0 { walk.pace = -walk.pace }
                    next = low + (part > span ? 2 * span - part : part)
                case .die: next = min(high, max(low, next)); particle.age = particle.life
                case .free: next = min(high, max(low, next)); isLeaving = true
                default: next = min(high, max(low, next)); walk.isHeld = true
                }
            }
            let share = world.share, isApart = hasJumped || isLeaving
            let behind = isApart || share != 1 ? way.at(walk.share).position - walk.last : .zero, there = way.at(next), place = there.position - behind * (1 - share)
            let push = isApart ? there.way * (length * rate) + behind * (share / seconds) : (place - walk.last) / seconds
            if isBeside {
                particle.position += place - walk.last
                if isLeaving { particle.velocity += push } else { walk.push = push }
            } else { particle.position = place; particle.velocity = push }
            walk.last = place; walk.share = next; walk.isFree = isLeaving
            if hasJumped { particle.forget() }
        }
    }

    /// Draws particles towards a path and along it.
    struct Stream {
        let strength, pull, drag, radius, start, end: Double
        func step(_ particle: inout Particle, _ world: Surroundings) {
            guard let way = world.way else { return }
            let share = way.nearest(particle.position, start, end), there = way.at(share), away = there.position - particle.position, distance = simd_length(away)
            guard radius <= 0 || distance < radius else { return }
            let along = unit(there.way) * (start > end ? -1.0 : 1)
            let change = ((along * strength + away * pull) * world.speed - particle.velocity * drag) * ((radius > 0 ? 1 - distance / radius : 1) * world.force)
            if change.isFinite { particle.velocity += change }
        }
    }

    /// Where the next particle of a path begins. Taken in turn, they go from one end to the other.
    func start(_ particle: inout Particle, on way: SceneEngineWay, _ emitter: [String: Any], _ flow: inout Flow) -> Bool {
        func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue(emitter[key], user: user, fallback: [fallback]).base[0] }
        let start = min(1, max(0, number("start", 0))), end = min(1, max(0, number("end", 1))), flags = Int(number("flags", 0))
        let count = max(1, (number("sequencecount", 32) * (flags & 0x20000 != 0 ? factor("count") : 1)).rounded(.down)), isMirror = emitter["limitbehavior"] as? String == "mirror"
        let isOrdered = SceneEngineValue.bool(emitter["sequential"], user: user, fallback: false), isRing = !isMirror && way.path.isClosed && abs(end - start) >= 0.999999
        let part = isOrdered ? min(count - 1, max(0, flow.place)) / max(1, count - (isRing ? 0 : 1)) : pow(random.next(), max(0.0001, number("exponent", 1)))
        let share = start * (1 - part) + end * part, there = way.at(share), along = Self.unit(there.way)
        func turned(_ way: SIMD3<Double>, _ matrix: double4x4) -> SIMD3<Double> { Self.apply(matrix, way, 0) }
        var side = simd_cross(turned(SIMD3(0, 0, 1), way.matrix), along)
        if simd_length_squared(side) <= 1e-12 { side = simd_cross(turned(SIMD3(0, 1, 0), way.matrix), along) }
        guard simd_length_squared(side) > 1e-12 else { return false }
        side = simd_normalize(side)
        let aim = Self.unit(Self.vector(emitter["direction"]) ?? SIMD3(1, 0, 0)), slow = number("speedmin", 0), fast = number("speedmax", 0)
        particle.position = there.position
        let flight: SIMD3<Double> = along * aim.x + side * aim.y + simd_cross(along, side) * aim.z
        particle.velocity = flight * (slow + (fast - slow) * random.next())
        particle.walk?.share = share
        if isOrdered, count > 1 {
            flow.place += flow.way
            if isMirror { if flow.place >= count - 1 { flow.way = -1 }; if flow.place <= 0 { flow.way = 1 } } else if flow.place >= count { flow.place = 0 }
        }
        return true
    }

    /// Begins at any part of a picture that can be seen.
    func start(_ particle: inout Particle, on cutout: SceneEngineCutout, _ emitter: [String: Any], back: double4x4, seconds: Double) -> Bool {
        guard !cutout.spots.isEmpty else { return false }
        func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue(emitter[key], user: user, fallback: [fallback]).base[0] }
        let spot = cutout.spots[min(cutout.spots.count - 1, Int(random.next() * Double(cutout.spots.count)))], flags = Int(number("flags", 0))
        var away = SIMD3<Double>()
        if flags & 0x80000 != 0 {
            let far = isFlat ? 5.0 : 0, low = Self.vector(emitter["offsetmin"]) ?? SIMD3(-far, -far, 0), high = Self.vector(emitter["offsetmax"]) ?? SIMD3(far, far, 0)
            away = low + (high - low) * SIMD3(random.next(), random.next(), random.next())
        }
        let place = SIMD3(spot.place.x + away.x, spot.place.y + away.y, away.z)
        func there(_ matrices: [double4x4]) -> SIMD3<Double> { Self.apply(back * (matrices.indices.contains(spot.joint) ? matrices[spot.joint] : matrices[0]), place, 1) }
        particle.position = there(cutout.matrices)
        if flags & 0x10000 != 0 { particle.baseColor *= spot.color }
        if flags & 0x40000 != 0, seconds > 0 {
            let slow = number("speedmin", 0.1), fast = number("speedmax", 0.2)
            particle.velocity = (particle.position - there(cutout.before)) / seconds * (slow + (fast - slow) * random.next())
        }
        return true
    }
}

extension SceneEngineParticles.Particle {
    /// The trail begins again where the particle is.
    mutating func forget() {
        for index in past.indices { past[index] = position }
        known = 1; passes = 0
    }
}
