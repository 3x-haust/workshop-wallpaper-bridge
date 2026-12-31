import Foundation
import simd
import WorkshopWallpaperCore

/// Moves one particle system. Everything is in the scene's units: pixels of its canvas, seconds, y upwards.
final class SceneEngineParticles {
    struct Particle {
        var position = SIMD3<Double>(), velocity = SIMD3<Double>()
        var rotation = SIMD3<Double>(), spin = SIMD3<Double>()
        var age = 0.0, life = 1.0
        /// Half as wide as the number in the files: that counts from edge to edge.
        var baseSize = 0.5, size = 0.5
        var baseColor = SIMD3<Double>(1, 1, 1), color = SIMD3<Double>(1, 1, 1)
        var baseAlpha = 1.0, alpha = 1.0
        /// Where the step began.
        var last = SIMD3<Double>()
        /// Fixed random numbers, so what they decide stays with their particle.
        var seed = SIMD4<Double>()
        var id = 0
        /// The copy of the system this one belongs to, and where that is found at the moment.
        var owner = 0, slot = 0
        /// Where it has been, newest first, how many of these are real, and how often there was a new one.
        var past: [SIMD3<Double>] = [], known = 1, passes = 0
        var walk: Walk?
        /// For walls that are only looked at now and then: when next, and where it was the last time.
        var untilTest = 0.0, tested: SIMD3<Double>?
    }
    /// Particles drawn as one ribbon: through all of them in order, or along the way each has come.
    enum Ribbon { case chain(steps: Int), trail(points: Int, interval: Double, steps: Int) }
    /// `along` is the row of the texture that belongs there, `way` where the ribbon runs to, across which it is as wide as it is.
    struct RibbonPoint { var position: SIMD3<Double>, size: Double, color: SIMD3<Double>, alpha: Double, along = 0.0, way = SIMD3<Double>() }
    /// How a texture lies on a ribbon.
    struct RibbonTexture { var scale = 1.0, isSmooth = true, scrolls = false, fadesAlpha = false, fadesSize = false }
    struct Input {
        /// In the units of the layer.
        var pointer: SIMD2<Double>?
        var audioLeft: [Float] = [], audioRight: [Float] = []
        /// The time of the scene, for what is animated in it, and how many pictures a second it may have.
        var time = 0.0, rate = 60.0
        /// The edges of the scene, which some particles cannot pass.
        var bounds: SIMD2<Double>?
        /// The line of sight under the pointer, in the scene.
        var sight: (start: SIMD3<Double>, way: SIMD3<Double>)?
        /// What other layers lend the system, all of it in the scene.
        var path: (path: ScenePath, place: double4x4)?
        var cutouts: [Int: SceneEngineCutout] = [:], sticks: [Int: [SceneEngineStick]] = [:], grounds: [Int: (ground: SceneEngineGround, place: double4x4)] = [:]
        /// Where the layer is now, for particles that stay behind when it moves on.
        var place = matrix_identity_double4x4
    }
    enum Kind { case root, still, follow, spawn, death }
    /// One copy of the system. Systems that belong to single particles have one for each of them.
    struct Source {
        let id: Int, parent: Int
        /// The particle it was made for, as it was last seen.
        var event: Particle?
        /// Its middle, and where its own numbers count from: the same, unless its particles belong to the scene.
        var origin = SIMD3<Double>(), zero = SIMD3<Double>()
        var time = 0.0, count = 0, isOver = false
        var flows: [Flow], turns: [Int]
        /// Whether all its emitters have come to their end.
        var isDone: Bool { isOver || flows.allSatisfy(\.isOver) }
        /// Where the points were in the step before.
        var before = [SIMD3<Double>?](repeating: nil, count: 8)
        var points = [SIMD3<Double>?](repeating: nil, count: 8), frames = [double3x3](repeating: matrix_identity_double3x3, count: 8), speeds = [SIMD3<Double>](repeating: .zero, count: 8)
    }
    /// How far one emitter has come. `atOnce` are still to come together. Some pause now and then:
    /// `period` counts down while they are on, and up to nothing while they are not.
    struct Flow {
        var atOnce = 0, delay = 0.0, duration = 0.0, carry = 0.0, period = 0.0, made = 0, isOver = false
        /// The next place of those that are taken in turn along a path.
        var place = 0.0, way = 1.0
    }
    /// What the system above did in this step.
    struct Parent {
        var sources: [Source] = [], particles: [Particle] = [], born: [Particle] = [], died: [Particle] = []
        var restarted: Set<Int> = [], toScene = matrix_identity_double4x4, frame = matrix_identity_double4x4
    }

