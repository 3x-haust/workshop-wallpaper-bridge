import Foundation
import simd

/// Where a camera is and what it looks at.
struct SceneEnginePose: Equatable {
    var eye = SIMD3<Double>(), center = SIMD3<Double>(), up = SIMD3<Double>(), zoom = 1.0

    /// The turn of a layer that looks this way.
    var angles: SIMD3<Double> {
        let view = SceneEngineView.camera(eye: eye, center: center, up: up, fieldOfView: 50, aspect: 1, near: 1, far: 2)
        let right = view.right, above = view.up, back = view.forward, z = atan2(right.y, right.x)
        return SIMD3(atan2(sin(z) * back.x - cos(z) * back.y, cos(z) * above.y - sin(z) * above.x), atan2(-right.z, (above.z * above.z + back.z * back.z).squareRoot()), z)
    }
}

/// The flights that a scene lists for its own camera, one after another without an end.
struct SceneEngineCameraFlights {
    struct Key { let time: Double, pose: SceneEnginePose }
    struct Flight { let duration: Double, keys: [Key] }
    let flights: [Flight]
    private(set) var flight = 0, key = 0, time = 0.0

    init?(files: [[String: Any]]) {
        func vector(_ raw: Any?) -> SIMD3<Double> {
            let numbers = SceneEngineValue.numbers(raw)
            return numbers.count == 3 ? SIMD3(numbers[0], numbers[1], numbers[2]) : .zero
        }
        flights = files.flatMap { $0["paths"] as? [[String: Any]] ?? [] }.prefix(256).compactMap { path in
            guard path["disabled"] as? Bool != true else { return nil }
            let duration = SceneEngineValue.number(path["duration"]) ?? 0, all = (path["transforms"] as? [[String: Any]] ?? []).prefix(1024)
            let keys = all.enumerated().compactMap { index, item -> Key? in
                guard item["disabled"] as? Bool != true else { return nil }
                return Key(time: SceneEngineValue.number(item["timestamp"]) ?? (all.count > 1 ? Double(index) / Double(all.count - 1) * duration : 0),
                           pose: SceneEnginePose(eye: vector(item["eye"]), center: vector(item["center"]), up: vector(item["up"]), zoom: SceneEngineValue.number(item["zoom"]) ?? 1))
            }
            return keys.isEmpty ? nil : Flight(duration: duration, keys: keys)
        }
        guard !flights.isEmpty else { return nil }
    }

    /// Where the camera is now; afterwards it is `delta` seconds further.
    mutating func step(_ delta: Double) -> SceneEnginePose {
        let now = flights[flight], a = now.keys[key], next = key + 1 < now.keys.count ? now.keys[key + 1] : nil
        var pose = a.pose
        let limit: Double
        if time < a.time { limit = a.time + (next?.time ?? 0) }
        else if let next {
            let t = (time - a.time) / (next.time - a.time), way = 0.5 * t + 1.5 * t * t - t * t * t
            pose.eye += (next.pose.eye - pose.eye) * way; pose.center += (next.pose.center - pose.center) * way
            pose.up += (next.pose.up - pose.up) * way; pose.zoom += (next.pose.zoom - pose.zoom) * way
            limit = next.time
        } else { limit = now.duration - a.time }
        time += delta
        if time > limit {
            if let next, next.time < now.duration { key += 1 } else { flight = (flight + 1) % flights.count; key = 0; time = 0 }
        }
        return pose
    }

    /// The picture is dark for a moment where one flight ends and the next begins.
    var brightness: Double {
        let whole = flights[flight].duration, left = whole - time
        if left < 0.5 { return min(1, max(0, left * 2)) }
        return left > whole - 0.5 ? min(1, max(0, time * 2)) : 1
    }
}

/// The paths of a camera layer: curves for its place, its view and its lens, and which of them is flown when.
final class SceneEngineCameraPaths {
    struct Path {
        let note: [String: Any]
        fileprivate let clock: Clock, eye: SceneEngineTimeline?, center: SceneEngineTimeline?, up: SceneEngineTimeline?, zoom: SceneEngineTimeline?, fieldOfView: SceneEngineTimeline?
        fileprivate let has: (eye: [Bool], center: [Bool], up: [Bool], zoom: Bool, fieldOfView: Bool), isVisible: Bool
    }

