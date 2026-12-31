import Foundation
import simd
import WorkshopWallpaperCore

/// A layer that is nothing but a path. Its points may move by themselves, by a setting or by a script.
final class SceneEnginePath {
    private struct Point { let id: Any?, bend: Any?, places: [(key: String, name: String, value: SceneEngineValue)] }
    let isClosed: Bool
    private let points: [Point]?, quality: Int
    private var known: (numbers: [Double], path: ScenePath)?
    /// Goes up with every other shape the path takes on.
    private(set) var version = 0

    init(_ raw: Any?, quality: Int, user: SceneEngineUser) {
        let settings = Self.settings(raw)
        isClosed = SceneEngineValue.bool(settings["closed"], user: user, fallback: false)
        self.quality = quality
        var sources: [String: [String: Any]] = [:]
        points = (settings["points"] as? [[String: Any]])?.prefix(1024).enumerated().compactMap { index, point in
            let mode = SceneEngineValue.number(SceneEngineValue.resolve(point["mode"], user: user)) ?? 0
            func isWhole(_ key: String) -> Bool { SceneEngineValue.numbers(SceneEngineValue.resolve(point[key], user: user)).count == 3 }
            guard isWhole("position") else { return nil }
            let number = SceneEngineValue.number(point["id"]).map { Int($0) } ?? index
            for key in ["position", "incoming", "outgoing"] { if let own = point[key] as? [String: Any], isWhole(key) { sources[Self.name(number, key)] = own } }
            return Point(id: point["id"], bend: NSNumber(value: Int(mode)), places: ["position", "incoming", "outgoing"].filter(isWhole).map {
                ($0, Self.name(number, $0), SceneEngineValue(point[$0], user: user, fallback: [0, 0, 0]))
            })
        }
        self.sources = sources
    }

    /// What the scene says of each place, for scripts and animations, and where it is without them.
    private(set) var sources: [String: [String: Any]] = [:]
    var values: [String: [Double]] { Dictionary((points ?? []).flatMap(\.places).map { ($0.name, $0.value.base) }) { first, _ in first } }

    /// What scripts and animations call one place of a point by.
    static func name(_ point: Int, _ key: String) -> String { "point\(point)\(key)" }

    /// The scene keeps it as it is or written out as a text.
    static func settings(_ raw: Any?) -> [String: Any] {
        if let text = raw as? String { return text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:] }
        let object = raw as? [String: Any] ?? [:]
        return object["points"] == nil && object["closed"] == nil && object["value"] != nil ? settings(object["value"]) : object
    }

    func path(at time: Double, _ changed: [String: Any]) -> ScenePath {
        var numbers: [Double] = []
        let list = points?.map { point -> [String: Any] in
            var item: [String: Any] = [:]
            item["id"] = point.id; item["mode"] = point.bend
            for place in point.places {
                let own = SceneEngineValue.numbers(changed[place.name]), value = own.count == 3 ? own : place.value.value(at: time, changed, as: place.name)
                item[place.key] = SIMD3(value[0], value[1], value[2])
                numbers += value
            }
            return item
        }
        if let known, known.numbers == numbers { return known.path }
        let path = ScenePath(ScenePath.knots(list.map { ["points": $0] } ?? [:]) { $0 as? SIMD3<Double> }, isClosed: isClosed, quality: quality)
        known = (numbers, path); version += 1
        return path
    }
}

/// How a picture or a text lies on a path.
struct SceneEngineBend {
    enum Fit: Int { case place, stretch, reveal, letters, words }
    var fit = Fit.place, facesViewer = false, progress = 1.0, alignsStart = true, alignsEnd = true, turns = true
    var width = 0.0, length = 0.0, feather = 0.0
    var isByLetter: Bool { fit == .letters || fit == .words }