    let settings: [String: Any]
    let kind: Kind
    let children: [SceneEngineParticles]
    /// Whether it starts from a picture that changes.
    var looksAgain: Bool {
        emitters.contains { $0["name"] as? String == "layerimage" && Int(SceneEngineValue.number($0["flags"]) ?? 0) & 0x20000 != 0 } || children.contains(where: \.looksAgain)
    }
    /// These particles belong to the scene, not to the layer: it can leave them behind, and neither turns nor sizes them.
    let isInWorld: Bool
    /// Some systems are only there for what belongs to their particles.
    let isDrawn: Bool
    /// Scenes without depth count in pixels, others in metres. What a file leaves out is different in the two.
    let isFlat: Bool
    /// Whether the picture holds more than white, which is when brightness counts.
    let isDeep: Bool
    /// Nearer particles look larger, even in a flat scene.
    let hasDepth: Bool
    let maximumCount: Int
    /// More than this many would take the processor longer than the picture may.
    static let limit = 100_000
    let trail: (length: Double, maximum: Double, minimum: Double)?
    let ribbon: Ribbon?
    let ribbonTexture: RibbonTexture
    private(set) var particles: [Particle] = []
    private(set) var sources: [Source] = []
    let user: SceneEngineUser
    private let override: [String: Any]
    /// What the layer sets for its system, some of it moving with time.
    private let given: [String: SceneEngineValue]
    private(set) var sceneTime = 0.0
    /// Values scripts set in place of the scene's own.
    var live: [String: Any] = [:]
    /// Nothing new appears while stopped; what is there lives on.
    var isStopped = false
    private var waiting = 0
    private let emitters: [[String: Any]], initializers: [[String: Any]], instants: [Int]
    private var operations: [Step] = [], turned: [Step] = []
    /// How a path carries the particles, and where that path is.
    private let route: Route?
    private var way: SceneEngineWay?
    /// The version of the scene's file: older ones color particles differently.
    private let version: Int
    private let listens: Bool
    /// Places the particles are drawn to or start from. Some are given in the scene, not in the layer.
    struct ControlPoint {
        var offset = SIMD3<Double>(), angles = SIMD3<Double>(), followsPointer = false, isInScene = false
        /// The point of the system above whose place this one takes.
        var copies: Int?
        /// Taken over just as it is, whatever space it is in.
        var isExact = false
    }
    private let controlPoints: [ControlPoint]
    /// How a system lies in the one above it, and what the two have to do with each other.
    struct Attachment {
        var offset = SIMD3<Double>(), turn = matrix_identity_double4x4
        var chance = 1.0, copies = Int.max, firstPoint: Int?, restarts = false
    }
    private let attachment: Attachment
    private(set) var time = 0.0
    private var nextID = 0, nextSource = 0, pictures = 0
    /// From the particles to the layer.
    private(set) var frame = matrix_identity_double4x4
    /// What this system belongs to has the chosen color already.
    private var keepsColors = false
    private(set) var place = matrix_identity_double4x4
    private var isWarm = false
    /// Until trails get their next piece, how many particles have gone, and how many pictures a second there may be.
    private var untilTrace = 0.0, gone = 0, picturesPerSecond = 60.0
    /// What ribbons are laid out for: the first emitter's rate, and a life that is neither long nor short.
    private var usualRate = 0.0, usualLife = 0.0
    var random: SceneEngineRandom
    /// What this scene asks for that is not implemented.
    private(set) var missing: Set<String> = []

