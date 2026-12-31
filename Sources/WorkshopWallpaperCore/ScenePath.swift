import Foundation
import simd

/// A curve in the scene that particles, layers and texts can keep to. Places on it are shares of its length.
public struct ScenePath: Sendable, Equatable {
    public enum Bend: Int, Sendable { case automatic, mirrored, free, corner }
    public struct Knot: Sendable, Equatable {
        public var id: Int, bend: Bend, position: SIMD3<Double>, incoming: SIMD3<Double>, outgoing: SIMD3<Double>
        public init(id: Int = 0, bend: Bend = .automatic, position: SIMD3<Double>, incoming: SIMD3<Double> = .zero, outgoing: SIMD3<Double> = .zero) {
            self.id = id; self.bend = bend; self.position = position; self.incoming = incoming; self.outgoing = outgoing
        }
    }
    public struct Sample: Sendable, Equatable { public var position: SIMD3<Double>, way: SIMD3<Double>, length: Double }
    static let mostKnots = 1024, mostSamples = 65_536, tiny = 1.1920929e-7

    public let isClosed: Bool
    public let samples: [Sample]
    public var length: Double { samples.last?.length ?? 0 }

    public init(_ knots: [Knot], isClosed: Bool = false, quality: Int = 1) {
        self.isClosed = isClosed
        samples = Self.flatten(Self.bent(Array(knots.prefix(Self.mostKnots)), isClosed), isClosed, quality)
    }

    /// `number` reads what a file, a setting or a script has put in a place.
    public static func knots(_ settings: [String: Any], vector: (Any?) -> SIMD3<Double>?) -> [Knot] {
        guard let points = settings["points"] as? [[String: Any]] else { return [Knot(id: 0, position: .zero), Knot(id: 1, position: SIMD3(200, 0, 0))] }
        var taken: Set<Int> = [], output: [Knot] = []
        for point in points.prefix(mostKnots) {
            guard let position = vector(point["position"]), position.isFinite else { continue }
            func handle(_ key: String) -> SIMD3<Double> { vector(point[key]).flatMap { $0.isFinite ? $0 : nil } ?? .zero }
            var knot = Knot(id: (point["id"] as? NSNumber)?.intValue ?? -1, bend: Bend(rawValue: (point["mode"] as? NSNumber)?.intValue ?? 0) ?? .automatic,
                            position: position, incoming: handle("incoming"), outgoing: handle("outgoing"))
            if knot.id < 0 || taken.contains(knot.id) { knot.id = (0...).first { !taken.contains($0) }! }
            taken.insert(knot.id)
            output.append(knot)
        }
        return output
    }

    private static func unit(_ way: SIMD3<Double>) -> SIMD3<Double> {
        let length = simd_length(way)
        return length > tiny ? way / length : .zero
    }

