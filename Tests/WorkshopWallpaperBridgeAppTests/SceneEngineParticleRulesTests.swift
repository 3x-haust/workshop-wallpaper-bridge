import XCTest
import simd
@testable import WorkshopWallpaperBridgeApp
@testable import WorkshopWallpaperCore

/// The rules of particle systems, as the original's documentation and its own example scenes describe them.
final class SceneEngineParticleRulesTests: XCTestCase {
    private typealias System = SceneEngineParticles
    private let still: [[String: Any]] = [["name": "lifetimerandom", "min": 1000, "max": 1000], ["name": "sizerandom", "min": 20, "max": 20]]
    private let move: [String: Any] = ["name": "movement"]

    private func system(_ emitter: [String: Any] = [:], _ initializers: [[String: Any]] = [], _ operators: [[String: Any]] = [], _ more: [String: Any] = [:],
                        override: [String: Any] = [:], files: [String: [String: Any]] = [:]) -> SceneEngineParticles {
        let one: [String: Any] = ["name": "sphererandom", "rate": 0, "instantaneous": 1, "distancemin": 0, "distancemax": 0]
        let settings: [String: Any] = ["maxcount": 200, "emitter": [one.merging(emitter) { $1 }], "initializer": still + initializers, "operator": operators]
        return System(settings: settings.merging(more) { $1 }, override: override, user: [:], seed: 7) { files[$0] }
    }

    private func run(_ system: SceneEngineParticles, _ seconds: Double, _ input: System.Input = .init()) {
        for index in 0..<Int((seconds * 100).rounded()) { var input = input; input.time = Double(index) / 100; system.step(0.01, input: input) }
    }

    private func flying(_ speed: String) -> [String: Any] { ["name": "velocityrandom", "min": speed, "max": speed] }
    private func points(_ all: [String: Any]...) -> [String: Any] { ["controlpoint": [["id": 0]] + all] }

    func testPlacesBetweenAndAroundPointsAreTakenInTurn() {
        let line: [String: Any] = ["name": "mapsequencebetweencontrolpoints", "count": 5]
        func places(_ more: [String: Any], _ emitter: [String: Any] = [:]) -> [SIMD3<Double>] {
            let made = system(["instantaneous": 7].merging(emitter) { $1 }, [line.merging(more) { $1 }], [], points(["id": 1, "offset": "100 0 0"]))
            made.step(0.001, input: .init())
            return made.particles.map(\.position)
        }
        XCTAssertEqual(places([:]).map { $0.x.rounded() }, [0, 25, 50, 75, 100, 0, 25], "Both ends count")
        XCTAssertEqual(places(["limitbehavior": "mirror"]).map { $0.x.rounded() }, [0, 25, 50, 75, 100, 75, 50])
        XCTAssertEqual(places(["bounds": "0.5 1"]).map { $0.x.rounded() }, [50, 63, 75, 88, 100, 50, 63])
        XCTAssertEqual(places(["flags": 8, "arcamount": 0.5]).map { $0.y.rounded() }, [0, 38, 50, 38, 0, 0, 38])
        let wide = places(["flags": 1], ["distancemin": 10, "distancemax": 10, "directions": "0 1 0"])
        XCTAssertEqual(simd_distance(wide[0], .zero), 0, accuracy: 0.001, "Nearer to the line towards its ends")
        XCTAssertEqual(simd_distance(wide[2], SIMD3(50, 0, 0)), 10, accuracy: 0.001)

        let ring = system(["instantaneous": 4, "distancemin": 10, "distancemax": 10], [["name": "mapsequencearoundcontrolpoint", "count": 4, "speedmin": "0 3 0", "speedmax": "0 3 0"]])
        ring.step(0.001, input: .init())
        for (particle, angle) in zip(ring.particles, [0, 0.5, 1, 1.5]) {
            let way = SIMD3(sin(angle * .pi), cos(angle * .pi), 0)
            XCTAssertLessThan(simd_distance(particle.position, way * 10), 0.001); XCTAssertLessThan(simd_distance(particle.velocity, way * 3), 0.001)
        }
    }