    init(settings: [String: Any], kind: Kind = .root, override: [String: Any], user: SceneEngineUser, version: Int = 5, isFlat: Bool = true, isDeep: Bool = true, depth: Int = 0, attachment: Attachment = .init(), seed: UInt64,
         load: (String) -> [String: Any]?) {
        let flags = Int(SceneEngineValue.number(settings["flags"]) ?? 0)
        isInWorld = flags & 1 != 0
        hasDepth = flags & 4 != 0
        self.settings = settings; self.kind = kind; self.override = override; self.user = user; self.version = version; self.isFlat = isFlat; self.isDeep = isDeep; self.attachment = attachment
        random = SceneEngineRandom(seed: seed)
        given = Dictionary(uniqueKeysWithValues: override.compactMap { name, raw in
            let isPlace = name.hasPrefix("controlpoint")
            guard isPlace || ["rate", "count", "speed", "size", "lifetime", "alpha", "brightness"].contains(name) else { return nil }
            return (name, SceneEngineValue(raw, user: user, fallback: isPlace ? [0, 0, 0] : [1]))
        })
        emitters = settings["emitter"] as? [[String: Any]] ?? []
        instants = emitters.map { max(0, Int(SceneEngineValue.number($0["instantaneous"]) ?? 0)) }
        initializers = settings["initializer"] as? [[String: Any]] ?? []
        let operators = settings["operator"] as? [[String: Any]] ?? []
        listens = (emitters + operators).contains { (SceneEngineValue.number($0["audioprocessingmode"]) ?? 0) > 0 }
        maximumCount = min(Self.limit, max(0, Int(SceneEngineValue.number(settings["maxcount"]) ?? 0)))
        var points = [ControlPoint](repeating: .init(), count: 8)
        for (order, point) in (settings["controlpoint"] as? [[String: Any]] ?? []).prefix(8).enumerated() {
            let flags = Int(SceneEngineValue.number(point["flags"]) ?? 0), copied = Int(SceneEngineValue.number(point["parentcontrolpoint"]) ?? 0)
            points[order] = ControlPoint(offset: Self.vector(point["offset"]) ?? .zero, angles: Self.vector(point["angles"]) ?? .zero, followsPointer: flags & 1 != 0, isInScene: flags & 2 != 0,
                                         copies: flags & 4 != 0 && kind != .root && (0..<8).contains(copied) ? copied : nil, isExact: flags & 8 != 0)
        }
        controlPoints = points
        let renderers = settings["renderer"] as? [[String: Any]] ?? []
        isDrawn = (settings["renderer"] as? [Any])?.isEmpty != true
        if let trailing = renderers.first(where: { $0["name"] as? String == "spritetrail" }) {
            trail = (SceneEngineValue.number(trailing["length"]) ?? 0.05, SceneEngineValue.number(trailing["maxlength"]) ?? 10,
                     SceneEngineValue.number(trailing["minlength"]) ?? 0)
        } else { trail = nil }
        func whole(_ raw: Any?, _ fallback: Double, _ range: ClosedRange<Double>) -> Int { Int(min(range.upperBound, max(range.lowerBound, SceneEngineValue.number(raw) ?? fallback))) }
        if let rope = renderers.first(where: { $0["name"] as? String == "rope" }) {
            ribbon = .chain(steps: whole(rope["subdivision"], 4, 0...32) + 1)
        } else if let rope = renderers.first(where: { $0["name"] as? String == "ropetrail" }) {
            let points = whole(rope["segments"], 4, 2...32), length = max(0.001, SceneEngineValue.number(rope["length"]) ?? 1)
            ribbon = .trail(points: points, interval: length / Double(points), steps: whole(rope["subdivision"], 1, 0...32) + 1)
        } else { ribbon = nil }
        let rope = renderers.first { ["rope", "ropetrail"].contains($0["name"] as? String) } ?? [:]
        ribbonTexture = RibbonTexture(scale: max(0.0001, SceneEngineValue.number(rope["uvscale"]) ?? 1), isSmooth: rope["uvsmoothing"] as? Bool ?? true,
                                      scrolls: rope["uvscrolling"] as? Bool ?? false, fadesAlpha: rope["fadealpha"] as? Bool ?? false, fadesSize: rope["fadesize"] as? Bool ?? false)
        usualRate = emitters.lazy.map { SceneEngineValue.number($0["rate"]) ?? 10 }.first { $0 != 0 } ?? 0
        if let life = initializers.first(where: { $0["name"] as? String == "lifetimerandom" }) { usualLife = ((SceneEngineValue.number(life["min"]) ?? 0) + (SceneEngineValue.number(life["max"]) ?? 1)) / 2 }
        children = depth >= 9 ? [] : (settings["children"] as? [[String: Any]] ?? []).enumerated().compactMap { index, child in
            guard let name = child["name"] as? String, let loaded = load(name) else { return nil }
            let kind: Kind = switch child["type"] as? String { case "eventfollow": .follow; case "eventspawn": .spawn; case "eventdeath": .death; default: .still }
            let flags = Int(SceneEngineValue.number(child["flags"]) ?? 0)
            var attachment = Attachment(offset: Self.vector(child["origin"]) ?? .zero, chance: SceneEngineValue.number(child["probability"]) ?? 1)
            let scale = Self.vector(child["scale"]) ?? SIMD3(1, 1, 1)
            attachment.turn = double4x4(Self.rotation(Self.vector(child["angles"]) ?? .zero)) * double4x4(diagonal: SIMD4(scale, 1))
            attachment.copies = Int(min(1000, max(0, SceneEngineValue.number(child["maxcount"]) ?? 10)))
            let first = Int(SceneEngineValue.number(child["controlpointstartindex"]) ?? 0)
            if flags & 1 != 0, (0..<8).contains(first) { attachment.firstPoint = first }
            attachment.restarts = flags & 2 != 0
            return SceneEngineParticles(settings: loaded, kind: kind, override: override, user: user, version: version, isFlat: isFlat, isDeep: isDeep, depth: depth + 1, attachment: attachment,
                                        seed: seed &+ UInt64(index + 1) &* 7919, load: load)
        }
        // Only the first of what moves the particles counts.
        let movers = operators.indices.filter { ["movement", "movementpath"].contains(operators[$0]["name"] as? String) }
        route = movers.first.flatMap { operators[$0]["name"] as? String == "movementpath" ? Self.route(operators[$0], user) : nil }
        for (items, known) in [(emitters, Self.knownEmitters), (initializers, Self.knownInitializers), (operators, Self.knownOperators), (renderers, Self.knownRenderers)] {
            for item in items { if let name = item["name"] as? String, !known.contains(name) { missing.insert(name) } }
        }
        for item in initializers + operators where (item["name"] as? String)?.hasPrefix("remap") == true {
            if Remap(item, user: user, isInitial: item["name"] as? String == "remapinitialvalue") == nil { missing.insert("\(item["name"] ?? "") from \(item["input"] ?? "") to \(item["output"] ?? "")") }
        }
        for child in children { missing.formUnion(child.missing) }
        operations = operators.indices.filter { !movers.dropFirst().contains($0) }.compactMap { step(operators[$0], order: $0, among: operators) }
    }

    var usesAudio: Bool {
        listens || children.contains(where: \.usesAudio)
    }

    func factor(_ name: String) -> Double {
        max(0, SceneEngineValue.number(live[name]) ?? given[name]?.value(at: sceneTime)[0] ?? 1)
    }

    /// The color that was chosen for the whole system.
    private var tint: SIMD3<Double>? {
        if let values = (live["colorn"] as? [Any])?.compactMap(SceneEngineValue.number), values.count == 3 { return SIMD3(values[0], values[1], values[2]) }
        if let color = override["colorn"] {
            let values = SceneEngineValue(color, user: user, fallback: [1, 1, 1]).base
            return SIMD3(values[0], values[1], values[2])
        }
        guard let color = override["color"] else { return nil }
        let values = SceneEngineValue(color, user: user, fallback: [255, 255, 255]).base
        return SIMD3(values[0], values[1], values[2]) / 255
    }

    /// The color of the system's own that a chosen one takes the place of.
    private var reference: SIMD3<Double>? {
        if let item = initializers.last(where: { $0["name"] as? String == "colorrandom" }) {
            return ((Self.vector(item["min"]) ?? .zero) + (Self.vector(item["max"]) ?? SIMD3(repeating: 255))) / 510
        }
        for step in operations { if case .color(let change) = step.operation { return change.from } }
        return nil
    }

    /// Whether the system has the chosen color to begin with. Then nothing changes, not in the systems that belong to it either.
    private func isAlready(_ tint: SIMD3<Double>) -> Bool {
        guard let reference else { return false }
        let difference = tint - reference
        return max(abs(difference.x), abs(difference.y), abs(difference.z)) <= 1 / 255
    }

    /// How a chosen color reaches the particles: it turns every color of the system by as much as it differs from the reference,
    /// and in scenes from before version 5 it is multiplied on top.
    private var palette: (shift: SIMD3<Double>?, gain: SIMD3<Double>) {
        let one = SIMD3<Double>(1, 1, 1)
        guard let tint, !keepsColors, !isAlready(tint) else { return (nil, one) }
        guard let reference else { return (nil, tint) }
        return (Self.hsv(tint) - Self.hsv(reference), version < 5 ? tint : one)
    }