    /// Gives every knot the handles its kind of bend asks for.
    private static func bent(_ knots: [Knot], _ isClosed: Bool) -> [Knot] {
        let count = knots.count
        func way(_ from: Int) -> SIMD3<Double>? {
            guard count > 1, isClosed || from >= 0 && from < count - 1 else { return nil }
            return knots[(from + 1 + count) % count].position - knots[(from + count) % count].position
        }
        func middle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
            let la = simd_length(a), lb = simd_length(b)
            if la <= tiny { return unit(b) }
            if lb <= tiny { return unit(a) }
            return unit(a * (lb / ((la + lb) * la)) + b * (la / ((la + lb) * lb)))
        }
        return knots.enumerated().map { index, knot in
            var knot = knot
            switch knot.bend {
            case .free: break
            case .corner: knot.incoming = .zero; knot.outgoing = .zero
            case .mirrored:
                if simd_length(knot.outgoing) <= tiny { knot.outgoing = -knot.incoming }
                knot.incoming = -knot.outgoing
            case .automatic:
                let before = way(index - 1), after = way(index)
                guard let a = before ?? after, let b = after ?? before else { knot.incoming = .zero; knot.outgoing = .zero; break }
                var turn = middle(a, b)
                if count > 2, before == nil, let next = way(index + 1) {
                    let own = middle(b, next), along = unit(b)
                    turn = 2 * simd_dot(own, along) * along - own
                } else if count > 2, after == nil, let last = way(index - 2) {
                    let own = middle(last, a), along = unit(a)
                    turn = 2 * simd_dot(own, along) * along - own
                }
                let la = simd_length(a), lb = simd_length(b)
                knot.incoming = -turn * (la / (1.5 * (1 + min(1, max(0, simd_dot(turn, a) / max(la, tiny))))))
                knot.outgoing = turn * (lb / (1.5 * (1 + min(1, max(0, simd_dot(turn, b) / max(lb, tiny))))))
            }
            return knot
        }
    }

    /// Halves every curve until its pieces are as good as straight.
    private static func flatten(_ knots: [Knot], _ isClosed: Bool, _ quality: Int) -> [Sample] {
        guard knots.count > 1 else { return [] }
        let count = isClosed ? knots.count : knots.count - 1, fine = pow(2, Double(2 - min(2, max(0, quality)))), scale = fine * fine
        let deepest = (0...10).last { count * ((1 << $0) + 1) <= mostSamples } ?? 0
        var output: [Sample] = []
        func add(_ position: SIMD3<Double>, _ way: SIMD3<Double>) {
            guard position.isFinite else { return }
            let step = output.last.map { position - $0.position } ?? .zero
            var along = way.isFinite ? unit(way) : .zero
            if along == .zero { along = unit(step) }
            if along == .zero { along = output.last?.way ?? SIMD3(1, 0, 0) }
            output.append(Sample(position: position, way: along, length: (output.last?.length ?? 0) + simd_length(step)))
        }
        func start(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>) -> SIMD3<Double> {
            simd_length(b - a) > tiny ? b - a : simd_length(c - a) > tiny ? c - a : d - a
        }
        func split(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>, _ depth: Int) {
            let chord = d - a, first = start(a, b, c, d), last = -start(d, c, b, a), size = simd_length_squared(chord)
            func isNear(_ point: SIMD3<Double>) -> Bool {
                let share = size > tiny * tiny ? min(1, max(0, simd_dot(point - a, chord) / size)) : 0
                return simd_length_squared(point - a - chord * share) <= 0.0625 * scale
            }
            func isAlong(_ way: SIMD3<Double>) -> Bool {
                simd_dot(way, chord) >= 0 && simd_length_squared(simd_cross(way, chord)) <= 0.0025 * scale * simd_length_squared(way) * size
            }
            if depth >= deepest || isNear(b) && isNear(c) && isAlong(first) && isAlong(last) { add(d, last); return }
            let ab = (a + b) / 2, bc = (b + c) / 2, cd = (c + d) / 2, abc = (ab + bc) / 2, bcd = (bc + cd) / 2, middle = (abc + bcd) / 2
            split(a, ab, abc, middle, depth + 1); split(middle, bcd, cd, d, depth + 1)
        }
        for index in 0..<count {
            let from = knots[index], to = knots[(index + 1) % knots.count]
            let b = from.position + from.outgoing, c = to.position + to.incoming
            add(from.position, start(from.position, b, c, to.position))
            split(from.position, b, c, to.position, 0)
        }
        return output
    }

    /// Where a share of the length is, and where the path runs to there.
    public func at(_ share: Double, wraps: Bool = true) -> (position: SIMD3<Double>, way: SIMD3<Double>) {
        guard let last = samples.last else { return (.zero, SIMD3(1, 0, 0)) }
        let share = share.isFinite ? share : 0, place = (isClosed && wraps ? share - share.rounded(.down) : min(1, max(0, share))) * length
        var low = 0, high = samples.count - 1
        while low < high { let middle = (low + high) / 2; if samples[middle].length >= place { high = middle } else { low = middle + 1 } }
        guard low > 0 else { return (samples[0].position, samples[0].way) }
        let a = samples[low - 1], b = low < samples.count ? samples[low] : last, step = b.length - a.length
        let part = step > 0 ? min(1, max(0, (place - a.length) / step)) : 1, way = Self.unit(a.way + (b.way - a.way) * part)
        return (a.position + (b.position - a.position) * part, way == .zero ? b.way : way)
    }

    /// The same path somewhere else, for finding the nearest place on it.
    public func placed(_ matrix: double4x4) -> [SIMD3<Double>] {
        samples.map { let place = matrix * SIMD4($0.position, 1); return SIMD3(place.x, place.y, place.z) }
    }

    /// The share of the length that is nearest, between two others. `places` are the path's own, wherever they are.
    public func nearest(_ point: SIMD3<Double>, in places: [SIMD3<Double>], from: Double = 0, to: Double = 1) -> Double {
        let low = min(from, to) * length, high = max(from, to) * length
        var best = low, distance = Double.infinity
        for index in 1..<max(1, places.count) {
            let start = samples[index - 1].length, end = samples[index].length, step = end - start
            guard end >= low, start <= high, step > 0 else { continue }
            let a = places[index - 1], way = places[index] - a, size = simd_length_squared(way)
            let share = min(min(1, (high - start) / step), max(max(0, (low - start) / step), size > 0 ? simd_dot(point - a, way) / size : 0))
            let away = simd_length_squared(a + way * share - point)
            if away < distance { distance = away; best = start + step * share }
        }
        return length > 0 ? best / length : 0
    }

    /// The part of the path that something so long lies on, `progress` of the way along.
    public func range(_ progress: Double, _ size: Double, alignsStart: Bool = true, alignsEnd: Bool = true) -> (Double, Double) {
        let part = min(1, max(0, progress))
        if isClosed { let end = part == 1 ? 0 : part * length; return (end - size, end) }
        let first = alignsStart ? 0 : -size, last = alignsEnd ? length - size : length, start = first + (last - first) * part
        return (start, start + size)
    }
}

extension SIMD3 where Scalar == Double {
    public var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
