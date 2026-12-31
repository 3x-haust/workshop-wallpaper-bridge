import Foundation
import simd

/// What happens to a particle when it appears and in every step after that.
extension SceneEngineParticles {
    static let knownEmitters: Set = ["sphererandom", "boxrandom", "layerimage", "layerpath"]
    static let knownInitializers: Set = [
        "lifetimerandom", "sizerandom", "velocityrandom", "colorrandom", "hsvcolorrandom", "colorlist", "alpharandom", "rotationrandom", "angularvelocityrandom",
        "turbulentvelocityrandom", "positionoffsetrandom", "mapsequencebetweencontrolpoints", "mapsequencearoundcontrolpoint", "remapinitialvalue",
        "inheritinitialvaluefromevent", "inheritcontrolpointvelocity"
    ]
    static let knownOperators: Set = [
        "movement", "angularmovement", "alphafade", "sizechange", "alphachange", "colorchange", "oscillatealpha", "oscillatesize", "oscillateposition",
        "turbulence", "controlpointattract", "vortex", "vortex_v2", "capvelocity", "reducemovementnearcontrolpoint", "maintaindistancetocontrolpoint",
        "maintaindistancebetweencontrolpoints", "remapvalue", "inheritvaluefromevent", "boids", "collisionplane", "collisionquad", "collisionsphere", "collisionbounds",
        "collisionbox", "collisionmodel", "collisionmodelstatic", "movementpath", "forcepath"
    ]
    static let knownRenderers: Set = ["sprite", "spritetrail", "rope", "ropetrail"]

    // MARK: Appearing

    /// Whether counting starts again when an emitter begins a new period.
    static func restarts(_ item: [String: Any]) -> Bool {
        let bit = ["mapsequencebetweencontrolpoints": 32, "mapsequencearoundcontrolpoint": 2][item["name"] as? String ?? ""] ?? 0
        return Int(SceneEngineValue.number(item["flags"]) ?? 0) & bit != 0
    }

    /// `aim` turns directions the way the place of the emitter is turned.
    func initialize(_ particle: inout Particle, _ item: [String: Any], turn: inout Int, source: Source, aim: double3x3, shift: SIMD3<Double>?) {
        func number(_ key: String, _ flat: Double, _ deep: Double? = nil) -> Double {
            SceneEngineValue(item[key], user: user, fallback: [isFlat ? flat : deep ?? flat]).base[0]
        }
        func chance() -> Double {
            let exponent = number("exponent", 1)
            return exponent == 1 ? random.next() : pow(random.next(), exponent)
        }
        func between(_ low: Double, _ high: Double) -> Double { low + (high - low) * chance() }
        func vectors(_ low: SIMD3<Double>, _ high: SIMD3<Double>, _ chance: () -> Double) -> SIMD3<Double> {
            SIMD3(low.x + (high.x - low.x) * chance(), low.y + (high.y - low.y) * chance(), low.z + (high.z - low.z) * chance())
        }
        func index(_ key: String, _ fallback: Int) -> Int { min(7, max(0, Int(number(key, Double(fallback))))) }
        /// Counts through the places, starting over or going back at the end. Between two points both ends count.
        func share(includesEnd: Bool) -> Double {
            // As many more places as there are more particles, if that is wanted.
            let grows = Int(number("flags", 0)) & (includesEnd ? 16 : 1) != 0
            let count = max(1, Int(number("count", 32) * (grows ? factor("count") : 1))), last = max(1, includesEnd ? count - 1 : count), period = includesEnd ? count : last
            defer { turn += 1 }
            if item["limitbehavior"] as? String == "mirror" {
                let place = turn % (2 * last)
                return Double(place > last ? 2 * last - place : place) / Double(last)
            }
            // Around a point the last place is the first one again, a full turn later.
            let place = includesEnd ? turn % period : turn == 0 ? 0 : (turn - 1) % period + 1
            return min(1, Double(place) / Double(last))
        }
        func bounded(_ share: Double) -> Double {
            let bounds = SceneEngineValue.numbers(item["bounds"]), low = bounds.first ?? 0, high = bounds.count > 1 ? bounds[1] : 1
            return low + (high - low) * share
        }
        let minimum = Self.vector(item["min"]), maximum = Self.vector(item["max"]), reach = isFlat ? 32.0 : 1
        switch item["name"] as? String {
        case "lifetimerandom": particle.life = max(0.001, between(number("min", 0), number("max", 1)))
        case "sizerandom": particle.baseSize *= between(number("min", 5, 0.001), number("max", 50, 1))
        case "alpharandom": particle.baseAlpha *= between(number("min", 0.05), number("max", 1))
        case "velocityrandom": particle.velocity += aim * vectors(minimum ?? SIMD3(-reach, -reach, isFlat ? 0 : -1), maximum ?? SIMD3(reach, reach, isFlat ? 0 : 1), chance)
        case "rotationrandom": particle.rotation += vectors(minimum ?? .zero, maximum ?? SIMD3(0, 0, 2 * .pi), chance)
        case "angularvelocityrandom": particle.spin += vectors(minimum ?? SIMD3(0, 0, -5), maximum ?? SIMD3(0, 0, 5), chance)
        case "positionoffsetrandom":
            // Neighbours in place and time are moved alike.
            let spot = (particle.position - source.zero) * number("scale", 0.001, 1), moment = sceneTime * number("timescale", 1), octaves = Int(min(16, max(1, number("octaves", 6))))
            var way = SIMD3(SceneEngineNoise.layered(SIMD2(spot.x, moment), octaves), SceneEngineNoise.layered(SIMD2(moment, spot.y), octaves), SceneEngineNoise.layered(SIMD2(spot.z, -moment), octaves))
            let sides = Self.vector(item["sign"]) ?? .zero
            for axis in 0..<3 { way[axis] = abs(way[axis]) * sides[axis] + (1 - abs(sides[axis])) * way[axis] }
            particle.position += way * (Self.vector(item["directions"]) ?? SIMD3(1, 1, isFlat ? 0 : 1)) * number("distance", 100, 0.1)
        case "colorrandom":
            // One amount for all channels keeps the hue between both colors.
            let low = Self.turn((minimum ?? .zero) / 255, shift), high = Self.turn((maximum ?? SIMD3(repeating: 255)) / 255, shift)
            particle.baseColor *= low + (high - low) * chance()
        case "hsvcolorrandom":
            let low = number("huemin", 0), range = number("huemax", 1) - low, steps = Int(number("huesteps", 6))
            // The two ends of a full turn are the same color.
            let isRound = abs(abs(range) - 1) < 1 / 360
            let hue = steps <= 1 ? low : low + range * Double(Int(random.next() * Double(steps))) / Double(isRound ? steps : steps - 1)
            func part(_ name: String) -> Double { let low = number(name + "min", 0.5); return low + (number(name + "max", 1) - low) * random.next() }
            particle.baseColor *= Self.rgb(SIMD3(hue, part("saturation"), part("value")) + (shift ?? .zero))
        case "colorlist":
            let colors = (item["colors"] as? [Any] ?? []).prefix(10).compactMap(Self.vector)
            guard !colors.isEmpty else { return }
            let noise = SIMD3(number("huenoise", 0), number("saturationnoise", 0), number("valuenoise", 0))
            let color = Self.hsv(colors[min(colors.count - 1, Int(random.next() * Double(colors.count)))])
            let varied = simd_clamp(vectors(color - noise, color + noise, { random.next() }), .zero, SIMD3(1, 1, 1))
            particle.baseColor *= Self.rgb(varied + (shift ?? .zero))
        case "turbulentvelocityrandom":
            let speed = number("speedmin", 100, 0.5), fast = number("speedmax", 250, 1), phase = number("phasemin", 0)
            let forward = Self.vector(item["forward"]) ?? SIMD3(0, 1, 0), right = Self.vector(item["right"]) ?? SIMD3(0, 0, 1)
            let moment = (random.next() * (number("phasemax", 0.1) - phase) + phase + sceneTime) * number("timescale", 1)
            let angle = SceneEngineNoise.value(moment) * .pi * number("scale", 1) + number("offset", 0)
            particle.velocity += aim * (simd_quatd(angle: angle, axis: Self.unit(right)).act(forward) * (speed + (fast - speed) * random.next()))
        case "mapsequencebetweencontrolpoints":
            guard let first = source.points[index("controlpointstart", 0)], let last = source.points[index("controlpointend", 1)] else { return }
            let share = share(includesEnd: true), way = last - first, length = simd_length(way), flags = Int(number("flags", 0))
            let taper = 1 - (2 * share - 1) * (2 * share - 1), direction = length > 1e-9 ? way / length : .zero
            var away = particle.position - first
            away -= direction * simd_dot(away, direction)
            if flags & 1 != 0 { away *= taper }
            if flags & 2 != 0 { particle.velocity *= taper }
            if flags & 4 != 0 { let amount = number("sizereductionamount", 0.9); particle.baseSize *= 1 - amount + amount * taper }
            if flags & 8 != 0 { away += (Self.vector(item["arcdirection"]) ?? SIMD3(0, 1, 0)) * (number("arcamount", 0.3) * length * taper) }
            particle.position = first + way * bounded(share) + away
        case "mapsequencearoundcontrolpoint":
            let point = index("controlpoint", 0)
            guard let middle = source.points[point] else { return }
            let own = Self.unit(Self.vector(item["axis"]) ?? SIMD3(0, 0, 1)), flat = SIMD3(own.y, -own.x, 0)
            let turned = pointTurn(point, source), side = simd_length(flat) > 1e-6 ? simd_normalize(flat) : SIMD3(1, 0, 0)
            let axis = turned * own, a = turned * side, b = turned * simd_cross(own, side)
            let away = particle.position - middle, along = simd_dot(away, axis), radius = simd_length(away - axis * along)
            let angle = 2 * .pi * bounded(share(includesEnd: false)), outward = b * cos(angle) + a * sin(angle), around = a * cos(angle) - b * sin(angle)
            particle.position = middle + axis * along + outward * radius
            let speed = vectors(Self.vector(item["speedmin"]) ?? .zero, Self.vector(item["speedmax"]) ?? .zero, { random.next() })
            particle.velocity += around * speed.x + outward * speed.y + axis * speed.z
        case "inheritcontrolpointvelocity":
            particle.velocity += source.speeds[index("controlpoint", 0)] * between(number("min", 0.1), number("max", 0.2))
        case "remapinitialvalue":
            guard let remap = Remap(item, user: user, isInitial: true) else { return }
            onStart(of: &particle) { remap.apply(to: &$0, source, time: sceneTime, weight: 1) }
        case "inheritinitialvaluefromevent":
            guard let event = source.event else { return }
            onStart(of: &particle) { Inheritance(item, isInitial: true).apply(event, to: &$0, weight: 1) }
        default: break
        }
    }