    /// Runs along a path: `shared` ones belong to the scene and go on by themselves.
    fileprivate struct Clock { let length: Double, frames: Double, rate: Double, start: Double, mode: SceneEngineTimeline.Mode, isPaused: Bool, shared: SceneEngineTimeline? }

    let paths: [Path]
    private let isSequential: Bool, repeats: Bool, hidesAfterwards: Bool, fliesUnseen: Bool
    private var current: Int?, places: [Double], isFinished: [Bool], wasFlown: [Bool], deck: [Int] = [], dealt: Int?, isOver = false

    init?(_ file: [String: Any], of layer: [String: Any], clocks: [Int: [String: Any]]) {
        paths = (file["paths"] as? [[String: Any]] ?? []).prefix(256).compactMap { path in
            let isShared = path["scope"] as? String == "global", id = SceneEngineValue.number(path["globalanimation"]).map { Int($0) }
            let own = path["options"] as? [String: Any] ?? [:]
            var options = own
            if isShared, let id { guard let clock = clocks[id] else { return nil }; options = clock.merging(own.filter { $0.key == "events" }) { $1 } }
            func curve(_ name: String, _ count: Int) -> (SceneEngineTimeline?, [Bool]) {
                let animation = path[name] as? [String: Any] ?? (path[name] as? [[String: Any]]).map { ["c0": $0] } ?? [:]
                let has = (0..<count).map { (animation["c\($0)"] as? [Any])?.isEmpty == false }
                guard has.contains(true) else { return (nil, has) }
                // A number without a curve does not end the numbers after it here.
                let full = animation.merging(Dictionary(uniqueKeysWithValues: (0..<count).filter { !has[$0] }.map { ("c\($0)", [] as [Any]) })) { $1 }
                return (SceneEngineTimeline(full.merging(["options": options]) { $1 }, base: nil, count: count), has)
            }
            guard let timeline = SceneEngineTimeline(["options": options, "clock": isShared ? id ?? 0 : 0], base: nil, count: 0) else { return nil }
            let eye = curve("eye", 3), center = curve("center", 3), up = curve("up", 3), zoom = curve("zoom", 1), fieldOfView = curve("fov", 1), name = path["name"] as? String ?? ""
            var note = timeline.control(of: "path")
            for key in ["property", "leader", "curves"] { note[key] = nil }
            note["name"] = name; note["id"] = path["id"].map { "\($0)" } ?? ""; note["visible"] = path["visible"] as? Bool ?? true
            return Path(note: note, clock: Clock(length: timeline.duration, frames: Double(timeline.length), rate: timeline.rate, start: timeline.start, mode: timeline.mode,
                                                 isPaused: timeline.startsPaused, shared: isShared && id != nil ? timeline : nil),
                        eye: eye.0, center: center.0, up: up.0, zoom: zoom.0, fieldOfView: fieldOfView.0,
                        has: (eye.1, center.1, up.1, zoom.1[0], fieldOfView.1[0]), isVisible: path["visible"] as? Bool ?? true)
        }
        guard !paths.isEmpty else { return nil }
        isSequential = layer["queuemode"] as? String == "sequential"
        repeats = layer["repeatsequence"] as? Bool ?? true
        hidesAfterwards = layer["disableaftercompletion"] as? Bool ?? false
        fliesUnseen = layer["backgroundplay"] as? Bool ?? true
        places = paths.map(\.clock.start); isFinished = paths.map { _ in false }; wasFlown = isFinished
    }