    /// `read` finds what a script, an animation or the scene says of a value.
    init(_ read: (String) -> Any?) {
        func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue.numbers(read(key)).first ?? fallback }
        func isOn(_ key: String) -> Bool { number(key, 1) != 0 }
        fit = Fit(rawValue: Int(number("pathdeformmode", 0))) ?? .place
        facesViewer = number("pathdeformorientation", 0) == 1
        progress = number("pathdeformprogress", 1)
        alignsStart = isOn("pathdeformalignstart"); alignsEnd = isOn("pathdeformalignend"); turns = isOn("pathdeformalign")
        width = number("pathdeformwidth", 0); length = number("pathdeformlength", 0); feather = max(0, number("pathdeformfeather", 0))
    }

    /// One end of a cut across the ribbon.
    struct Corner: Equatable { var position: SIMD3<Double>, normal: SIMD3<Double>, way: SIMD3<Double>, hand: Double, u: Double, v: Double, distance: Double }

    /// A strip of corners along the path for something that is `size` large. `viewer` is where it is seen from, with the way from the path to the scene.
    func ribbon(_ path: ScenePath, _ size: SIMD2<Double>, viewer: (eye: SIMD3<Double>, place: double4x4)? = nil) -> [Corner] {
        guard !path.samples.isEmpty else { return [] }
        let whole = path.length, wraps = fit == .place && path.isClosed && whole > 0
        let across = width > 0 ? min(width, 1e8) : size.y
        var along = length > 0 ? min(length, 1e8) : size.x
        if wraps { along = min(along, whole) }
        guard across > 0, along > 0 else { return [] }
        let share = min(1, max(0, progress))
        let (start, end) = switch fit {
        case .place: path.range(progress, along, alignsStart: alignsStart, alignsEnd: alignsEnd)
        case .reveal: (0, whole)
        default: (0, share * whole)
        }
        var hand = 1.0, back: double3x3?
        if facesViewer, let viewer {
            func column(_ index: Int) -> SIMD3<Double> { SIMD3(viewer.place[index].x, viewer.place[index].y, viewer.place[index].z) }
            let turn = double3x3(column(0), column(1), column(2)), size = simd_determinant(turn)
            guard size != 0, size.isFinite else { return [] }
            back = turn.inverse; hand = size < 0 ? -1 : 1
        }
        var output: [Corner] = []
        func add(_ distance: Double, _ u: Double, _ position: SIMD3<Double>, _ way: SIMD3<Double>) {
            var side = SIMD3(-way.y, way.x, 0), normal = SIMD3(0.0, 0, 1)
            if let viewer, let back {
                let along = SceneEngineParticles.unit(SceneEngineParticles.apply(viewer.place, way, 0)), away = viewer.eye - SceneEngineParticles.apply(viewer.place, position, 1)
                var turned = simd_cross(away, along)
                if simd_length_squared(turned) < max(1e-12, simd_length_squared(away) * 1e-12) { turned = simd_cross(abs(along.y) < 0.999 ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1), along) }
                side = SceneEngineParticles.unit(back * turned); normal = SceneEngineParticles.unit(simd_cross(way, side)) * hand
            }
            for v in [0.0, 1] {
                output.append(Corner(position: position + side * ((0.5 - v) * across), normal: normal, way: way, hand: hand, u: u, v: v, distance: wraps ? distance - start : distance))
            }
        }
        func add(_ distance: Double, _ u: Double) { let there = path.at(whole > 0 ? distance / whole : 0, wraps: wraps); add(distance, u, there.position, there.way) }
        func walk(_ shift: Double) {
            let from = wraps ? start : max(0, start)
            for sample in path.samples where sample.length + shift > from {
                guard sample.length + shift < end else { return }
                add(sample.length + shift, (sample.length + shift - start) / (end - start), sample.position, sample.way)
            }
        }
        add(start, 0)
        if !wraps, start < 0, end > 0 { add(0, -start / (end - start)) }
        if wraps, start < 0 { walk(-whole) }
        walk(0)
        add(end, 1)
        return output
    }

    /// Up to where the picture is to be seen, and how softly it ends there. Less than nothing for all of it.
    func reveal(_ whole: Double) -> SIMD2<Double> {
        guard fit == .reveal else { return SIMD2(-1, 0) }
        let share = min(1, max(0, progress)), all = feather + whole
        return SIMD2(min(share * all, whole), min(feather, (1 - share) * all))
    }

    /// The numbers of the corners as shaders take them, and what each of them is.
    static let parts = [("a_Position", 3, 0), ("a_Normal", 3, 12), ("a_Tangent4", 4, 24), ("a_TexCoord", 2, 40), ("a_TexCoordC1", 2, 48)]
    static let stride = 56
    static func numbers(_ corners: [Corner]) -> [Float] {
        corners.flatMap { corner -> [Float] in
            [corner.position.x, corner.position.y, corner.position.z, corner.normal.x, corner.normal.y, corner.normal.z, corner.way.x, corner.way.y, corner.way.z, corner.hand, corner.u, corner.v, corner.distance, 0].map(Float.init)
        }
    }
}

/// What a text needs to know to stand on a path letter by letter.
struct SceneEngineLetterPath {
    let path: ScenePath, bend: SceneEngineBend, version: Int
}