    static func turn(_ color: SIMD3<Double>, _ shift: SIMD3<Double>?) -> SIMD3<Double> {
        shift.map { rgb(hsv(color) + $0) } ?? color
    }

    /// Hue in turns, saturation and value.
    static func hsv(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let high = color.max(), range = high - color.min()
        guard range > 1e-9, high > 0 else { return SIMD3(0, 0, high) }
        let hue = high == color.x ? (color.y - color.z) / range : high == color.y ? 2 + (color.z - color.x) / range : 4 + (color.x - color.y) / range
        return SIMD3((hue / 6 + 1).truncatingRemainder(dividingBy: 1), range / high, high)
    }

    static func rgb(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let hue = (color.x - color.x.rounded(.down)) * 6, saturation = min(1, max(0, color.y)), value = max(0, color.z)
        func channel(_ offset: Double) -> Double {
            let place = (offset + hue).truncatingRemainder(dividingBy: 6)
            return value * (1 - saturation * max(0, min(1, min(place, 4 - place))))
        }
        return SIMD3(channel(5), channel(3), channel(1))
    }

    /// Stopping takes away what is there as well, or a system that is played again would show everything twice.
    func stop() {
        isStopped = true; particles = []; sources = []
        for child in children { child.stop() }
    }

    /// Goes on after a pause, or starts over once nothing is left and nothing more would come.
    func play() {
        let isOver = particles.isEmpty && (sources.isEmpty || sources.allSatisfy(\.isDone))
        if isOver || isStopped && sources.isEmpty { restart(); return }
        isStopped = false
        for child in children { child.isStopped = false }
    }

    /// So many particles from every emitter with the next step, even while nothing else appears.
    func burst(_ count: Int) { waiting = min(Self.limit, waiting + max(0, count)) }

    func restart() {
        isStopped = false; time = 0; sources = []
        for child in children { child.restart() }
    }