    /// One picture later, unless scripts lead the camera. Says which path it is on and how many seconds, and whether the layer goes away now.
    func step(_ delta: Double, at time: Double, isActive: Bool) -> (flown: (path: Int, time: Double)?, isGone: Bool) {
        guard isActive || fliesUnseen else { return (current.map { ($0, places[$0]) }, false) }
        guard !isOver, paths.contains(where: \.isVisible) else { return (current.map { ($0, places[$0]) }, false) }
        func isAtEnd(_ index: Int) -> Bool {
            guard let shared = paths[index].clock.shared else { return isFinished[index] }
            return shared.isOver(at: time)
        }
        if let now = current, isAtEnd(now) {
            if repeats, paths[now].clock.shared == nil { isFinished[now] = false; places[now] = 0 }
            let next = deal { self.paths[$0].isVisible && (self.repeats || !self.wasFlown[$0]) && (self.paths[$0].clock.shared == nil || !isAtEnd($0)) }
            if next == nil, !repeats { isOver = true; return ((now, places[now]), hidesAfterwards) }
            current = next
        } else if current == nil {
            current = deal { self.paths[$0].isVisible && (self.paths[$0].clock.shared == nil || !isAtEnd($0)) }
        }
        guard let now = current else { return (nil, false) }
        wasFlown[now] = true
        let clock = paths[now].clock
        if let shared = clock.shared { places[now] = shared.frame(at: time) / clock.frames * clock.length }
        else if clock.mode == .timeofday { places[now] = SceneEngineTimeline.day() * clock.length }
        else if !clock.isPaused {
            places[now] += delta * clock.rate
            if clock.mode == .single, clock.rate < 0 ? places[now] <= 0 : places[now] >= clock.length { places[now] = clock.rate < 0 ? 0 : clock.length; isFinished[now] = true }
        }
        var place = places[now]
        if clock.shared == nil, clock.mode == .loop || clock.mode == .mirror {
            let by = clock.mode == .mirror ? clock.length * 2 : clock.length
            place = place.truncatingRemainder(dividingBy: by); if place < 0 { place += by }
            places[now] = place
            if place > clock.length { place = by - place }
        }
        return ((now, place), false)
    }

    /// The next one: in their order, or any that has not been flown in this round and is not the one before.
    private func deal(_ isGood: (Int) -> Bool) -> Int? {
        if isSequential { return (1...paths.count).lazy.map { ((self.current ?? -1) + $0) % self.paths.count }.first(where: isGood) }
        for _ in 0..<paths.count * 2 {
            if deck.isEmpty { deck = paths.indices.filter { paths[$0].isVisible } }
            guard !deck.isEmpty else { return nil }
            var place = Int.random(in: deck.indices)
            if deck[place] == dealt, deck.count > 1 { place = (place + 1) % deck.count }
            let next = deck.remove(at: place)
            dealt = next
            if isGood(next) { return next }
        }
        return nil
    }

    /// What a path makes of the camera; what has no curve stays as the layer has it.
    func pose(path index: Int, at time: Double, from place: double4x4) -> (pose: SceneEnginePose, fieldOfView: Double) {
        let path = paths[min(max(0, index), paths.count - 1)], frame = time / path.clock.length * path.clock.frames
        func part(_ column: SIMD4<Double>) -> SIMD3<Double> { SIMD3(column.x, column.y, column.z) }
        func unit(_ way: SIMD3<Double>) -> SIMD3<Double> { length(way) > 0 ? normalize(way) : way }
        func three(_ curve: SceneEngineTimeline?, _ has: [Bool], _ own: SIMD3<Double>) -> SIMD3<Double> {
            guard let numbers = curve?.values(atFrame: frame) else { return own }
            return SIMD3(has[0] ? numbers[0] : own.x, has[1] ? numbers[1] : own.y, has[2] ? numbers[2] : own.z)
        }
        let eye = part(place.columns.3)
        return (SceneEnginePose(eye: three(path.eye, path.has.eye, eye), center: three(path.center, path.has.center, eye - 5 * unit(part(place.columns.2))),
                                up: three(path.up, path.has.up, unit(part(place.columns.1))), zoom: path.zoom?.values(atFrame: frame)[0] ?? 1), path.fieldOfView?.values(atFrame: frame)[0] ?? 50)
    }

    /// The paths as scripts know them.
    var notes: [[String: Any]] { paths.map(\.note) }
}
