import Foundation

/// How a value of the scene moves over time: a curve for each of its numbers, and the clock that runs along them.
struct SceneEngineTimeline {
    /// `bend` leads to the next key and `lead` from the one before, as a share of half the way and as a height.
    struct Key { var frame: Int, value: Double, bend: SIMD2<Double>?, lead: SIMD2<Double>?, isStep: Bool }
    enum Mode: String { case loop, mirror, single, timeofday }

    /// What scripts call it, and whether it waits for them.
    let name: String, startsPaused: Bool
    /// The property of the same object whose clock it runs on.
    let leader: String?
    private let lanes: [[Key]]
    /// The clock of the whole scene it runs on, if any.
    let clock: Int?
    let fps: Double, length: Int, rate: Double, mode: Mode
    /// Where on the way it begins, in seconds.
    let start: Double
    /// Frames its author named, for scripts to act on.
    private let events: [[String: Any]]
    var duration: Double { Double(length) / fps }

    /// `base` is what the curves are added to if they are relative.
    init?(_ animation: [String: Any], base: [Double]?, count: Int) {
        guard let options = animation["options"] as? [String: Any], let length = Self.number(options["length"]).map({ Int($0) }), length > 0,
              let fps = Self.number(options["fps"]), fps > 0 else { return nil }
        self.length = length; self.fps = fps
        rate = Self.number(options["rate"]) ?? 1
        name = options["name"] as? String ?? ""; startsPaused = options["startpaused"] as? Bool ?? false
        leader = animation["leader"] as? String
        mode = (options["mode"] as? String).flatMap(Mode.init) ?? .loop
        clock = animation["clock"] as? Int
        start = options["random"] as? Bool == true && mode != .timeofday ? (Self.number(options["chance"]) ?? .random(in: 0..<1)) * Double(length) / fps : 0
        events = (options["events"] as? [[String: Any]] ?? []).prefix(256).compactMap { event in
            guard let frame = Self.number(event["frame"]), let name = event["name"] as? String else { return nil }
            return ["frame": frame, "name": String(name.prefix(256))]
        }
        let added = animation["relative"] == nil ? nil : base
        // The first list that is missing ends the lists; what has no curve is nothing then.
        let found = (0..<count).map { animation["c\($0)"] as? [Any] }, given = found.prefix { $0 != nil }.count
        let ring = options["wraploop"] as? Bool == true ? (Self.number(animation["ring"]).map { Int($0) } ?? length) : nil
        lanes = (0..<count).map { index in
            var keys = index < given ? Self.keys(found[index] ?? []) : []
            if index < 3, let added { for key in keys.indices { keys[key].value += added[index] } }
            if let ring { Self.close(&keys, after: ring) }
            return keys
        }
    }

    private static func keys(_ raw: [Any]) -> [Key] {
        var keys: [Key] = []
        for case let item as [String: Any] in raw.prefix(65_536) {
            guard let frame = number(item["frame"]).map({ Int(max(-1e9, min(1e9, $0))) }), let value = number(item["value"]), frame > keys.last?.frame ?? -1 else { continue }
            func handle(_ name: String) -> SIMD2<Double>? {
                guard let handle = item[name] as? [String: Any], handle["enabled"] as? Bool != false else { return nil }
                return SIMD2(number(handle["x"]) ?? 0, number(handle["y"]) ?? 0)
            }
            keys.append(Key(frame: frame, value: value, bend: handle("front"), lead: handle("back"), isStep: item["step"] as? Bool ?? false))
        }
        return keys
    }

    /// Ends the curve as it began, so that it goes round without a jump.
    private static func close(_ keys: inout [Key], after length: Int) {
        guard keys.count > 1, let first = keys.first else { return }
        while keys.count > 1, keys[keys.count - 1].frame > length { keys.removeLast() }
        guard keys.count > 1 else { return }
        if keys[keys.count - 1].frame != length { keys.append(Key(frame: length, value: 0, bend: nil, lead: nil, isStep: false)) }
        let last = keys.count - 1
        keys[last].value = first.value; keys[last].isStep = first.isStep; keys[last].lead = first.bend.map { -$0 }
    }

    /// For scripts, which start and stop it by name and read what it makes of the property it belongs to.
    func control(of property: String) -> [String: Any] {
        ["property": property, "name": name.isEmpty ? property : name, "frames": length, "fps": fps, "paused": startsPaused, "mode": mode.rawValue, "rate": rate, "start": start, "leader": leader ?? "", "clock": clock ?? 0,
         "events": events, "since": 0, "curves": lanes.map { keys in
             keys.map { [$0.frame, $0.value, $0.bend.map { [$0.x, $0.y] } ?? false, $0.lead.map { [$0.x, $0.y] } ?? false, $0.isStep] as [Any] }
         }]
    }

    /// The place on the curves, in frames, once the scene has run for `time` seconds.
    func frame(at time: Double) -> Double {
        if mode == .timeofday { return Self.day() * Double(length) }
        let ran = start + (startsPaused ? 0 : max(0, time) * rate), whole = duration
        func rest(_ value: Double, _ by: Double) -> Double { let left = value.truncatingRemainder(dividingBy: by); return left < 0 ? left + by : left }
        switch mode {
        case .single: return min(whole, max(0, ran)) * fps
        case .mirror: let way = rest(ran, whole * 2); return (way > whole ? whole * 2 - way : way) * fps
        default: return rest(ran, whole) * fps
        }
    }