    func testEmittersPauseAndStopWhenTheyAreMeantTo() {
        func counts(_ emitter: [String: Any], at times: [Double]) -> [Int] {
            let made = system(["instantaneous": 0, "rate": 10].merging(emitter) { $1 })
            var now = 0.0
            return times.map { time in run(made, time - now); now = time; return made.particles.count }
        }
        let pauses: [String: Any] = ["flags": 4, "minperiodicduration": 1, "maxperiodicduration": 1, "minperiodicdelay": 1, "maxperiodicdelay": 1]
        for (found, wanted) in zip(counts(pauses, at: [0.9, 1.9, 2.9]), [9, 10, 19]) { XCTAssertEqual(Double(found), Double(wanted), accuracy: 2) }
        XCTAssertEqual(counts(pauses.merging(["maxtoemitperperiod": 3]) { $1 }, at: [0.9, 1.9, 2.9]), [3, 3, 6])
        XCTAssertEqual(Double(counts(["delay": 1, "duration": 0.5], at: [0.9, 3])[1]), 5, accuracy: 1)
        let cone = system(["instantaneous": 100, "distancemin": 10, "distancemax": 10, "directions": "1 1 1", "cone": 0.5])
        cone.step(0.001, input: .init())
        XCTAssertTrue(cone.particles.allSatisfy { $0.position.x >= -0.001 }, "Half a cone is one half of the ball")
    }

    func testEveryParticleHasACopyOfWhatFollowsIt() {
        let burst: [String: Any] = ["maxcount": 5, "initializer": still, "emitter": [["name": "sphererandom", "rate": 0, "instantaneous": 5, "distancemax": 0]],
                                    "operator": [["name": "inheritvaluefromevent", "input": "Set color"]]]
        func child(_ type: String, _ more: [String: Any] = [:]) -> [String: Any] { ["children": [["name": "burst", "type": type].merging(more) { $1 }]] }
        let red: [String: Any] = ["name": "colorrandom", "min": "255 0 0", "max": "255 0 0"]
        let follow = system(["instantaneous": 3], [red], [], child("eventfollow"), files: ["burst": burst])
        run(follow, 0.1)
        XCTAssertEqual(follow.children[0].sources.count, 3)
        XCTAssertEqual(follow.children[0].particles.count, 15, "How many there can be counts for each copy")
        XCTAssertEqual(follow.children[0].particles[0].color, SIMD3(1, 0, 0))
        let few = system(["instantaneous": 3], [], [], child("eventspawn", ["maxcount": 2]), files: ["burst": burst])
        run(few, 0.1)
        XCTAssertEqual(few.children[0].particles.count, 10)
        let never = system(["instantaneous": 3], [], [], child("eventspawn", ["probability": 0]), files: ["burst": burst])
        run(never, 0.1)
        XCTAssertTrue(never.children[0].particles.isEmpty)
    }

    func testSystemsBelowTakeTheirPointsFromAbove() {
        let start: [String: Any] = ["name": "sphererandom", "rate": 0, "instantaneous": 1, "distancemax": 0, "controlpoint": 1]
        func place(_ point: [String: Any], _ child: [String: Any]) -> SIMD3<Double> {
            let made = system([:], [], [], points(["id": 1, "offset": "30 40 0"]).merging(["children": [["name": "own", "type": "static"].merging(child) { $1 }]]) { $1 },
                              files: ["own": points(point).merging(["maxcount": 10, "emitter": [start], "initializer": still]) { $1 }])
            made.step(0.001, input: .init())
            return made.children[0].particles[0].position
        }
        XCTAssertEqual(place(["id": 1, "flags": 4, "parentcontrolpoint": 1], [:]), SIMD3(30, 40, 0))
        XCTAssertEqual(place(["id": 1, "offset": "5 0 0"], ["origin": "0 7 0"]), SIMD3(5, 7, 0))
        XCTAssertEqual(place(["id": 1, "offset": "5 0 0"], ["flags": 1, "controlpointstartindex": 1]), .zero, "Points can be where the particles above are")
    }