    static func rotation(_ angles: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: angles.z, axis: SIMD3(0, 0, 1)) * simd_quatd(angle: angles.y, axis: SIMD3(0, 1, 0)) * simd_quatd(angle: angles.x, axis: SIMD3(1, 0, 0))
    }

    static func apply(_ matrix: double4x4, _ vector: SIMD3<Double>, _ w: Double) -> SIMD3<Double> {
        let moved = matrix * SIMD4(vector, w)
        return SIMD3(moved.x, moved.y, moved.z)
    }

    /// From the particles to the scene.
    private var toScene: double4x4 { isInWorld ? matrix_identity_double4x4 : place * frame }

    /// Where the layer is has to be known first.
    private func prewarm(_ input: Input, _ parent: Parent?) {
        guard kind == .root || kind == .still else { return }
        let start = min(60, max(0, SceneEngineValue.number(settings["starttime"]) ?? 0))
        var input = Input(time: input.time, rate: input.rate, bounds: input.bounds, place: input.place), parent = parent
        input.audioLeft = []; parent?.born = []; parent?.died = []; parent?.restarted = []
        for _ in 0..<Int(start * 15) { advance(1 / 15, input: input, parent: parent) }
        forget()
    }

    /// Trails begin where their particles are.
    private func forget() {
        guard case .trail(let points, _, _)? = ribbon else { return }
        for index in particles.indices { particles[index].past = Array(repeating: particles[index].position, count: points); particles[index].known = 1; particles[index].passes = 0 }
    }

    /// Trails get their next piece all together, at most one for a picture.
    private func trace(_ seconds: Double) {
        children.forEach { $0.trace(seconds) }
        guard case .trail(let points, let interval, _)? = ribbon else { return }
        untilTrace -= seconds
        guard untilTrace <= 0 else { return }
        untilTrace = interval
        for index in particles.indices {
            if particles[index].past.isEmpty { particles[index].past = Array(repeating: particles[index].position, count: points) }
            particles[index].past.removeLast()
            particles[index].past.insert(particles[index].position, at: 0)
            particles[index].known = min(points, particles[index].known + 1)
            particles[index].passes += 1
        }
    }

    /// The rate is how fast time passes for the whole system; its head start is not affected.
    func step(_ seconds: Double, input: Input) {
        place = input.place; sceneTime = input.time
        if !isWarm { isWarm = true; prewarm(input, nil) }
        let whole = min(0.1, max(0, seconds)) * factor("rate")
        guard whole > 0 else { return }
        advance(whole, input: input, parent: nil)
        trace(whole)
    }

    private func advance(_ seconds: Double, input: Input, parent: Parent?) {
        place = input.place; sceneTime = input.time; picturesPerSecond = input.rate
        if let parent { frame = parent.frame * attachment.turn }
        if !isWarm { isWarm = true; prewarm(input, parent) }
        let shift = palette.shift
        turned = shift == nil ? operations : operations.map { step in
            guard case .color(let change) = step.operation else { return step }
            return Step(operation: .color(Change(from: Self.turn(change.from, shift), to: Self.turn(change.to, shift), start: change.start, end: change.end)), blend: step.blend)
        }
        time += seconds; pictures += 1
        way = input.path.flatMap { SceneEngineWay($0.path, toScene.inverse * $0.place) }
        renewSources(parent)
        for index in sources.indices { place(&sources[index], seconds, input, parent) }
        for index in particles.indices { particles[index].age += seconds }
        var dead: [Particle] = [], restarted: Set<Int> = []
        particles.removeAll { particle in
            guard particle.age > particle.life else { return false }
            dead.append(particle); gone += 1
            sources[particle.slot].count -= 1
            return true
        }
        let known = nextID
        if waiting > 0, sources.isEmpty { newSource(parent: 0, event: nil) }
        for index in sources.indices {
            sources[index].time += seconds
            emit(seconds, from: index, input: input, more: index == 0 ? waiting : 0, &restarted)
        }
        waiting = 0
        // With few pictures a second the particles move twice in each.
        let parts = (1...20).contains(input.rate) ? 2 : 1
        for _ in 0..<parts { move(seconds / Double(parts), input: input, share: 1 / Double(parts)) }
        let born = kind == .root && children.isEmpty ? [] : particles.filter { $0.id > known }
        let report = Parent(sources: sources, particles: particles, born: born, died: dead, restarted: restarted, toScene: toScene, frame: isInWorld ? matrix_identity_double4x4 : frame)
        for child in children {
            child.live = live
            child.keepsColors = keepsColors || tint.map(isAlready) ?? false
            child.advance(seconds, input: input, parent: report)
        }
    }

    // MARK: Copies

    private func newSource(parent: Int, event: Particle?) {
        nextSource += 1
        sources.append(Source(id: nextSource, parent: parent, event: event, flows: newFlows(), turns: initializers.map { _ in 0 }))
    }

    /// Copies come with what they belong to, and stay until their last particle has gone.
    private func renewSources(_ parent: Parent?) {
        let before = sources.count
        sources.removeAll { source in
            guard source.isOver || kind != .root && kind != .still && source.isDone else { return false }
            return source.count <= 0 && !children.contains { $0.holds(source.id) }
        }
        if sources.count != before, sources.count > 1 || !particles.isEmpty {
            let slots = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($1.id, $0) })
            for index in particles.indices { particles[index].slot = slots[particles[index].owner] ?? 0 }
        }
        guard !isStopped else { return }
        guard let parent else {
            if sources.isEmpty { newSource(parent: 0, event: nil) }
            return
        }
        switch kind {
        case .root, .still:
            let there = Set(parent.sources.map(\.id)), known = Set(sources.map(\.parent))
            let over = Set(parent.sources.filter(\.isOver).map(\.id))
            for index in sources.indices where !there.contains(sources[index].parent) || over.contains(sources[index].parent) { sources[index].isOver = true }
            for source in parent.sources where !known.contains(source.id) { newSource(parent: source.id, event: nil) }
            if attachment.restarts {
                for index in sources.indices where parent.restarted.contains(sources[index].parent) {
                    sources[index].time = 0; sources[index].flows = newFlows(); sources[index].turns = initializers.map { _ in 0 }
                }
            }
        case .follow, .spawn, .death:
            if kind == .follow, !sources.isEmpty {
                let alive = Dictionary(parent.particles.map { ($0.id, $0) }) { first, _ in first }
                for index in sources.indices {
                    if let particle = sources[index].event.flatMap({ alive[$0.id] }) { sources[index].event = particle } else { sources[index].isOver = true }
                }
            }
            for particle in kind == .death ? parent.died : parent.born where sources.count < min(attachment.copies, Self.limit) {
                if attachment.chance < 1, random.next() >= attachment.chance { continue }
                newSource(parent: particle.owner, event: particle)
            }
        }
    }

    /// Whether something here still belongs to a copy of the system above.
    private func holds(_ parent: Int) -> Bool {
        sources.contains { source in source.parent == parent && (!source.isDone || source.count > 0 || children.contains { $0.holds(source.id) }) }
    }

    /// Finds the middle of a copy and its control points, in the units of the particles.
    private func place(_ source: inout Source, _ seconds: Double, _ input: Input, _ parent: Parent?) {
        let scene = toScene, back = scene.inverse, layer = place * frame, above = parent.map { back * $0.toScene }
        let master = parent?.sources.first { $0.id == source.parent }
        if let above {
            if let event = source.event {
                source.origin = Self.apply(above, event.position + attachment.offset, 1)
            } else if let master { source.origin = Self.apply(above, master.origin + attachment.offset, 1) }
        } else { source.origin = Self.apply(isInWorld ? place : matrix_identity_double4x4, .zero, 1) }
        source.zero = isInWorld ? .zero : source.origin
        let old = source.points
        source.before = old
        var followed = attachment.firstPoint == nil ? [] : parent?.particles.filter { $0.owner == source.parent }.map(\.position) ?? []
        for index in controlPoints.indices {
            var point = controlPoints[index]
            // Layers can move and turn the points of their own system.
            if kind == .root {
                func own(_ name: String) -> SIMD3<Double>? { Self.vector(live[name]) ?? given[name].map { let values = $0.value(at: sceneTime); return SIMD3(values[0], values[1], values[2]) } }
                if let moved = own("controlpoint\(index)") { point.offset = moved }
                if let turned = own("controlpointangle\(index)") { point.angles = turned }
            }
            let turn = point.angles == .zero ? matrix_identity_double3x3 : double3x3(Self.rotation(point.angles))
            // The first point of a system in the scene always goes with its layer.
            let isInScene = point.isInScene && !(isInWorld && index == 0)
            source.frames[index] = point.followsPointer ? turn : isInScene ? (isInWorld ? turn : Self.linear(back) * turn) : isInWorld ? Self.linear(layer) * turn : turn
            var result: SIMD3<Double>?
            if let copied = point.copies {
                if let above, let master, let there = master.points[copied] {
                    result = point.isExact ? there : Self.apply(above, there, 1)
                    source.frames[index] = point.isExact ? master.frames[copied] : Self.linear(above) * master.frames[copied]
                }
            } else if isInScene {
                result = Self.apply(back, point.offset, 1)
            } else if point.followsPointer {
                result = input.pointer.map { Self.apply(isInWorld ? place : frame.inverse, SIMD3($0.x, $0.y, 0), 1) }
            } else {
                result = source.origin + (isInWorld ? Self.apply(layer, point.offset, 0) : point.offset)
            }
            if point.copies == nil, !point.followsPointer, let first = attachment.firstPoint, kind == .follow ? index == first : index >= first, let above, !followed.isEmpty {
                result = Self.apply(above, kind == .follow ? source.event?.position ?? followed[0] : followed.removeFirst(), 1)
            }
            source.points[index] = result
            if old[index] == nil { source.before[index] = result }
            if let result, let before = old[index], seconds > 0 { source.speeds[index] = (result - before) / seconds } else { source.speeds[index] = .zero }
        }
    }

    // MARK: Emitting

    /// `more` are asked for from outside, whatever the emitters do themselves.
    private func emit(_ seconds: Double, from slot: Int, input: Input, more: Int, _ restarted: inout Set<Int>) {
        for (index, emitter) in emitters.enumerated() {
            func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue.number(emitter[key]) ?? fallback }
            func between(_ part: String, _ low: Double, _ high: Double) -> Double {
                let high = number("maxperiodic" + part, high), low = min(high, number("minperiodic" + part, low))
                return low + (high - low) * random.next()
            }
            var flow = sources[slot].flows[index]
            let flags = Int(number("flags", 0)), rate = SceneEngineValue(emitter["rate"], user: user, fallback: [10]).base[0], isPeriodic = flags & 4 != 0
            let isQuiet = isStopped || sources[slot].isOver || flow.isOver, room = maximumCount - sources[slot].count
            // While there is no room, everything waits.
            if room > 0 {
                var count = more
                if !isQuiet, flow.delay <= 0 {
                    var pace = rate * factor("count") * Sound(emitter)(input)
                    if isPeriodic {
                        if flow.period > 0 {
                            flow.period -= seconds
                            if flow.period < 0 { flow.period = -between("delay", 1, 2) }
                        } else {
                            flow.period += seconds
                            if flow.period < 0 { pace = 0 } else {
                                flow.period = between("duration", 2, 3); flow.made = 0; flow.atOnce = instants[index]
                                if flags & 0x10000 != 0 { flow.place = 0; flow.way = 1 }
                                for (turn, item) in initializers.enumerated() where Self.restarts(item) { sources[slot].turns[turn] = 0 }
                                restarted.insert(sources[slot].id)
                            }
                        }
                    }
                    // What came at once counts for what would have come one by one.
                    let base = flow.atOnce + more, due = pace * seconds + flow.carry
                    flow.atOnce = 0
                    if due < 1 || flow.duration < 0 { flow.carry = due - Double(base); count = base } else {
                        let whole = Int(min(due, 1e6))
                        flow.carry = due - Double(whole + base)
                        // Some emitters never put more than one into the same picture.
                        var one = flags & 2 != 0 ? min(1, whole) : whole
                        let most = Int(number("maxtoemitperperiod", 0) * factor("count"))
                        if isPeriodic, most > 0 { one = min(one, max(0, most - flow.made)); flow.made += one }
                        count = base + one
                    }
                }
                for _ in 0..<max(0, min(count, room)) { guard spawn(emitter, index, from: slot, &flow, input, seconds) else { break } }
            }
            if !isQuiet {
                if flow.delay > 0 { flow.delay -= seconds }
                else if flow.duration > 0 { flow.duration -= seconds; flow.isOver = flow.duration <= 0 }
                else if rate <= 0, !(instants[index] != 0 && isPeriodic) { flow.isOver = true }
            }
            sources[slot].flows[index] = flow
        }
    }

    private func newFlows() -> [Flow] {
        emitters.indices.map { Flow(atOnce: instants[$0], delay: SceneEngineValue.number(emitters[$0]["delay"]) ?? 0, duration: SceneEngineValue.number(emitters[$0]["duration"]) ?? 0) }
    }

    private func spawn(_ emitter: [String: Any], _ number: Int, from slot: Int, _ flow: inout Flow, _ input: Input, _ seconds: Double) -> Bool {
        guard particles.count < Self.limit else { return false }
        var particle = Particle()
        particle.id = nextID + 1
        particle.owner = sources[slot].id; particle.slot = slot
        particle.seed = SIMD4(random.next(), random.next(), random.next(), random.next())
        if let route { particle.walk = Walk(pace: route.slow + (route.fast - route.slow) * random.next()) }
        let point = min(7, max(0, Int(SceneEngineValue.number(emitter["controlpoint"]) ?? 0))), aim = sources[slot].frames[point]
        let palette = palette, tinted = items(initializers, ignoring: 4) ? palette.gain : SIMD3(1, 1, 1)
        particle.baseColor = tinted * (isDeep ? factor("brightness") : 1)
        switch emitter["name"] as? String {
        case "layerpath":
            guard let way, start(&particle, on: way, emitter, &flow) else { return false }
        case "layerimage":
            let order = emitters[..<number].count { $0["name"] as? String == "layerimage" }
            guard let cutout = input.cutouts[order], start(&particle, on: cutout, emitter, back: toScene.inverse, seconds: seconds) else { return false }
        default: scatter(&particle, emitter, from: sources[slot].points[point] ?? sources[slot].origin, isInWorld || point != 0 ? aim : matrix_identity_double3x3)
        }
        nextID += 1
        for (index, initializer) in initializers.enumerated() { initialize(&particle, initializer, turn: &sources[slot].turns[index], source: sources[slot], aim: aim, shift: palette.shift) }
        particle.velocity *= factor("speed")
        particle.life = max(0.001, particle.life * (items(initializers, ignoring: 2) ? factor("lifetime") : 1))
        particle.baseSize *= items(initializers, ignoring: 1) ? factor("size") : 1
        particle.baseAlpha *= factor("alpha")
        particle.walk?.last = particle.position
        if case .trail(let points, _, _)? = ribbon { particle.past = Array(repeating: particle.position, count: points) }
        particles.append(particle)
        sources[slot].count += 1
        return true
    }

    /// Some parts of a system take no notice of what its layer sets: 1 is the size, 2 the life, 4 the color and 8 the speed.
    private func items(_ items: [[String: Any]], ignoring bit: Int) -> Bool {
        func ignores(_ item: [String: Any]) -> Bool { item["disabledinstanceoverrides"].flatMap(SceneEngineValue.number).map { Int($0) & bit != 0 } ?? false }
        let name = [1: "sizerandom", 2: "lifetimerandom", 4: "colorrandom"][bit]
        return !ignores(settings) && !items.contains { $0["name"] as? String == name && ignores($0) }
    }

    /// Somewhere in a ball or a box.
    private func scatter(_ particle: inout Particle, _ emitter: [String: Any], from start: SIMD3<Double>, _ aim: double3x3) {
        let isBox = emitter["name"] as? String == "boxrandom", far = isFlat ? 256.0 : 1
        let directions = Self.vector(emitter["directions"]) ?? SIMD3(1, 1, isFlat || !isBox ? 0 : 1)
        let minimum = Self.vector(emitter["distancemin"]) ?? .zero, maximum = Self.vector(emitter["distancemax"]) ?? SIMD3(far, far, isBox && isFlat ? 0 : far)
        var away: SIMD3<Double>
        if isBox {
            away = SIMD3(random.signed(), random.signed(), random.signed()) * directions
            for axis in 0..<3 where away[axis] != 0 { away[axis] = away[axis] * (maximum[axis] - minimum[axis]) + (away[axis] < 0 ? -minimum[axis] : minimum[axis]) }
        } else {
            // Even inside a ball, then flattened; the inner distance moves everything outward along its own direction.
            // A cone opens towards x: half of it is one half of the ball.
            let edge = 2 * min(1, max(0, SceneEngineValue.number(emitter["cone"]) ?? 0)) - 1, along = edge + (1 - edge) * random.next()
            let angle = random.next() * 2 * .pi, side = max(0, 1 - along * along).squareRoot(), sides = Self.vector(emitter["sign"]) ?? .zero
            away = SIMD3(along, side * sin(angle), side * cos(angle)) * cbrt(random.next()) * directions
            // A sign keeps them on one side of the middle.
            for axis in 0..<3 where sides[axis] != 0 { away[axis] = abs(away[axis]) * (sides[axis] < 0 ? -1 : 1) }
            let length = simd_length(away)
            if length > 1e-9 { away *= (minimum.x + length * (maximum.x - minimum.x)) / length }
        }
        // What starts in the middle flies anywhere.
        var way = simd_length_squared(away) < 0.0001 ? SIMD3(random.signed(), random.signed(), random.signed()) * directions : away
        way = simd_length(way) > 1e-9 ? simd_normalize(way) : .zero
        let slow = SceneEngineValue.number(emitter["speedmin"]) ?? 0, fast = SceneEngineValue.number(emitter["speedmax"]) ?? 0
        particle.position = start + aim * ((Self.vector(emitter["origin"]) ?? .zero) + away)
        // However large the layer is, they are as fast.
        let flight = aim * way, length = simd_length(flight)
        particle.velocity = length > 1e-9 ? flight / length * (slow + (fast - slow) * random.next()) : .zero
    }

    /// How directions at a control point are turned on their way into the system.
    func pointTurn(_ index: Int, _ source: Source) -> double3x3 {
        source.frames[index]
    }

    // MARK: Moving

    private func move(_ seconds: Double, input: Input, share: Double) {
        guard !particles.isEmpty else { return }
        let steps = turned, surroundings = surroundings(steps, seconds, input, share)
        defer { if route?.isBeside == true { for index in particles.indices { particles[index].velocity += particles[index].walk?.push ?? .zero } } }
        var next = 0
        while true {
            // Flocks need everyone at once; between them, particles do not know of each other.
            let end = steps[next...].firstIndex { if case .flock = $0.operation { true } else { false } } ?? steps.count
            each((next..<end).map { ($0, steps[$0]) }, surroundings, isFirst: next == 0)
            guard end < steps.count, case .flock(let flock) = steps[end].operation else { break }
            let groups = sources.count > 1 ? Array(Dictionary(grouping: particles.indices, by: { particles[$0].owner }).values) : [Array(particles.indices)]
            for group in groups {
                flock.steer(&particles, group, pictures, surroundings.force * surroundings.speed) { steps[end].blend?.weight(min(1, $0.age / $0.life)) ?? 1 }
            }
            next = end + 1
        }
    }

    /// Many particles are shared out over the processors.
    private func each(_ steps: [(Int, Step)], _ surroundings: Surroundings, isFirst: Bool) {
        let pieces = particles.count < 1500 ? 1 : 8, count = particles.count, sources = sources
        particles.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let buffer = buffer
            DispatchQueue.concurrentPerform(iterations: pieces) { piece in
                for index in count * piece / pieces..<count * (piece + 1) / pieces {
                    if isFirst { Self.begin(&buffer[index]) }
                    for (number, step) in steps { Self.move(&buffer[index], step, number, sources[buffer[index].slot], surroundings) }
                }
            }
        }
    }

    static func linear(_ matrix: double4x4) -> double3x3 {
        double3x3(SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z), SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                  SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z))
    }

    /// What all particles meet in this step.
    private func surroundings(_ steps: [Step], _ seconds: Double, _ input: Input, _ share: Double) -> Surroundings {
        var output = Surroundings(time: input.time, seconds: seconds, force: Self.forceTime(seconds / share) * share, speed: factor("speed"), toScene: toScene, bounds: input.bounds)
        output.fromScene = Self.linear(toScene.inverse)
        output.size = isInWorld ? pow(abs(simd_determinant(Self.linear(place * frame))), 1 / 3) : 1
        output.toWorld = Self.linear(toScene)
        output.way = way; output.share = share
        output.sticks = input.sticks.mapValues { sticks in isInWorld ? sticks : sticks.map { $0.moved(toScene.inverse) } }
        output.grounds = input.grounds.mapValues { ($0.ground, $0.place, $0.place.inverse) }
        if let sight = input.sight {
            let back = toScene.inverse
            output.sight = (Self.apply(back, sight.start, 1), Self.unit(Self.apply(back, sight.way, 0)))
        }
        output.sounds = steps.map { $0.sound?(input) ?? 1 }
        return output
    }

    var isTrailing: Bool { if case .trail? = ribbon { return true } else { return false } }

    /// The ribbons to draw, already smoothed: chains from their oldest end, trails from the particle backwards.
    var ribbons: [[RibbonPoint]] {
        func point(_ particle: Particle, _ position: SIMD3<Double>) -> RibbonPoint {
            RibbonPoint(position: position, size: particle.size, color: particle.color, alpha: min(1, particle.alpha))
        }
        func full(_ length: Double) -> Double { abs(length) > 1e-6 ? length : 1e-6 }
        let texture = ribbonTexture
        switch ribbon {
        case nil: return []
        case .trail(let most, let interval, let steps):
            // How much of the next piece there is already.
            let part = 1 - max(0, untilTrace) / interval
            return particles.map { particle in
                var points = [point(particle, particle.position)] + particle.past.map { point(particle, $0) }
                let pieces = Double(particle.known) / texture.scale
                let length = full(pieces - 1 + (pieces < Double(most) - 0.5 ? part : 0)), scrolled = full(Double(most - 1) / texture.scale), whole = max(1, Double(most - 1))
                for index in points.indices {
                    let away = index == 0 ? 0 : Double(index - 1) + part
                    if texture.scrolls {
                        points[index].along = 1 + (Double(particle.passes) - (index == 0 ? 1 - part : Double(index))) / scrolled
                        let fade = sin(min(1, max(0, (Double(index) - 1 + part) / whole)) * 3.141)
                        if texture.fadesAlpha { points[index].alpha *= fade }
                        if texture.fadesSize { points[index].size *= fade }
                    } else { points[index].along = away / length }
                }
                return Self.smooth(points, steps: steps)
            }
        case .chain(let steps):
            // As many as there are once the first ones are gone. There is never more than one for a picture.
            let life = usualLife * factor("lifetime"), wanted = usualRate * factor("count")
            return Dictionary(grouping: particles, by: \.owner).sorted { $0.key < $1.key }.map { _, own in
                let count = Double(own.count), rate = wanted * life > count ? min(wanted, picturesPerSecond) : wanted, expected = rate * life - 1
                var length = count, first = 0.0
                if own.count > 2 {
                    if texture.scrolls { length = expected; first = Double(gone) }
                    else if texture.isSmooth, expected > -1, expected <= count { length = expected; first = min(1, max(0, (life - own[0].age) * rate)) - 1 }
                    length /= texture.scale
                }
                return Self.smooth(own.enumerated().map { index, particle in
                    var output = point(particle, particle.position)
                    output.along = 1 - (Double(index) + first) / full(length - 1)
                    return output
                }, steps: steps)
            }
        }
    }

    /// Runs a curve through the points. Every one of them leans the way its neighbours lie.
    private static func smooth(_ points: [RibbonPoint], steps: Int) -> [RibbonPoint] {
        guard points.count > 1 else { return points }
        var joints = points
        for index in points.indices {
            let run = points[min(points.count - 1, index + 1)].position - points[max(0, index - 1)].position, length = simd_length(run)
            joints[index].way = length > 1e-9 ? run / length * points[index].size : .zero
        }
        guard steps > 1 else { return joints }
        var output: [RibbonPoint] = []
        output.reserveCapacity((points.count - 1) * steps + 1)
        for index in 0..<points.count - 1 {
            let a = joints[index], b = joints[index + 1], before = points[max(0, index - 1)].position, after = points[min(points.count - 1, index + 2)].position
            let one = a.position + (b.position - before) * 0.15, other = b.position + (a.position - after) * 0.15
            output.append(a)
            guard a.position != b.position else { continue }
            for step in 1..<steps {
                let even = Double(step) / Double(steps), t = even * even * (3 - 2 * even), u = 1 - t
                func mixed(_ path: KeyPath<RibbonPoint, SIMD3<Double>>) -> SIMD3<Double> { a[keyPath: path] * u + b[keyPath: path] * t }
                let way = mixed(\.way)
                output.append(RibbonPoint(position: a.position * (u * u * u) + one * (3 * t * u * u) + other * (3 * t * t * u) + b.position * (t * t * t), size: simd_length(way),
                                          color: mixed(\.color), alpha: a.alpha * u + b.alpha * t, along: a.along * u + b.along * t, way: way))
            }
        }
        return output + [joints[points.count - 1]]
    }

    /// Where the particle is in its sprite sheet, 0..<1.
    func frame(of particle: Particle) -> Double {
        switch settings["animationmode"] as? String {
        case "randomframe": return min(0.9999, particle.seed.w)
        default:
            let multiplier = SceneEngineValue.number(settings["sequencemultiplier"]) ?? 1
            return (particle.age / particle.life * max(0.0001, multiplier)).truncatingRemainder(dividingBy: 1)
        }
    }

    static func vector(_ raw: Any?) -> SIMD3<Double>? {
        let values = SceneEngineValue.numbers((raw as? [String: Any])?["value"] ?? raw)
        switch values.count {
        case 1: return SIMD3(repeating: values[0])
        case 2: return SIMD3(values[0], values[1], 0)
        case 3...: return SIMD3(values[0], values[1], values[2])
        default: return nil
        }
    }
}

struct SceneEngineRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((value ^ (value >> 31)) >> 11) / Double(1 << 53)
    }
    mutating func signed() -> Double { next() * 2 - 1 }
}