    /// Whether it came to its end and stays there.
    func isOver(at time: Double) -> Bool {
        guard mode == .single, !startsPaused else { return false }
        let ran = start + max(0, time) * rate
        return rate < 0 ? ran <= 0 : ran >= duration
    }

    /// How much of the day has passed.
    static func day(_ date: Date = Date()) -> Double {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return (Double(parts.hour ?? 0) * 3600 + Double(parts.minute ?? 0) * 60 + Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1e9) / 86_400
    }

    func values(atFrame frame: Double) -> [Double] {
        let frame = min(Double(length), max(0, frame)), whole = min(Int(frame), length - 1), part = frame - Double(whole)
        return lanes.map { keys in
            let now = Self.value(of: keys, at: whole)
            return part == 0 ? now : now * (1 - part) + Self.value(of: keys, at: whole + 1) * part
        }
    }

    /// Curves are worked out for whole frames; between two of them the way is straight.
    static func value(of keys: [Key], at frame: Int) -> Double {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if frame <= first.frame { return first.value }
        if frame >= last.frame { return last.value }
        guard let next = keys.firstIndex(where: { $0.frame > frame }) else { return last.value }
        let a = keys[next - 1], b = keys[next], step = 1 / Double(b.frame - a.frame), target = Double(frame - a.frame) * step, way = b.value - a.value
        if b.isStep || target == 0 { return a.value }
        let bend = a.bend ?? .zero, lead = b.lead ?? .zero, straight = a.value + way * target
        guard bend != .zero || lead != .zero else { return straight }
        let x1 = bend.x * 0.5, x2 = 1 + lead.x * 0.5, y1 = a.value + bend.y, y2 = b.value + lead.y
        if y1 == a.value + way * x1, y2 == a.value + way * x2 { return straight }
        let close = max(1.1920929e-7, step * 0.01)
        var low = 0.0, high = 1.0, t = target
        for _ in 0..<24 {
            let u = 1 - t, off = 3 * u * u * t * x1 + 3 * u * t * t * x2 + t * t * t - target
            if abs(off) <= close { break }
            if off >= 0 { high = t } else { low = t }
            var better = (low + high) / 2
            let slope = 3 * u * u * x1 + 6 * u * t * (x2 - x1) + 3 * t * t * (1 - x2)
            if abs(slope) > 1.1920929e-7 { let guess = t - off / slope; if guess > low, guess < high { better = guess } }
            if better == t { break }
            t = better
        }
        let u = 1 - t
        return u * u * u * a.value + 3 * u * u * t * y1 + 3 * u * t * t * y2 + t * t * t * b.value
    }

    private static func number(_ raw: Any?) -> Double? {
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    // MARK: Shared clocks

    /// Gives the animations of an object that follow another one, or a clock of the whole scene, the options of that clock.
    static func linked(_ object: [String: Any], shared: [Int: [String: Any]] = [:]) -> [String: Any] {
        // Where a clock starts by chance is the same for all that run on it.
        var object = object.mapValues { raw -> Any in
            guard var value = raw as? [String: Any], var animation = value["animation"] as? [String: Any], let options = animation["options"] as? [String: Any], options["random"] as? Bool == true else { return raw }
            animation["options"] = chanced(options); value["animation"] = animation
            return value
        }
        for (key, raw) in object {
            if let list = raw as? [[String: Any]] { object[key] = list.map { linked($0, shared: shared) }; continue }
            guard var value = raw as? [String: Any] else { continue }
            guard var animation = value["animation"] as? [String: Any], let options = animation["options"] as? [String: Any] else {
                object[key] = linked(value, shared: shared)
                continue
            }
            var clock: [String: Any]?
            if animation["scope"] as? String == "global", let id = number(animation["globalanimation"]).map({ Int($0) }), id != 0 {
                // Without its clock it does not move at all.
                guard let known = shared[id] else { value["animation"] = nil; object[key] = value; continue }
                clock = known; animation["clock"] = id
            } else if let leader = (options["parent"] as? [String: Any])?["key"] as? String, !leader.isEmpty, leader != key,
                      let other = ((object[leader] as? [String: Any])?["animation"] as? [String: Any])?["options"] as? [String: Any], other["parent"] == nil {
                clock = other; clock?["wraploop"] = options["wraploop"]
                animation["leader"] = leader
                if let length = options["length"] { animation["ring"] = length }
            }
            guard let clock else { continue }
            animation["options"] = clock.merging(options.filter { ["events", "name"].contains($0.key) }) { $1 }
            value["animation"] = animation; object[key] = value
        }
        return object
    }

    private static func chanced(_ options: [String: Any]) -> [String: Any] {
        options["random"] as? Bool == true && options["chance"] == nil ? options.merging(["chance": Double.random(in: 0..<1)]) { $1 } : options
    }

    /// The clocks of the whole scene by their number.
    static func shared(_ raw: Any?) -> [Int: [String: Any]] {
        Dictionary((raw as? [[String: Any]] ?? []).compactMap { item in
            guard let id = number(item["id"]).map({ Int($0) }), id != 0, let options = item["options"] as? [String: Any] else { return nil }
            return (id, chanced(options))
        }) { $1 }
    }
}