    /// What a particle starts with is kept apart from how it looks at the moment.
    private func onStart(of particle: inout Particle, _ change: (inout Particle) -> Void) {
        particle.size = particle.baseSize; particle.alpha = particle.baseAlpha; particle.color = particle.baseColor
        change(&particle)
        particle.baseSize = particle.size; particle.baseAlpha = particle.alpha; particle.baseColor = particle.color
    }

    static func unit(_ vector: SIMD3<Double>) -> SIMD3<Double> {
        let length = simd_length(vector)
        return length > 1e-9 ? vector / length : SIMD3(0, 0, 1)
    }

    // MARK: Rules

    /// Everything an operator needs, read once: with many particles, looking it up each time takes longer than the sum itself.
    struct Wave {
        let low, high, phase, phaseRange, small, large: Double
        /// One chance for each particle decides how fast, how far and from where it swings.
        func pace(_ chance: Double) -> Double { low + (high - low) * chance }
        func start(_ chance: Double) -> Double { phase + phaseRange * chance }
        func reach(_ chance: Double) -> Double { small + (large - small) * chance }
        func factor(_ particle: Particle) -> Double {
            let chance = particle.seed.x, angle = (start(chance) + particle.age) * pace(chance)
            return small + (sin(angle) + 1) * 0.5 * chance * (large - small)
        }
    }
    struct Change {
        let from, to: SIMD3<Double>, start, end: Double
        func value(_ progress: Double) -> SIMD3<Double> {
            from + (to - from) * (end > start ? min(1, max(0, (progress - start) / (end - start))) : (progress >= end ? 1 : 0))
        }
    }
    /// A place given by a control point and the way from there.
    struct Spot { var index: Int, offset = SIMD3<Double>() }
    struct Vortex {
        let center: Spot, axis: SIMD3<Double>, inner, outer, fast, slow: Double, isLine: Bool, hold: Double
        /// Reaches only what is near a circle, and draws in what is a little further off.
        let ring: (radius: Double, width: Double, reach: Double, pull: Double)?
    }
    struct Wall {
        /// How often a model is looked at for each particle, and which of the bound ones it is.
        enum Shape { case plane, sheet(forward: SIMD3<Double>, size: SIMD2<Double>), ball(radius: Double), edges, sticks(Int), ground(Int, every: Double) }
        enum Answer { case bounce(Double), slide, stop, delete }
        let shape: Shape, middle: Spot, normal: SIMD3<Double>, distance: Double, answer: Answer, follows: Bool, usesSize: Bool, stopsTurning: Bool
    }
    enum Operation {
        case movement(gravity: SIMD3<Double>, drag: Double, isInScene: Bool, limit: Double, sparesResting: Bool)
        case route(Route)
        case stream(Stream)
        /// Towards the line of sight under the pointer instead of a point.
        case sight(force: Double, reach: Double, end: Double?, isCareful: Bool, fastest: Double, lift: Double)
        case turning(force: SIMD3<Double>, drag: Double)
        case turbulence(scale: Double, mask: SIMD3<Double>, slow: Double, fast: Double, pace: Double, phaseRange: Double)
        case attraction(target: Spot, force: Double, reach: Double, end: Double?, isCareful: Bool)
        case vortex(Vortex)
        case swing(mask: SIMD3<Double>, Wave, onlyMoving: Bool)
        case fade(into: Double, out: Double)
        case alpha(Change), size(Change), color(Change), alphaWave(Wave), sizeWave(Wave)
        case cap(Double)
        case brake(Spot, inner: Double, outer: Double, strong: Double, weak: Double)
        case distance(Spot, Double, strength: Double)
        case line(Int, Int)
        case remap(Remap)
        case inherit(Inheritance)
        case flock(Flock)
        case wall(Wall)
    }
    /// Operators can set in and let go over a particle's life.
    struct Blend {
        let inStart, inEnd, outStart, outEnd: Double
        init?(_ item: [String: Any]) {
            func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue.number(item[key]) ?? fallback }
            inEnd = number("blendinend", 0); outStart = number("blendoutstart", 1)
            inStart = min(number("blendinstart", 0), inEnd - 0.0001); outEnd = max(number("blendoutend", 1), outStart + 0.0001)
            guard inEnd > 0.01 || outStart < 0.99, outStart - inEnd > 0.01 || inEnd - inStart > 0.01 || outEnd - outStart > 0.01 else { return nil }
        }
        func weight(_ progress: Double) -> Double {
            min(1, max(0, (progress - inStart) / (inEnd - inStart))) * min(1, max(0, (outEnd - progress) / (outEnd - outStart)))
        }
    }
    struct Step {
        let operation: Operation
        var blend: Blend?
        var sound: Sound?
    }

    /// How loud part of the sound is, from nothing to one.
    struct Sound {
        let mode: Int, low: Int, high: Int, bounds: (Double, Double), exponent: Double
        init(_ item: [String: Any]) {
            func band(_ key: String, _ fallback: Double) -> Int { min(15, max(0, Int(SceneEngineValue.number(item[key]) ?? fallback))) }
            mode = Int(SceneEngineValue.number(item["audioprocessingmode"]) ?? 0)
            let start = band("audioprocessingfrequencystart", 0), end = band("audioprocessingfrequencyend", 1)
            low = min(start, end); high = max(start, end)
            let limits = SceneEngineValue.numbers(item["audioprocessingbounds"])
            bounds = limits.count > 1 ? (limits[0], limits[1]) : (0.8, 1)
            exponent = SceneEngineValue.number(item["audioprocessingexponent"]) ?? 2
        }
        /// The loudest band counts.
        func callAsFunction(_ input: Input) -> Double {
            guard mode > 0 else { return 1 }
            func level(_ bands: [Float], _ index: Int) -> Double {
                let group = bands.count / 16
                return group > 0 ? Double(bands[(index * group)..<((index + 1) * group)].max() ?? 0) : 0
            }
            let loudness = (low...high).map { band in
                mode == 1 ? level(input.audioLeft, band) : mode == 2 ? level(input.audioRight, band) : (level(input.audioLeft, band) + level(input.audioRight, band)) / 2
            }.max() ?? 0
            let part = bounds.1 != bounds.0 ? min(1, max(0, (loudness - bounds.0) / (bounds.1 - bounds.0))) : loudness >= bounds.1 ? 1 : 0
            return min(1, max(0, pow(part * part * (3 - 2 * part), exponent)))
        }
    }

    static func route(_ item: [String: Any], _ user: SceneEngineUser) -> Route {
        func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue(item[key], user: user, fallback: [fallback]).base[0] }
        func share(_ key: String, _ fallback: Double) -> Double { min(1, max(0, number(key, fallback))) }
        return Route(gravity: vector(item["gravity"]) ?? .zero, drag: number("drag", 0), isInScene: Int(number("flags", 0)) & 1 != 0, start: share("start", 0), end: share("end", 1),
                     slow: number("speedmin", 100), fast: number("speedmax", 100), measure: .init(rawValue: Int(number("travelmode", 0))) ?? .units, isBeside: number("mode", 0) >= 1,
                     ending: .init(rawValue: Int(number("endbehavior", 0))) ?? .automatic, laps: number("laps", 1))
    }

    func step(_ item: [String: Any], order: Int, among items: [[String: Any]]) -> Step? {
        operation(item, number: items[..<order].count { $0["name"] as? String == item["name"] as? String }).map { operation in
            let listens = switch operation { case .turbulence, .vortex: (SceneEngineValue.number(item["audioprocessingmode"]) ?? 0) > 0; default: false }
            return Step(operation: operation, blend: Blend(item), sound: listens ? Sound(item) : nil)
        }
    }

    /// `number` counts the operators of the same kind before this one.
    private func operation(_ item: [String: Any], number order: Int) -> Operation? {
        /// Scenes with depth count in metres, flat ones in pixels, and so do their usual numbers.
        func number(_ key: String, _ flat: Double, _ deep: Double? = nil) -> Double {
            SceneEngineValue(item[key], user: user, fallback: [isFlat ? flat : deep ?? flat]).base[0]
        }
        func vector(_ key: String, _ fallback: SIMD3<Double>) -> SIMD3<Double> { Self.vector(item[key]) ?? fallback }
        func wave(_ frequency: (Double, Double), _ scale: (Double, Double)) -> Wave {
            let phase = number("phasemin", 0)
            return Wave(low: number("frequencymin", frequency.0), high: number("frequencymax", frequency.1), phase: phase,
                        phaseRange: number("phasemax", 2 * .pi) - phase, small: number("scalemin", scale.0), large: number("scalemax", scale.1))
        }
        func change(_ from: SIMD3<Double>, _ to: SIMD3<Double>) -> Change { Change(from: from, to: to, start: number("starttime", 0), end: number("endtime", 1)) }
        func index(_ key: String, _ fallback: Int = 0) -> Int { min(7, max(0, Int(number(key, Double(fallback))))) }
        func spot(_ offset: String, _ fallback: SIMD3<Double> = .zero) -> Spot { Spot(index: index("controlpoint"), offset: vector(offset, fallback)) }
        let name = item["name"] as? String, flat = SIMD3(1, 1, isFlat ? 0.0 : 1)
        func flags(_ fallback: Double = 0) -> Int { Int(number("flags", fallback)) }
        switch name {
        case "movement": return .movement(gravity: vector("gravity", .zero), drag: number("drag", 0), isInScene: flags() & 1 != 0, limit: max(0, number("gravityspeedlimit", 0)), sparesResting: flags() & 2 != 0)
        case "movementpath": return .route(Self.route(item, user))
        case "forcepath":
            return .stream(Stream(strength: number("strength", 10), pull: number("attraction", 10), drag: max(0, number("damping", 0)), radius: max(0, number("radius", 0)),
                                  start: min(1, max(0, number("start", 0))), end: min(1, max(0, number("end", 1)))))
        case "angularmovement": return .turning(force: vector("force", .zero), drag: number("drag", 0))
        case "turbulence":
            return .turbulence(scale: number("scale", 0.01, 0.5), mask: vector("mask", flat), slow: number("speedmin", 500, 1), fast: number("speedmax", 1000, 5),
                               pace: number("timescale", 20, 1), phaseRange: number("phasemax", 0) - number("phasemin", 0))
        case "controlpointattract":
            let force = number("scale", 512, 20), reach = number("threshold", 512, 5), end = flags(2) & 1 != 0 ? number("deletethreshold", 15, 0.5) : nil, isCareful = flags(2) & 2 != 0
            if flags(2) & 4 != 0 { return .sight(force: force, reach: reach, end: end, isCareful: isCareful, fastest: number("maxdownwardspeed", 0), lift: number("lift", 0)) }
            return .attraction(target: spot("offset"), force: force, reach: reach, end: end, isCareful: isCareful)
        case "vortex", "vortex_v2":
            // The newer kind can also hold particles at the distance they have, or keep to a ring.
            let isNewer = name == "vortex_v2", flags = flags()
            return .vortex(Vortex(center: spot("offset"), axis: Self.unit(vector("axis", SIMD3(0, 0, 1))),
                                  inner: number("distanceinner", 500, 1), outer: number("distanceouter", 650, 2), fast: number("speedinner", 2500, 1), slow: number("speedouter", 0),
                                  isLine: flags & 1 != 0, hold: isNewer && flags & 2 != 0 ? number("centerforce", 1) : 0,
                                  ring: isNewer && flags & 4 != 0 ? (number("ringradius", 300), number("ringwidth", 50, 0.2), number("ringpulldistance", 50, 0.25), number("ringpullforce", 10, 0.05)) : nil))
        case "oscillateposition": return .swing(mask: vector("mask", SIMD3(1, 1, 0)), wave((1, 5), (0, isFlat ? 10 : 0.5)), onlyMoving: SceneEngineValue.bool(item["onlywhenmoving"], user: user, fallback: false))
        case "alphafade": return .fade(into: number("fadeintime", 0.5), out: number("fadeouttime", 0.5))
        case "alphachange": return .alpha(change(SIMD3(repeating: number("startvalue", 1)), SIMD3(repeating: number("endvalue", 0))))
        case "sizechange": return .size(change(SIMD3(repeating: number("startvalue", 1)), SIMD3(repeating: number("endvalue", 0))))
        case "colorchange": return .color(change(vector("startvalue", SIMD3(repeating: 1)), vector("endvalue", .zero)))
        case "oscillatealpha": return .alphaWave(wave((1, 10), (0, 1)))
        case "oscillatesize": return .sizeWave(wave((1, 10), (0.8, 1.2)))
        case "capvelocity": return .cap(number("maxspeed", 100, 1))
        case "reducemovementnearcontrolpoint":
            return .brake(Spot(index: index("controlpoint")), inner: number("distanceinner", 100, 0.5), outer: number("distanceouter", 350, 1),
                          strong: number("reductioninner", 100), weak: number("reductionouter", 0))
        case "maintaindistancetocontrolpoint":
            return .distance(Spot(index: index("controlpoint")), number("distance", 200, 1), strength: number("variablestrength", 0))
        case "maintaindistancebetweencontrolpoints": return .line(index("controlpointstart", 0), index("controlpointend", 1))
        case "remapvalue": return Remap(item, user: user).map(Operation.remap)
        case "inheritvaluefromevent": return .inherit(Inheritance(item))
        case "boids": return .flock(Flock(item, isFlat: isFlat))
        case "collisionplane", "collisionquad", "collisionsphere", "collisionbounds", "collisionmodel", "collisionmodelstatic":
            let answer: Wall.Answer = switch item["collisionbehavior"] as? String {
            case "slide": .slide
            case "stop": .stop
            case "delete": .delete
            default: .bounce(number("bouncefactor", 0.5))
            }
            let size = SceneEngineValue.numbers(item["size"]), flags = flags()
            let shape: Wall.Shape = switch name {
            case "collisionplane": .plane
            case "collisionquad": .sheet(forward: Self.unit(vector("forward", SIMD3(0, 0, 1))), size: SIMD2(size.first ?? (isFlat ? 200 : 1), size.last ?? (isFlat ? 200 : 1)))
            case "collisionsphere": .ball(radius: number("radius", 50))
            case "collisionmodel": .sticks(order)
            case "collisionmodelstatic": .ground(order, every: ["medium": 0.1, "coarse": 0.5][item["collisionprecision"] as? String ?? ""] ?? 0)
            default: .edges
            }
            let origin = !isFlat ? .zero : name == "collisionquad" ? SIMD3(0, -150.0, 0) : SIMD3(0, -200.0, 0)
            return .wall(Wall(shape: shape, middle: spot("origin", origin), normal: Self.unit(vector("plane", SIMD3(0, 1, 0))), distance: number("distance", -150, 0),
                              answer: answer, follows: flags & 1 != 0, usesSize: flags & 4 != 0, stopsTurning: flags & 2 != 0))
        default: return nil
        }
    }

    // MARK: Steps

    struct Surroundings {
        /// The time of the scene, how long the step is, and for how much of it forces act: less when pictures are far apart, so nothing overshoots.
        var time: Double, seconds: Double, force: Double, speed: Double
        var toScene: double4x4, bounds: SIMD2<Double>?
        var fromScene = matrix_identity_double3x3
        /// How large the layer makes a length.
        var size = 1.0
        /// The other way round, and how long this step is beside a whole one.
        var toWorld = matrix_identity_double3x3, share = 1.0
        var way: SceneEngineWay?
        var sight: (start: SIMD3<Double>, way: SIMD3<Double>)?
        var sticks: [Int: [SceneEngineStick]] = [:], grounds: [Int: (ground: SceneEngineGround, place: double4x4, back: double4x4)] = [:]
        var sounds: [Double] = []
        func locate(_ spot: Spot, _ source: Source) -> SIMD3<Double>? {
            source.points[spot.index].map { spot.offset == .zero ? $0 : $0 + source.frames[spot.index] * spot.offset }
        }
        func turned(_ way: SIMD3<Double>, _ spot: Spot, _ source: Source) -> SIMD3<Double> { unit(source.frames[spot.index] * way) }
    }

    /// The part of a step that forces act for.
    static func forceTime(_ seconds: Double) -> Double { seconds > 0 ? seconds * pow(min(1, 0.025 / seconds), 0.7) : 0 }

    /// Every step starts from what the particle was made with; the operators then change it one after the other.
    static func begin(_ particle: inout Particle) {
        particle.size = particle.baseSize; particle.color = particle.baseColor; particle.alpha = particle.baseAlpha
        particle.last = particle.position
        if let push = particle.walk?.push { particle.velocity -= push; particle.walk?.push = .zero }
    }

    static func move(_ particle: inout Particle, _ step: Step, _ number: Int, _ source: Source, _ world: Surroundings) {
        let seconds = world.seconds, force = world.force * world.speed, progress = min(1, max(0, particle.age / particle.life)), chance = particle.seed.x
        let weight = step.blend?.weight(progress) ?? 1
        guard weight > 0 else { return }
        func mixed(_ factor: Double) -> Double { weight == 1 ? factor : 1 + (factor - 1) * weight }
        switch step.operation {
        case .movement(let gravity, let drag, let isInScene, let limit, let sparesResting):
            let pull = (isInScene ? world.toWorld.transpose * gravity : gravity) * world.speed
            if limit > 0 || sparesResting {
                // Never faster downwards than the limit, but what is faster already is not held back.
                let size = simd_length(pull), way = size > 0 ? pull / size : .zero
                let more = sparesResting && particle.velocity == .zero ? 0 : min(size * seconds, max(0, limit > 0 ? limit * world.speed - simd_dot(particle.velocity, way) : .infinity))
                particle.velocity += way * (more * weight)
            } else { particle.velocity += pull * (seconds * weight) }
            particle.position += particle.velocity * (seconds * weight)
            particle.velocity *= 1 - min(0.9999999, drag * world.force) * weight
        case .turning(let force, let drag):
            particle.spin += force * (seconds * weight)
            particle.rotation += particle.spin * (seconds * weight)
            particle.spin *= 1 - min(0.9999999, drag * world.force) * weight
        case .fade(let into, let out):
            particle.alpha *= mixed(progress < into ? progress / into : progress > out ? (1 - progress) / (1 - out) : 1)
        case .alpha(let change): particle.alpha *= mixed(change.value(progress).x)
        case .size(let change): particle.size *= mixed(change.value(progress).x)
        case .color(let change): particle.color *= SIMD3(repeating: 1 - weight) + change.value(progress) * weight
        case .alphaWave(let wave): particle.alpha *= mixed(wave.factor(particle))
        case .sizeWave(let wave): particle.size *= mixed(wave.factor(particle))
        case .route(let route): route.step(&particle, world)
        case .stream(let stream): stream.step(&particle, world)
        case .sight(let pull, let reach, let end, let isCareful, let fastest, let lift):
            guard let sight = world.sight, fastest <= 0 || particle.velocity.y > -fastest * world.speed else { return }
            func away(_ place: SIMD3<Double>) -> (SIMD3<Double>, Double) { let away = place - sight.start, along = simd_dot(away, sight.way); return (away - sight.way * along, along) }
            let (side, along) = away(particle.position), distance = simd_length(side)
            if along >= 0, distance < reach {
                let near = max(0, 1 - distance / reach), push = pull * world.speed * seconds * near
                particle.velocity -= side / (distance > 0 ? distance : 1) * ((isCareful ? min(push, distance) : push) * weight)
                particle.velocity.y += lift * world.speed * seconds * near * weight
            }
            if let end {
                let (before, first) = away(particle.last), way = side - before, length = simd_length_squared(way)
                let part = length > 1e-12 ? min(1, max(0, -simd_dot(before, way) / length)) : 1
                if first + (along - first) * part >= 0, simd_length(before + way * part) < end { particle.age = particle.life }
            }
        case .swing(let mask, let wave, let onlyMoving):
            if onlyMoving, particle.velocity == .zero { return }
            // By as much as the swing went on in this step, so it adds to every other movement.
            let pace = wave.pace(chance), now = particle.age + wave.start(chance), reach = wave.reach(chance) * weight
            func swing(_ time: Double) -> Double { (sin(time * pace) - sin((time - seconds) * pace)) * reach }
            let along = swing(now)
            particle.position += mask * SIMD3(along, swing(now + chance * 2 * .pi), along)
        case .turbulence(let scale, let mask, let slow, let fast, let pace, let phaseRange):
            let strength = (slow + (fast - slow) * chance) * world.sounds[number] * weight * force
            let place = (particle.position - source.zero + (chance * phaseRange + pace * world.time)) * scale
            var push = SIMD3<Double>()
            if mask.x != 0 { push.x = mask.x * SceneEngineNoise.value(place) }
            if mask.y != 0 { push.y = mask.y * SceneEngineNoise.value(SIMD3(place.z, place.x, place.y)) }
            if mask.z != 0 { push.z = mask.z * SceneEngineNoise.value(SIMD3(place.y, place.z, place.x)) }
            particle.velocity += push * strength
        case .attraction(let target, let pull, let reach, let end, let isCareful):
            guard let goal = world.locate(target, source) else { return }
            let away = particle.position - goal, distance = simd_length(away)
            if distance > 1e-6, distance < reach {
                let push = (1 - distance / reach) * pull * force
                particle.velocity -= away / distance * ((isCareful ? min(push, distance) : push) * weight)
            }
            if let end {
                // Also what would fly past within this step has arrived.
                let way = particle.velocity * seconds, length = simd_length_squared(way)
                let part = length > 1e-12 ? min(1, max(0, -simd_dot(away, way) / length)) : 0
                if simd_length(away + way * part) < end { particle.age = particle.life }
            }
        case .vortex(let vortex): turn(&particle, vortex, step, number, weight, source, world)
        case .cap(let most):
            let now = simd_length(particle.velocity)
            if now > most { particle.velocity *= mixed(most / now) }
        case .brake(let spot, let inner, let outer, let strong, let weak):
            guard let place = world.locate(spot, source) else { return }
            let distance = simd_distance(place, particle.position)
            let mix = outer != inner ? min(1, max(0, (distance - inner) / (outer - inner))) : distance > inner ? 1 : 0
            let braking: Double = (strong + (weak - strong) * mix) * seconds
            particle.velocity *= 1 - min(1, max(0, braking)) * weight
        case .distance(let spot, let wanted, let strength):
            guard let place = world.locate(spot, source) else { return }
            // Goes along with the point, then as far away as wanted.
            let moved = particle.position + source.speeds[spot.index] * seconds, away = moved - place, length = simd_length(away)
            guard length > 1e-6 else { return }
            let target = moved + away * ((wanted * world.size / length - 1) * (strength == 0 ? 1 : min(1, max(0, strength * seconds))))
            particle.position += (target - particle.position) * weight
        case .line(let first, let last):
            // The share of the way and the distance from it stay the same when the points move.
            guard let a = source.points[first], let b = source.points[last], let oldA = source.before[first], let oldB = source.before[last] else { return }
            let way = b - a, oldWay = oldB - oldA, oldLength = simd_length_squared(oldWay)
            guard oldLength > 1e-9, simd_length_squared(way) > 1e-9 else { return }
            let share = min(1, max(0, simd_dot(particle.position - oldA, oldWay) / oldLength))
            particle.position += (a + way * share - oldA - oldWay * share) * weight
        case .remap(let remap): remap.apply(to: &particle, source, time: world.time, weight: weight)
        case .inherit(let inheritance): if let event = source.event { inheritance.apply(event, to: &particle, weight: weight) }
        case .wall(let wall): hit(&particle, wall, source, world)
        case .flock: break
        }
    }

    private static func turn(_ particle: inout Particle, _ vortex: Vortex, _ step: Step, _ number: Int, _ weight: Double, _ source: Source, _ world: Surroundings) {
        guard let center = world.locate(vortex.center, source) else { return }
        let axis = world.turned(vortex.axis, vortex.center, source), seconds = world.seconds, sound = world.sounds[number]
        func flat(_ way: SIMD3<Double>) -> SIMD3<Double> { vortex.isLine ? way - axis * simd_dot(way, axis) : way }
        let away = flat(particle.position - center), distance = simd_length(away), next = away + flat(particle.velocity * seconds), length = simd_length(next)
        guard distance > 1e-6 else { return }
        var mix = vortex.outer != vortex.inner ? min(1, max(0, (distance - vortex.inner) / (vortex.outer - vortex.inner))) : distance > vortex.inner ? 1 : 0, pull = 0.0
        if let ring = vortex.ring {
            let missing = ring.radius - distance
            mix = ring.reach != 0 ? min(1, max(0, (abs(missing) - ring.width) / ring.reach)) : abs(missing) > ring.width ? 1 : 0
            if mix > 0 { pull = (missing < 0 ? mix - 1 : 1 - mix) * ring.pull * seconds }
        }
        let around = (vortex.fast + (vortex.slow - vortex.fast) * mix) * sound * world.force * world.speed
        var change = simd_cross(away / distance, axis) * around
        // What keeps something on its circle also makes up for the straight line of one step.
        if length > 1e-6 {
            let hold: Double = seconds > 0 ? vortex.hold / seconds : 0
            change += next * ((distance / length - 1) * hold + pull)
        }
        particle.velocity += change * weight
    }

    private static func hit(_ particle: inout Particle, _ wall: Wall, _ source: Source, _ world: Surroundings) {
        let edge = wall.usesSize ? abs(particle.size) / 2 : 0
        /// Puts the particle back in front of what it met and answers with its speed.
        func meet(_ normal: SIMD3<Double>, depth: Double, onlyInward: Bool = false) {
            let onlyInward = onlyInward || wall.usesSize
            let into = simd_dot(particle.velocity, normal)
            particle.position += normal * depth
            if wall.stopsTurning { particle.spin = .zero }
            switch wall.answer {
            case .bounce(let factor): if into < 0 || !onlyInward { particle.velocity -= normal * (into * (1 + factor)) }
            case .slide: if into < 0 || !onlyInward { particle.velocity -= normal * into }
            case .stop: particle.velocity = .zero
            case .delete: particle.age = particle.life
            }
        }
        if case .edges = wall.shape {
            guard let bounds = world.bounds else { return }
            for (axis, size) in [(0, bounds.x), (1, bounds.y)] {
                for (sign, limit) in [(1.0, 0.0), (-1.0, size)] {
                    let place = apply(world.toScene, particle.position, 1), depth = min(edge, size / 2) - (place[axis] - limit) * sign
                    guard depth > 0 else { continue }
                    var normal = SIMD3<Double>(); normal[axis] = sign
                    let inside = world.fromScene * normal, length = simd_length(inside)
                    // Without a size the answer is as strong as the layer is small, twice over.
                    if length > 1e-9 { meet(wall.usesSize ? inside / length : inside, depth: depth * length * (wall.usesSize ? 1 : length)) }
                }
            }
            return
        }
        if case .sticks(let number) = wall.shape {
            var met: (SIMD3<Double>, Double)?
            for stick in world.sticks[number] ?? [] {
                let from = particle.position - stick.start, away = from - stick.axis * min(stick.length, max(0, simd_dot(from, stick.axis))), distance = simd_length(away), radius = stick.radius + edge
                guard distance < radius else { continue }
                let axis = stick.axis, side = abs(axis.x) <= abs(axis.z) ? SIMD3(0, -axis.z, axis.y) : SIMD3(-axis.y, axis.x, 0)
                met = (distance > 0 ? away / distance : unit(side), radius - distance)
            }
            if let met { meet(met.0, depth: met.1) }
            return
        }
        if case .ground(let number, let every) = wall.shape {
            guard let (ground, place, back) = world.grounds[number] else { return }
            var from = particle.last
            if every > 0 {
                // Not all of them in the same picture.
                if particle.tested == nil { particle.tested = particle.last; particle.untilTest = every * Double(particle.id % 32) / 32 }
                particle.untilTest -= world.seconds
                guard particle.untilTest <= 0 else { return }
                particle.untilTest += every; from = particle.tested!
                particle.tested = particle.position
            }
            let start = apply(world.toScene, from, 1), end = apply(world.toScene, particle.position, 1), a = apply(back, start, 1), b = apply(back, end, 1)
            guard let hit = ground.hit(a, b - a) else { return }
            let normal = unit(SceneEngineParticles.linear(back).transpose * hit.normal), way = end - start
            _ = place
            let facing = simd_dot(way, normal) > 0 ? -normal : normal, deep = -simd_dot(way, facing) * (1 - hit.part)
            let inside = world.toWorld.transpose * facing, length = simd_length(inside)
            guard length > 1e-12 else { return }
            meet(inside / length, depth: deep / length, onlyInward: true)
            if every > 0 { particle.tested = particle.position }
            return
        }
        // Without following a point, walls stand where they were put in the system.
        guard let middle = wall.follows ? source.points[wall.middle.index] : source.zero + wall.middle.offset else { return }
        let away = particle.position - middle
        func way(_ own: SIMD3<Double>) -> SIMD3<Double> { wall.follows ? world.turned(own, wall.middle, source) : own }
        switch wall.shape {
        case .plane:
            let normal = way(wall.normal), place = wall.follows ? away : particle.position - source.zero
            let depth = edge + (wall.follows ? 0 : wall.distance) - simd_dot(place, normal)
            if depth > 0 { meet(normal, depth: depth) }
        case .sheet(let forward, let size):
            // Only what has just come through from the front: the sheet has nothing behind it.
            let normal = way(wall.normal), side = unit(simd_cross(normal, way(forward))), forward = unit(simd_cross(side, normal))
            if wall.usesSize {
                // A ball on its way: the first place where it touches, edges and corners too.
                let start = particle.last - middle, step = particle.position - particle.last
                func apart(_ part: Double) -> SIMD3<Double> {
                    let place = start + step * part
                    return place - side * min(size.x / 2, max(-size.x / 2, simd_dot(place, side))) - forward * min(size.y / 2, max(-size.y / 2, simd_dot(place, forward)))
                }
                var low = 0.0, high = 1.0
                if simd_length(apart(0)) > edge {
                    for _ in 0..<40 { let a = low + (high - low) / 3, b = high - (high - low) / 3; if simd_length(apart(a)) < simd_length(apart(b)) { high = b } else { low = a } }
                    let nearest = high
                    guard simd_length(apart(nearest)) <= edge else { return }
                    low = 0
                    for _ in 0..<40 { let half = (low + high) / 2; if simd_length(apart(half)) > edge { low = half } else { high = half } }
                } else { high = 0 }
                let away = apart(high), distance = simd_length(away)
                let facing = distance > 1e-9 ? away / distance : simd_dot(step, normal) > 0 ? -normal : normal
                meet(facing, depth: max(0, -simd_dot(step * (1 - high) - facing * max(0, edge - distance), facing)))
                return
            }
            let height = simd_dot(away, normal), before = simd_dot(particle.last - middle, normal)
            guard height <= 0, before > 0, abs(simd_dot(away, side)) < size.x / 2, abs(simd_dot(away, forward)) < size.y / 2 else { return }
            meet(normal, depth: -height * 1.05)
        case .ball(let radius):
            let distance = simd_length(away), depth = radius + edge - distance
            if depth > 0 { meet(distance > 1e-6 ? away / distance : SIMD3(0, 1, 0), depth: depth) }
        case .edges, .sticks, .ground: break
        }
    }

    // MARK: Values made from others

    /// Values of particles that others can be made from. The first ones are single numbers.
    enum Quantity: String {
        case lifetimefraction, maxlifetime, size, opacity, speed, rotation, angularspeed, distancetocontrolpoint, distancetocamera, positionbetweentwocontrolpoints
        case runtime, timeofday, particlesystemtime, layertime
        case color, position, velocity, controlpoint, deltatocontrolpoint, directiontocontrolpoint, layerorigin
        var hasParts: Bool {
            switch self {
            case .color, .position, .velocity, .controlpoint, .deltatocontrolpoint, .directiontocontrolpoint, .layerorigin: true
            default: false
            }
        }
        var canChange: Bool {
            switch self {
            case .distancetocamera, .runtime, .timeofday, .particlesystemtime, .layertime, .controlpoint, .directiontocontrolpoint, .layerorigin: false
            default: true
            }
        }
        init?(name: String) { self.init(rawValue: name.lowercased().filter { $0.isLetter || $0.isNumber }) }
    }

    struct Remap {
        let input: Quantity, output: Quantity, operation: String, transform: String, scale: Double, octaves: Int
        let inputPart: String, outputPart: Int?, first: Int, second: Int, target: Int, targetEnd: Int, clamps: Bool, limits: Bool
        let from: (SIMD3<Double>, SIMD3<Double>), to: (SIMD3<Double>, SIMD3<Double>)

        init?(_ item: [String: Any], user: SceneEngineUser, isInitial: Bool = false) {
            func text(_ key: String, _ fallback: String) -> String { (item[key] as? String ?? fallback).lowercased() }
            func number(_ key: String, _ fallback: Double) -> Double { SceneEngineValue(item[key], user: user, fallback: [fallback]).base[0] }
            func point(_ key: String, _ fallback: Double) -> Int { min(7, max(0, Int(number(key, fallback)))) }
            guard let input = Quantity(name: text("input", isInitial ? "maxlifetime" : "lifetimefraction")), let output = Quantity(name: text("output", "size")),
                  input != .distancetocamera, output.canChange else { return nil }
            self.input = input; self.output = output
            operation = text("operation", "multiply"); transform = text("transformfunction", "none")
            scale = number("transforminputscale", 2); octaves = Int(min(16, max(1, number("transformoctaves", 3))))
            inputPart = text("inputcomponent", "all"); outputPart = ["x": 0, "y": 1, "z": 2][text("outputcomponent", "all")]
            first = point("inputcontrolpoint0", 0); second = point("inputcontrolpoint1", 1)
            target = point("outputcontrolpoint0", 0); targetEnd = point("outputcontrolpoint1", 1)
            let flags = Int(number("flags", 0))
            clamps = flags & 1 != 0; limits = flags & 2 != 0
            from = (vector(item["inputrangemin"]) ?? .zero, vector(item["inputrangemax"]) ?? SIMD3(1, 1, 1))
            to = (vector(item["outputrangemin"]) ?? .zero, vector(item["outputrangemax"]) ?? SIMD3(1, 1, 1))
        }

        private func read(_ particle: Particle, _ source: Source, _ time: Double) -> SIMD3<Double>? {
            func all(_ value: Double) -> SIMD3<Double> { SIMD3(repeating: value) }
            let value: SIMD3<Double>? = switch input {
            case .lifetimefraction: all(particle.age / particle.life)
            case .maxlifetime: all(particle.life)
            case .size: all(particle.size)
            case .opacity: all(particle.alpha)
            case .speed: all(simd_length(particle.velocity))
            case .rotation: all(particle.rotation.z)
            case .angularspeed: all(particle.spin.z)
            case .distancetocontrolpoint: source.points[first].map { all(simd_distance(particle.position, $0)) }
            case .positionbetweentwocontrolpoints: source.points[first].flatMap { a in
                source.points[second].map { b in all(simd_dot(particle.position - a, b - a) / max(1e-9, simd_length_squared(b - a))) }
            }
            case .runtime, .layertime: all(time)
            case .timeofday: all((Date().timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT())).truncatingRemainder(dividingBy: 86_400) / 86_400)
            case .particlesystemtime: all(source.time)
            case .color: particle.color
            case .position: particle.position - source.zero
            case .velocity: particle.velocity
            case .controlpoint: source.points[first].map { $0 - source.zero }
            case .deltatocontrolpoint: source.points[first].map { $0 - particle.position }
            case .directiontocontrolpoint: source.points[first].map { simd_length($0 - particle.position) > 1e-9 ? simd_normalize($0 - particle.position) : .zero }
            case .layerorigin: source.origin
            case .distancetocamera: nil
            }
            guard let value, input.hasParts else { return value }
            switch inputPart {
            case "x": return all(value.x)
            case "y": return all(value.y)
            case "z": return all(value.z)
            case "sum": return all(value.sum())
            case "average": return all(value.sum() / 3)
            case "max": return all(value.max())
            case "min": return all(value.min())
            default: return value
            }
        }

        private func transformed(_ value: Double) -> Double {
            let place = value * scale, part = place - place.rounded(.down)
            return switch transform {
            case "sine": sin(place * .pi - .pi / 2) * 0.5 + 0.5
            case "square": part.rounded()
            case "saw": part
            case "triangle": 1 - abs(2 * (abs(place) - abs(place).rounded(.down)) - 1)
            case "simplexnoise": SceneEngineNoise.value(place) * 0.5 + 0.5
            case "fbmnoise": SceneEngineNoise.layered(place, octaves) * 0.5 + 0.5
            default: value
            }
        }

        func apply(to particle: inout Particle, _ source: Source, time: Double, weight: Double) {
            guard var value = read(particle, source, time) else { return }
            for axis in 0..<3 {
                let width = from.1[axis] - from.0[axis]
                var part = (value[axis] - from.0[axis]) / (width == 0 ? 1.19e-7 : width)
                if clamps { part = min(1, max(0, part)) }
                value[axis] = to.0[axis] + (to.1[axis] - to.0[axis]) * transformed(part)
                if limits { value[axis] = min(1, max(0, value[axis])) }
            }
            func combine(_ old: SIMD3<Double>) -> SIMD3<Double> {
                var new = switch operation {
                case "remap": value
                case "add": old + value
                case "subtract": old - value
                default: old * value
                }
                if output.hasParts, let outputPart { let own = new[outputPart]; new = old; new[outputPart] = own }
                return weight == 1 ? new : old + (new - old) * weight
            }
            func combined(_ old: Double) -> Double { combine(SIMD3(repeating: old)).x }
            switch output {
            case .lifetimefraction: particle.age = combined(particle.age / particle.life) * particle.life
            case .maxlifetime: particle.life = max(0.001, combined(particle.life))
            case .size: particle.size = combined(particle.size)
            case .opacity: particle.alpha = combined(particle.alpha)
            case .speed:
                let now = simd_length(particle.velocity)
                if now > 1e-9 { particle.velocity *= combined(now) / now }
            case .rotation: particle.rotation.z = combined(particle.rotation.z)
            case .angularspeed: particle.spin.z = combined(particle.spin.z)
            case .distancetocontrolpoint:
                guard let point = source.points[target] else { return }
                let away = particle.position - point, now = simd_length(away)
                if now > 1e-9 { particle.position = point + away * (combined(now) / now) }
            case .positionbetweentwocontrolpoints:
                guard let a = source.points[target], let b = source.points[targetEnd], simd_length_squared(b - a) > 1e-9 else { return }
                let now = simd_dot(particle.position - a, b - a) / simd_length_squared(b - a)
                particle.position += (b - a) * (combined(now) - now)
            case .color: particle.color = combine(particle.color)
            case .position: particle.position = source.zero + combine(particle.position - source.zero)
            case .velocity: particle.velocity = combine(particle.velocity)
            case .deltatocontrolpoint: if let point = source.points[target] { particle.position = point - combine(point - particle.position) }
            default: break
            }
        }
    }

    /// Takes over what the particle has that this one belongs to.
    struct Inheritance {
        enum Target { case color, opacity, both, velocity, size, rotation, spin }
        let target: Target, operation: String
        init(_ item: [String: Any], isInitial: Bool = false) {
            let name = (item["input"] as? String ?? (isInitial ? "setcolor" : "setcoloropacity")).lowercased().filter(\.isLetter)
            operation = name.hasPrefix("multiply") ? "multiply" : name.hasPrefix("add") ? "add" : "set"
            target = name.contains("angular") ? .spin : name.contains("velocity") ? .velocity : name.contains("size") ? .size : name.contains("coloropacity") ? .both
                : name.contains("opacity") ? .opacity : name.contains("rotation") ? .rotation : .color
        }
        func apply(_ event: Particle, to particle: inout Particle, weight: Double) {
            func combine(_ old: SIMD3<Double>, _ given: SIMD3<Double>) -> SIMD3<Double> {
                let new = operation == "multiply" ? old * given : operation == "add" ? old + given : given
                return weight == 1 ? new : old + (new - old) * weight
            }
            if target == .color || target == .both { particle.color = combine(particle.color, event.color) }
            if target == .opacity || target == .both { particle.alpha = combine(SIMD3(repeating: particle.alpha), SIMD3(repeating: event.alpha)).x }
            switch target {
            case .spin: particle.spin = combine(particle.spin, event.spin)
            case .velocity: particle.velocity = combine(particle.velocity, event.velocity)
            case .size: particle.size = combine(SIMD3(repeating: particle.size), SIMD3(repeating: event.size)).x
            case .rotation: particle.rotation = combine(particle.rotation, event.rotation)
            default: break
            }
        }
    }

    // MARK: Flocks

    /// Particles that keep together, keep apart and fly the same way as their neighbours.
    struct Flock {
        let reach, near, apart, together, along: Double, most: Double?
        init(_ item: [String: Any], isFlat: Bool) {
            func number(_ key: String, _ flat: Double, _ deep: Double) -> Double { SceneEngineValue.number(item[key]) ?? (isFlat ? flat : deep) }
            reach = number("neighborthreshold", 50, 0.2); near = number("separationthreshold", 20, 0.02)
            apart = number("separationfactor", 15, 15); together = number("cohesionfactor", 2, 2); along = number("alignmentfactor", 1, 1)
            most = Int(number("flags", 1, 1)) & 1 != 0 ? number("maxspeed", 500, 1) : nil
        }

        /// In a large flock only some are looked at in each picture, for as much longer.
        func steer(_ particles: inout [Particle], _ members: [Int], _ picture: Int, _ seconds: Double, _ weight: (Particle) -> Double) {
            let stride = members.count / 200 + 1, phase = picture % stride, own = seconds * Double(stride)
            var group = phase * 4
            while group < members.count {
                let others = Swift.stride(from: (picture + group) % stride * 4, to: members.count, by: stride * 4).flatMap { $0..<min($0 + 4, members.count) }
                for index in members[group..<min(group + 4, members.count)] {
                    let place = particles[index].position, old = particles[index].velocity
                    var push = SIMD3<Double>(), pushes = 0.0, middle = SIMD3<Double>(), velocity = SIMD3<Double>(), count = 0.0
                    for other in others {
                        let other = particles[members[other]], away = place - other.position, distance = simd_length(away)
                        if distance > 0, distance < near { push += away * (near / distance - 1); pushes += 1 }
                        if distance < reach { middle += other.position; velocity += other.velocity; count += 1 }
                    }
                    var change = SIMD3<Double>()
                    if pushes > 0 { change += push / pushes * (apart * own) }
                    if count > 0 {
                        let turn: SIMD3<Double> = velocity / count - old, gather: SIMD3<Double> = middle / count - place
                        change += turn * (along * own)
                        change += gather * (together * own)
                    }
                    var new = old + change
                    let now = simd_length(new)
                    if let most, now > max(most, simd_length(old)) { new *= most / now }
                    particles[index].velocity += (new - old) * weight(particles[index])
                }
                group += stride * 4
            }
        }
    }
}