    func testPointsCanBeTurnedAndMoveWithTime() {
        let quarter = Double.pi / 2
        let turned = system(["controlpoint": 1], [flying("10 0 0")], [], points(["id": 1]), override: ["controlpointangle1": "0 0 \(quarter)", "brightness": 2.0])
        turned.step(0.001, input: .init())
        XCTAssertLessThan(simd_distance(turned.particles[0].velocity, SIMD3(0, 10, 0)), 0.001)
        XCTAssertEqual(turned.particles[0].color, SIMD3(2, 2, 2))
        let curve: [String: Any] = ["c0": [["frame": 0, "value": 0], ["frame": 30, "value": 100]], "options": ["fps": 30, "length": 30, "mode": "single"]]
        let moving = system([:], [], [["name": "maintaindistancetocontrolpoint", "controlpoint": 1, "distance": 10]], points(["id": 1]),
                            override: ["controlpoint1": ["animation": curve, "value": "0 0 0"] as [String: Any]])
        run(moving, 1)
        XCTAssertEqual(moving.particles[0].position.x, 89, accuracy: 1.5)
    }

    func testSpeedCanBeHeldBack() {
        let capped = system([:], [flying("500 0 0")], [move, ["name": "capvelocity", "maxspeed": 100]])
        run(capped, 1)
        XCTAssertEqual(simd_length(capped.particles[0].velocity), 100, accuracy: 0.001)
        let late = system([:], [["name": "lifetimerandom", "min": 1, "max": 1], flying("500 0 0")], [move, ["name": "capvelocity", "maxspeed": 100, "blendinstart": 0.5, "blendinend": 0.6]])
        run(late, 0.4)
        XCTAssertEqual(simd_length(late.particles[0].velocity), 500, accuracy: 0.001, "Not before it sets in")
        let braked = system([:], [flying("10 0 0")], [move, ["name": "reducemovementnearcontrolpoint", "distanceinner": 50, "distanceouter": 60, "reductioninner": 1000]])
        run(braked, 1)
        XCTAssertLessThan(braked.particles[0].position.x, 0.2)
    }

    func testWallsAnswerInTheirOwnWays() {
        func fall(_ wall: [String: Any], _ seconds: Double = 1, _ input: System.Input = .init()) -> System {
            let made = system([:], [flying("20 -100 0")], [move, wall])
            run(made, seconds, input)
            return made
        }
        let floor: [String: Any] = ["name": "collisionplane", "distance": -50]
        XCTAssertEqual(fall(floor.merging(["bouncefactor": 0.5]) { $1 }).particles[0].velocity.y, 50, accuracy: 0.001)
        let slid = fall(floor.merging(["collisionbehavior": "slide"]) { $1 }).particles[0]
        XCTAssertEqual(slid.position.y, -50, accuracy: 0.001); XCTAssertEqual(slid.position.x, 20, accuracy: 0.5)
        XCTAssertEqual(fall(floor.merging(["collisionbehavior": "stop"]) { $1 }).particles[0].velocity, .zero)
        XCTAssertTrue(fall(floor.merging(["collisionbehavior": "delete"]) { $1 }).particles.isEmpty)
        let ball = fall(["name": "collisionsphere", "origin": "0 -100 0", "collisionbehavior": "stop"]).particles[0]
        XCTAssertEqual(simd_distance(ball.position, SIMD3(0, -100, 0)), 50, accuracy: 1)
        let past = fall(["name": "collisionquad", "origin": "200 -50 0", "size": "100 100"]).particles[0]
        XCTAssertLessThan(past.position.y, -90, "Next to it there is nothing to meet")
        var place = matrix_identity_double4x4; place.columns.3 = SIMD4(100, 30, 0, 1)
        let edges = fall(["name": "collisionbounds", "collisionbehavior": "slide"], 1, .init(bounds: SIMD2(200, 200), place: place)).particles[0]
        XCTAssertEqual(edges.position.y, -30, accuracy: 0.001)
    }

    func testParticlesFollowAPath() {
        let path = ScenePath([SIMD3(0.0, 0, 0), SIMD3(100, 0, 0)].map { ScenePath.Knot(id: 0, bend: .corner, position: $0) })
        func places(_ route: [String: Any], _ seconds: Double, _ emitter: [String: Any] = [:]) -> [SIMD3<Double>] {
            let made = system(emitter, [], [["name": "movementpath", "speedmin": 50, "speedmax": 50].merging(route) { $1 }])
            run(made, seconds, .init(path: (path, matrix_identity_double4x4)))
            return made.particles.map(\.position)
        }
        XCTAssertEqual(places([:], 1)[0].x, 50, accuracy: 1); XCTAssertEqual(places([:], 1)[0].y, 0, accuracy: 1e-6)
        XCTAssertEqual(places([:], 4)[0].x, 100, accuracy: 1e-6, "It stops at the end of an open path")
        XCTAssertEqual(places(["endbehavior": 2], 3)[0].x, 50, accuracy: 1.5)
        XCTAssertEqual(places(["endbehavior": 3], 3)[0].x, 50, accuracy: 1.5)
        XCTAssertTrue(places(["endbehavior": 4], 3).isEmpty)
        XCTAssertEqual(places(["start": 1, "end": 0], 1, ["origin": "100 0 0"])[0].x, 50, accuracy: 1)
        let started = places(["speedmin": 0, "speedmax": 0], 0.02, ["name": "layerpath", "instantaneous": 5, "sequential": true, "sequencecount": 5]).map(\.x)
        for (x, wanted) in zip(started, [0.0, 25, 50, 75, 100]) { XCTAssertEqual(x, wanted, accuracy: 0.5) }
        XCTAssertEqual(started.count, 5)
    }

    func testAPathDrawsParticlesAlong() {
        let path = ScenePath([SIMD3(-500.0, 50, 0), SIMD3(500, 50, 0)].map { ScenePath.Knot(id: 0, bend: .corner, position: $0) })
        let made = system([:], [], [move, ["name": "forcepath", "strength": 100, "attraction": 0]]), near = system([:], [], [move, ["name": "forcepath", "radius": 20]])
        run(made, 1, .init(path: (path, matrix_identity_double4x4))); run(near, 1, .init(path: (path, matrix_identity_double4x4)))
        XCTAssertEqual(made.particles[0].velocity.x, 100, accuracy: 3); XCTAssertEqual(made.particles[0].velocity.y, 0, accuracy: 1e-6)
        XCTAssertEqual(near.particles[0].velocity, .zero, "It is too far away to be drawn")
    }

    func testParticlesLieOnWhatOtherLayersAre() throws {
        let floor = SceneEngineGround([(SIMD3(-500, -50, -500), SIMD3(500, -50, -500), SIMD3(0, -50, 900))])
        let onGround = system([:], [flying("0 -100 0")], [move, ["name": "collisionmodelstatic", "collisionbehavior": "stop"]])
        run(onGround, 2, .init(grounds: [0: (floor, matrix_identity_double4x4)]))
        XCTAssertEqual(onGround.particles[0].position.y, -50, accuracy: 2)
        let stick = try XCTUnwrap(SceneEngineStick(half: SIMD3(100, 10, 1), moved(0, -60)))
        let onStick = system([:], [flying("0 -100 0")], [move, ["name": "collisionmodel", "collisionbehavior": "stop"]])
        run(onStick, 2, .init(sticks: [0: [stick]]))
        XCTAssertEqual(onStick.particles[0].position.y, -50, accuracy: 2)
    }

    private func moved(_ x: Double, _ y: Double) -> double4x4 { var output = matrix_identity_double4x4; output.columns.3 = SIMD4(x, y, 0, 1); return output }

    func testValuesCanComeFromOtherValues() {
        let near: [String: Any] = ["name": "remapvalue", "input": "distancetocontrolpoint", "inputrangemax": 100, "operation": "remap", "output": "color", "outputrangemin": "1 0 0", "outputrangemax": "0 0 1"]
        let made = system(["origin": "50 0 0"], [], [near])
        run(made, 0.1)
        XCTAssertLessThan(simd_distance(made.particles[0].color, SIMD3(0.5, 0, 0.5)), 0.001)
        let sized = system(["origin": "25 0 0"], [["name": "remapinitialvalue", "input": "distancetocontrolpoint", "inputrangemax": 50, "operation": "multiply"]])
        run(sized, 0.1)
        XCTAssertEqual(sized.particles[0].size, 5, accuracy: 0.001, "Half as large as the ten it would have")
        let wave = system([:], [], [["name": "remapvalue", "input": "particlesystemtime", "output": "opacity", "transformfunction": "sine"]])
        run(wave, 0.5)
        XCTAssertEqual(wave.particles[0].alpha, 1, accuracy: 0.01, "Two make one full wave")
        run(wave, 0.5)
        XCTAssertEqual(wave.particles[0].alpha, 0, accuracy: 0.01)
        XCTAssertEqual(system([:], [], [["name": "remapvalue", "input": "moonphase"]]).missing.count, 1, "What is not known is said")
        for item in [near] { XCTAssertTrue(system([:], [], [item]).missing.isEmpty) }
    }

    func testFlocksKeepTogether() {
        func spread(_ operators: [[String: Any]]) -> Double {
            let made = system(["instantaneous": 40, "distancemax": 40, "speedmin": 20, "speedmax": 20], [], [move] + operators)
            run(made, 2)
            let middle = made.particles.reduce(SIMD3<Double>()) { $0 + $1.position } / 40
            return made.particles.map { simd_distance($0.position, middle) }.reduce(0, +) / 40
        }
        XCTAssertLessThan(spread([["name": "boids", "neighborthreshold": 200, "separationfactor": 0, "cohesionfactor": 5, "alignmentfactor": 5]]), spread([]) / 2)
    }

    func testSoundDrivesOnlyWhatListens() {
        func count(_ emitter: [String: Any], left: Float, right: Float) -> Int {
            let made = system(["instantaneous": 0, "rate": 10].merging(emitter) { $1 })
            run(made, 1, .init(audioLeft: [Float](repeating: left, count: 64), audioRight: [Float](repeating: right, count: 64)))
            return made.particles.count
        }
        XCTAssertEqual(Double(count([:], left: 0, right: 0)), 10, accuracy: 1)
        XCTAssertEqual(count(["audioprocessingmode": 1], left: 0.5, right: 1), 0)
        XCTAssertEqual(Double(count(["audioprocessingmode": 2], left: 0.5, right: 1)), 10, accuracy: 1)
        XCTAssertEqual(count(["audioprocessingmode": 3], left: 0.5, right: 1), 0)
    }

    func testRibbonsCarryTheirTextureFromEndToEnd() {
        func rows(_ renderer: [String: Any], _ emitter: [String: Any] = ["instantaneous": 5]) -> [Double] {
            let made = system(emitter, [flying("10 0 0"), ["name": "mapsequencebetweencontrolpoints", "count": 5]], [move], points(["id": 1, "offset": "100 0 0"]).merging(["renderer": [renderer]]) { $1 })
            run(made, 1.05)
            return made.ribbons.first?.map { ($0.along * 100).rounded() / 100 } ?? []
        }
        XCTAssertEqual(rows(["name": "rope", "subdivision": 0, "uvsmoothing": false]), [1, 0.75, 0.5, 0.25, 0])
        XCTAssertEqual(rows(["name": "rope", "subdivision": 0, "uvsmoothing": false, "uvscale": 0.5]).last, 0.56)
        // Every point leans the way its neighbours lie, and pieces start and end slowly.
        let bend = system(["instantaneous": 3], [flying("0 0 0"), ["name": "mapsequencebetweencontrolpoints", "count": 3]], [],
                          points(["id": 1, "offset": "100 0 0"]).merging(["renderer": [["name": "rope", "subdivision": 3]]]) { $1 })
        run(bend, 0.1)
        let curve = bend.ribbons[0].map(\.position.x)
        XCTAssertEqual(curve.count, 9); XCTAssertEqual(curve[4], 50, accuracy: 0.001); XCTAssertEqual(curve[1], 4.856, accuracy: 0.001)
        XCTAssertEqual(bend.ribbons[0][4].way.x, bend.ribbons[0][4].size, accuracy: 0.001)
        let trail = rows(["name": "ropetrail", "subdivision": 0, "segments": 4, "length": 1], [:])
        XCTAssertEqual(trail.first, 0); XCTAssertEqual(trail, trail.sorted()); XCTAssertLessThanOrEqual(trail.last ?? 2, 4.0 / 3 + 0.01, "The last piece is on its way out")
        XCTAssertFalse(system([:], [], [], ["renderer": [] as [Any]]).isDrawn)
    }
}
