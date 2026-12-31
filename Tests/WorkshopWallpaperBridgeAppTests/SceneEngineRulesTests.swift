import ImageIO
import UniformTypeIdentifiers
import XCTest
import simd
@testable import WorkshopWallpaperBridgeApp
@testable import WorkshopWallpaperCore

/// How particles, cameras and shaders behave, as measured on the original with scenes made for that.
final class SceneEngineRulesTests: XCTestCase {
    func testQualityKeptByAnEarlierVersionStaysReadable() throws {
        let old = try JSONDecoder().decode(RenderQuality.self, from: Data(#"{"framesPerSecond": 25, "shadows": "high", "textures": "gone"}"#.utf8))
        XCTAssertEqual(old, RenderQuality(framesPerSecond: 25, shadows: .high))
        for preset in RenderQuality.Preset.allCases {
            let copy = try JSONDecoder().decode(RenderQuality.self, from: JSONEncoder().encode(preset.quality))
            XCTAssertEqual(copy, preset.quality)
        }
        XCTAssertEqual(RenderQuality.Preset.allCases.map(\.quality.softensShadows), [false, false, false, true])
        XCTAssertEqual(RenderQuality.Preset.allCases.map(\.quality.occlusion), [.off, .off, .high, .ultra])
        XCTAssertFalse(RenderQuality(shadows: .medium, softShadows: true).softensShadows)
    }

    private let still: [[String: Any]] = [["name": "lifetimerandom", "min": 1000, "max": 1000], ["name": "sizerandom", "min": 20, "max": 20]]
    private let one: [String: Any] = ["name": "sphererandom", "rate": 0, "instantaneous": 1, "distancemin": 0, "distancemax": 0]

    private func system(_ operators: [[String: Any]] = [], initializers: [[String: Any]] = [], emitter: [String: Any] = [:], override: [String: Any] = [:],
                        version: Int = 5, _ more: [String: Any] = [:], child: [String: Any]? = nil) -> SceneEngineParticles {
        let settings: [String: Any] = ["maxcount": 100, "emitter": [one.merging(emitter) { $1 }], "initializer": still + initializers,
                                       "operator": operators].merging(more) { $1 }
        return SceneEngineParticles(settings: settings, override: override, user: [:], version: version, seed: 1) { _ in child }
    }

    private func run(_ system: SceneEngineParticles, _ seconds: Double, place: double4x4 = matrix_identity_double4x4) {
        for _ in 0..<Int((seconds * 100).rounded()) { system.step(0.01, input: .init(place: place)) }
    }

    private func assert(_ value: SIMD3<Double>, _ x: Double, _ y: Double, _ z: Double, accuracy: Double = 0.01, _ message: String = "", line: UInt = #line) {
        for (a, b) in zip([value.x, value.y, value.z], [x, y, z]) { XCTAssertEqual(a, b, accuracy: accuracy, "\(value) \(message)", line: line) }
    }

    func testASignKeepsParticlesOnOneSide() {
        let made = system(emitter: ["instantaneous": 100, "distancemax": 100, "directions": "1 1 1", "sign": "0 -1 1"])
        made.step(0.01, input: .init())
        let places = made.particles.map(\.position)
        XCTAssertEqual(places.count, 100)
        XCTAssertTrue(places.allSatisfy { $0.y <= 0 && $0.z >= 0 })
        XCTAssertTrue(places.contains { $0.x < 0 } && places.contains { $0.x > 0 })
    }

    func testAChosenColorReplacesTheSystemsOwn() {
        let fixed: [String: Any] = ["name": "colorrandom", "min": "255 128 64", "max": "255 128 64"]
        func color(_ tint: String?, _ version: Int, _ initializers: [[String: Any]], _ operators: [[String: Any]] = []) -> SIMD3<Double> {
            let made = system(operators, initializers: initializers, override: tint.map { ["colorn": $0] } ?? [:], version: version)
            made.step(0.01, input: .init())
            return made.particles[0].color
        }
        assert(color(nil, 5, [fixed]), 1, 0.502, 0.251)
        assert(color("0.2 0.5 1", 5, []), 0.2, 0.5, 1)
        assert(color("0.2 0.5 1", 5, [fixed]), 0.2, 0.5, 1)
        assert(color("0.2 0.5 1", 4, [fixed]), 0.04, 0.25, 1, "Before version 5 the color counts twice")
        assert(color("1 0.502 0.251", 4, [fixed]), 1, 0.502, 0.251, "Choosing the color it has changes nothing")
        let change: [String: Any] = ["name": "colorchange", "startvalue": "1 0 0", "endvalue": "1 0 0"]
        assert(color("0.2 0.5 1", 5, [], [change]), 0.2, 0.5, 1)
        assert(color("0.2 0.5 1", 4, [], [change]), 0.04, 0.25, 1)
    }

    func testTheRateIsHowFastTimePassesAndTheCountHowMuchAppears() {
        let moving: [[String: Any]] = [["name": "velocityrandom", "min": "10 0 0", "max": "10 0 0"]]
        for rate in [0.5, 1, 2] {
            let made = system([["name": "movement"]], initializers: moving, override: ["rate": rate])
            run(made, 1)
            XCTAssertEqual(made.particles[0].position.x, 10 * rate, accuracy: 0.3)
        }
        let flowing = system(emitter: ["instantaneous": 0, "rate": 10], override: ["count": 2.0])
        run(flowing, 1)
        XCTAssertEqual(Double(flowing.particles.count), 20, accuracy: 1)
        let full = system(emitter: ["instantaneous": 0, "rate": 1000], override: ["count": 0.1], ["maxcount": 5])
        run(full, 1)
        XCTAssertEqual(full.particles.count, 5, "The count does not change how many there can be")
    }

    func testParticlesOfParticlesFollowTheSameChoices() {
        let child: [String: Any] = ["maxcount": 1, "emitter": [one], "initializer": still]
        let made = system(override: ["size": 2.0, "alpha": 0.5, "colorn": "0 1 0"], ["children": [["name": "child.json", "type": "static"]]], child: child)
        made.step(0.01, input: .init())
        XCTAssertEqual(made.children[0].particles[0].size, 20)
        XCTAssertEqual(made.children[0].particles[0].alpha, 0.5)
        assert(made.children[0].particles[0].color, 0, 1, 0)
    }

    func testChoosingTheColorASystemHasLeavesItsChildrenAlone() {
        func colored(_ color: String) -> [String: Any] { ["name": "colorrandom", "min": color, "max": color] }
        let child: [String: Any] = ["maxcount": 1, "emitter": [one], "initializer": still + [colored("128 64 0")]]
        func color(_ tint: String) -> SIMD3<Double> {
            let made = system(initializers: [colored("255 64 64")], override: ["colorn": tint], ["children": [["name": "child.json"]]], child: child)
            made.step(0.01, input: .init())
            return made.children[0].particles[0].color
        }
        assert(color("1 0.251 0.251"), 0.502, 0.251, 0)
        assert(color("0 1 0"), 0, 1, 0)
    }

    func testParticlesOfTheSceneStayWhereTheyAppeared() {
        let turn = double4x4(simd_quatd(angle: .pi / 2, axis: SIMD3(0, 0, 1))), scale = double4x4(diagonal: SIMD4(0.5, 0.5, 0.5, 1))
        func place(_ x: Double) -> double4x4 { var move = matrix_identity_double4x4; move.columns.3 = SIMD4(x, 0, 0, 1); return move * turn * scale }
        let made = system([["name": "movement", "gravity": "0 0 0"]], initializers: [["name": "velocityrandom", "min": "20 0 0", "max": "20 0 0"]], ["flags": 1])
        made.step(0.01, input: .init(place: place(100)))
        run(made, 1, place: place(500))
        assert(made.particles[0].position, 100, 10, 0, accuracy: 0.2, "The way is turned and sized with the layer, the start is not left behind")
        XCTAssertEqual(made.particles[0].size, 10)
    }

    func testForcesHaveTheOriginalsStrength() {
        func points(_ point: [String: Any]) -> [String: Any] { ["controlpoint": [["offset": "0 0 0"], point]] }
        let move: [String: Any] = ["name": "movement"]
        func end(_ operators: [[String: Any]], _ more: [String: Any], _ override: [String: Any] = [:]) -> SIMD3<Double> {
            let made = system([move] + operators, override: override, more)
            // Forces act a little shorter when there are only thirty pictures a second.
            for _ in 0..<60 { made.step(1.0 / 30, input: .init()) }
            return made.particles[0].position
        }
        let far = points(["offset": "1000 0 0"])
        let pull: [String: Any] = ["name": "controlpointattract", "controlpoint": 1, "scale": 10, "threshold": 2000]
        assert(end([pull], far), 8, 0, 0, accuracy: 0.2, "Weaker towards the edge of its reach")
        assert(end([pull], far, ["speed": 2.0]), 16, 0, 0, accuracy: 0.4)
        let around: [String: Any] = ["name": "vortex", "controlpoint": 1, "axis": "0 0 3", "distanceinner": 500, "distanceouter": 1500, "speedinner": 20, "speedouter": 0]
        assert(end([around], far), 0, 16, 0, accuracy: 0.4)
        let held: [String: Any] = ["name": "vortex_v2", "controlpoint": 1, "axis": "0 0 1", "distanceinner": 1, "distanceouter": 1, "speedinner": 60, "speedouter": 60, "flags": 2]
        let circle = system([move, held], points(["offset": "100 0 0"]))
        run(circle, 4)
        XCTAssertEqual(simd_distance(circle.particles[0].position, SIMD3(100, 0, 0)), 100, accuracy: 0.5, "Neither drawn in nor let go")
        XCTAssertGreaterThan(abs(circle.particles[0].position.y), 5)
        let free = system([move, held.merging(["flags": 0]) { $1 }], points(["offset": "100 0 0"]))
        run(free, 4)
        XCTAssertGreaterThan(simd_distance(free.particles[0].position, SIMD3(100, 0, 0)), 150)
    }

    func testParticlesFillABallThatIsFlattenedAndThenPushedOutward() {
        func scattered(_ emitter: [String: Any]) -> [SceneEngineParticles.Particle] {
            let made = system(emitter: ["instantaneous": 4000].merging(emitter) { $1 }, ["maxcount": 4000])
            made.step(0.0001, input: .init())
            return made.particles
        }
        func share(_ particles: [SceneEngineParticles.Particle], below limit: Double) -> Double {
            Double(particles.filter { simd_length($0.position) < limit }.count) / Double(particles.count)
        }
        let ring = scattered(["directions": "1 0 1", "distancemin": 8, "distancemax": 12])
        XCTAssertEqual(ring.count, 4000)
        XCTAssertTrue(ring.allSatisfy { $0.position.y == 0 && (7.99...12.01).contains(simd_length($0.position)) })
        // Measured: 9, 27, 36 and 28 of a hundred from the inside out.
        for (limit, expected) in [(9.0, 0.092), (10, 0.35), (11, 0.711)] { XCTAssertEqual(share(ring, below: limit), expected, accuracy: 0.03) }
        let narrow = scattered(["directions": "1 0 0.3", "distancemin": 8, "distancemax": 12, "speedmin": 3, "speedmax": 3])
        XCTAssertGreaterThan(narrow.map { abs($0.position.z) }.max() ?? 0, 8, "The inner distance is the same all around")
        XCTAssertTrue(narrow.allSatisfy { abs(simd_length($0.velocity) - 3) < 0.001 }, "Directions do not slow anything down")
        let box = scattered(["name": "boxrandom", "directions": "1 0 1", "distancemin": "0 0 0", "distancemax": "1 0 0.3", "speedmin": 3, "speedmax": 3])
        XCTAssertTrue(box.allSatisfy { simd_distance($0.velocity, simd_normalize($0.position) * 3) < 0.01 }, "Particles of a box fly away from its middle")
    }

    func testStoppingTakesParticlesAwaySoPlayingAgainDoesNotDoubleThem() {
        let made = system(override: [:], ["children": [["name": "child"]]], child: ["maxcount": 5, "emitter": [one], "initializer": still])
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 1); XCTAssertEqual(made.children[0].particles.count, 1)
        made.stop()
        XCTAssertTrue(made.particles.isEmpty && made.children[0].particles.isEmpty)
        made.restart()
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 1); XCTAssertEqual(made.children[0].particles.count, 1)
    }

    func testAPausedSystemGoesOnAndAFinishedOneStartsOver() {
        let made = system(override: [:], [:])
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 1)
        made.isStopped = true; made.play()
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 1, "What was there stays, nothing is doubled")
        made.stop(); made.play()
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 1)
        made.isStopped = true; made.burst(2)
        run(made, 0.1)
        XCTAssertEqual(made.particles.count, 3, "A burst comes even while nothing else appears")
    }

    func testConditionsOfEffects() {
        XCTAssertTrue(SceneEngineRules.holds(nil, [:]))
        XCTAssertTrue(SceneEngineRules.holds(["mode": 1], ["MODE": 1])); XCTAssertFalse(SceneEngineRules.holds(["mode": 1], [:]))
        let either: [[String: Any]] = [["a": 1, "b": 1], ["c": ["op": "ge", "value": 2]]]
        XCTAssertFalse(SceneEngineRules.holds(either, ["A": 1, "C": 1]))
        XCTAssertTrue(SceneEngineRules.holds(either, ["A": 1, "B": 1])); XCTAssertTrue(SceneEngineRules.holds(either, ["C": 3]))
        for (rule, low, same, high) in [("gt", false, false, true), ("le", true, true, false), ("lt", true, false, false), ("ne", true, false, true)] {
            XCTAssertEqual([1, 2, 3].map { SceneEngineRules.holds(["x": ["op": rule, "value": 2] as [String: Any]], ["X": $0]) }, [low, same, high], rule)
        }
    }

    func testACurveCanLeadFromItsLastKeyToItsFirst() {
        func value(_ frame: Double, closed: Bool) -> Double {
            SceneEngineValue(["value": 0, "animation": ["options": ["fps": 1, "length": 10, "mode": "loop", "wraploop": closed] as [String: Any],
                                                       "c0": [["frame": 2, "value": 0], ["frame": 6, "value": 12]]] as [String: Any]] as [String: Any], user: [:], fallback: [0]).value(at: frame)[0]
        }
        XCTAssertEqual(value(4, closed: true), 6, accuracy: 0.001); XCTAssertEqual(value(8, closed: true), 6, accuracy: 0.001)
        XCTAssertEqual(value(0, closed: true), 0, accuracy: 0.001); XCTAssertEqual(value(8, closed: false), 12, accuracy: 0.001)
    }

    func testHandlesBendACurve() {
        func handle(_ x: Double, _ y: Double) -> [String: Any] { ["enabled": true, "x": x, "y": y] }
        let keys: [[String: Any]] = [["frame": 0, "value": 0, "front": handle(1, 0), "back": handle(-1, 0)], ["frame": 20, "value": 1, "front": handle(1.5, 0.3), "back": handle(-1, 0.2)],
                                     ["frame": 50, "value": 0.5, "front": handle(1, 0), "back": handle(-0.4, -0.5)], ["frame": 60, "value": 2, "step": true]]
        let value = SceneEngineValue(["value": 1, "animation": ["c0": keys, "options": ["fps": 30, "length": 70, "mode": "loop"] as [String: Any]]] as [String: Any], user: [:], fallback: [0])
        for (frame, expected) in [(1, 0.0041), (3, 0.0412), (5, 0.1254), (10, 0.575), (15, 0.9713), (20, 1), (25, 1.043), (30, 1.0289), (35, 0.9374), (55, 0.5), (65, 2)] {
            XCTAssertEqual(value.value(at: Double(frame) / 30 + 1e-6)[0], expected, accuracy: 0.0002, "\(frame)")
        }
    }

    func testAPropertyMayFollowTheClockOfAnother() {
        let own: [String: Any] = ["value": 0, "animation": ["options": ["fps": 1, "length": 10, "mode": "single"] as [String: Any], "c0": [["frame": 0, "value": 0], ["frame": 10, "value": 10]]] as [String: Any]]
        let following: [String: Any] = ["value": 0, "animation": ["options": ["parent": ["key": "alpha"]], "c0": [["frame": 0, "value": 0], ["frame": 10, "value": 100]]] as [String: Any]]
        let linked = SceneEngineTimeline.linked(["alpha": own, "brightness": following], shared: [:]) as? [String: Any]
        let value = SceneEngineValue(linked?["brightness"], user: [:], fallback: [0])
        XCTAssertEqual(value.value(at: 4)[0], 40, accuracy: 0.001); XCTAssertEqual(value.value(at: 30)[0], 100, accuracy: 0.001)
    }

    func testJointsHeldByAScriptTakeAlongWhatHangsOnThem() {
        func joint(_ parent: Int, _ x: Double) -> SceneModel.Joint {
            let pose = SceneModel.Pose(translation: SIMD3(x, 0, 0))
            return SceneModel.Joint(name: "j\(parent)", parent: parent, bind: pose, rest: pose)
        }
        let model = SceneModel(joints: [joint(-1, 1), joint(0, 2), joint(1, 3)]), rig = SceneEngineRig(model: model, tracks: [])
        func ends() -> [Double] { rig.placements.map { $0.columns.3.x } }
        XCTAssertEqual(ends(), [1, 3, 6])
        rig.step(0.1, time: 0, objects: [:], bends: [[1, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 10, 0, 0, 1]])
        XCTAssertEqual(ends(), [1, 11, 14])
        rig.step(0.1, time: 0, objects: [:])
        XCTAssertEqual(ends(), [1, 3, 6], "Let go, it returns")
    }

    func testTextsGrowWithTheirPaddingAndKeepToTheirLimits() {
        func size(_ more: [String: Any], _ text: String = "one two three four") -> SIMD2<Double> { SceneEngineText(values: ["pointsize": 10, "padding": 0].merging(more) { $1 }) { _ in nil }.size(text) }
        let plain = size([:])
        XCTAssertEqual(size(["padding": 20]), plain + 40); XCTAssertEqual(size(["padding": "10 20"]), plain + SIMD2(20, 40))
        XCTAssertGreaterThan(size(["spacing": "4 0"]).x, plain.x)
        let narrow = size(["limitwidth": true, "maxwidth": 200])
        XCTAssertLessThanOrEqual(narrow.x, 200); XCTAssertGreaterThan(narrow.y, plain.y * 1.9)
        XCTAssertEqual(size(["limitwidth": true, "maxwidth": 200, "limitrows": true, "maxrows": 1, "limituseellipsis": true]).y, plain.y, accuracy: 0.01)
        XCTAssertEqual(size([:], ""), SIMD2(2, 2), "An empty text is still something")
    }

    func testNumbersMayBeSeparatedByCommas() {
        XCTAssertEqual(SceneEngineValue.numbers("0.0, 1.0"), [0, 1])
        XCTAssertEqual(SceneEngineValue.numbers("1,2 3"), [1, 2, 3])
    }

    func testControlPointsCanBeMovedAndCanBelongToTheScene() {
        var place = double4x4(diagonal: SIMD4(0.5, 0.5, 0.5, 1)); place.columns.3 = SIMD4(300, 500, 0, 1)
        func start(_ flags: Int, _ own: String?, isInWorld: Bool) -> SIMD3<Double> {
            let made = system(emitter: ["controlpoint": 1], override: own.map { ["controlpoint1": $0] } ?? [:],
                              ["flags": isInWorld ? 1 : 0, "controlpoint": [["offset": "0 0 0"], ["offset": "100 0 0", "flags": flags]]])
            made.step(0.01, input: .init(place: place))
            let position = made.particles[0].position
            guard !isInWorld else { return position }
            let moved = place * SIMD4(position, 1)
            return SIMD3(moved.x, moved.y, moved.z)
        }
        assert(start(0, nil, isInWorld: false), 350, 500, 0)
        assert(start(0, "0 60 0", isInWorld: false), 300, 530, 0)
        assert(start(2, nil, isInWorld: false), 100, 0, 0)
        assert(start(2, "20 60 0", isInWorld: false), 20, 60, 0)
    }

    func testTheFloorSeesTheSceneFromBelow() {
        let view = SceneEngineView.camera(eye: SIMD3(0, 2, 5), center: .zero, up: SIMD3(0, 1, 0), fieldOfView: 50, aspect: 1, near: 0.1, far: 100)
        func show(_ view: SceneEngineView, _ point: SIMD3<Double>) -> SIMD2<Double> { let clip = view.matrix * SIMD4(point, 1); return SIMD2(clip.x, clip.y) / clip.w }
        let above = show(view, SIMD3(1, -1, 0)), mirrored = show(view.mirrored, SIMD3(1, 1, 0))
        XCTAssertEqual(above.x, mirrored.x, accuracy: 1e-9); XCTAssertEqual(above.y, -mirrored.y, accuracy: 1e-9)
    }

    func testShadersThatTurnPicturesOverForOneLanguageAreRead() {
        let turning = "#ifdef HLSL\nuv.y = 1.0 - uv.y;\n#endif", other = "#ifdef HLSL\nuv.x = 0.0;\n#endif", without = "#if !HLSL\nuv.y = -uv.y;\n#endif"
        XCTAssertTrue(SceneEngineShaderSource.upright(turning).hasPrefix("#if 1"))
        XCTAssertTrue(SceneEngineShaderSource.upright(without).hasPrefix("#if 0"))
        XCTAssertEqual(SceneEngineShaderSource.upright(other), other)
        XCTAssertEqual(SceneEngineShaderSource.fitted("a;\nint x = 1; float y = z;", to: "ERROR: 0:2: Incompatible types in initialization")?.components(separatedBy: "\n").count, 4)
    }

    func testAPreviewThatStartsEmptyShowsALaterFrame() throws {
        func frame(_ colors: [CGColor]) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            for (index, color) in colors.enumerated() { context.setFillColor(color); context.fill(CGRect(x: index * 20, y: 0, width: 40, height: 40)) }
            return try XCTUnwrap(context.makeImage())
        }
        func still(_ frames: [CGImage]) throws -> CGImage {
            let data = NSMutableData(), target = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames.count, nil))
            frames.forEach { CGImageDestinationAddImage(target, $0, nil) }
            XCTAssertTrue(CGImageDestinationFinalize(target))
            return try XCTUnwrap(CGImageSourceCreateWithData(data, nil).flatMap(PreviewStill.image))
        }
        func left(_ image: CGImage) throws -> CGFloat { try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 5, y: 20)).redComponent }
        let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1), red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        XCTAssertGreaterThan(try left(still([frame([black]), frame([red, black]), frame([red, black])])), 0.8)
        XCTAssertLessThan(try left(still([frame([black, red]), frame([red, black])])), 0.2)
    }

    // MARK: Lamps

    private func seen(_ matrix: double4x4, _ point: SIMD3<Double>) -> SIMD3<Double> { let clip = matrix * SIMD4(point, 1); return SIMD3(clip.x, clip.y, clip.z) / clip.w }

    func testALampLooksAlongEveryAxisOnce() {
        let origin = SIMD3<Double>(3, -2, 5), ways: [SIMD3<Double>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
        for (view, way) in zip(SceneEngineShadows.faces(around: origin), ways) {
            assert(seen(view, origin + way * 7), 0, 0, -7, "What lies that way is straight ahead")
            XCTAssertEqual(simd_determinant(view), 1, accuracy: 1e-9, "Fronts stay fronts")
        }
    }

    func testTheShapeAroundALampHoldsItsLight() {
        var lamp = SceneEngineLighting.Shining(kind: .spot)
        lamp.origin = SIMD3(10, 0, 0); lamp.direction = SIMD3(0, 1, 0); lamp.radius = 4; lamp.outer = cos(45 * .pi / 180)
        let cone = SceneEngineGlow.place(lamp, isCone: true)
        assert(seen(cone, .zero), 10, 0, 0)
        assert(seen(cone, SIMD3(0, 0, 1)), 10, 4, 0)
        XCTAssertEqual(simd_distance(seen(cone, SIMD3(1, 0, 1)), SIMD3(10, 4, 0)), 4, accuracy: 1e-9)
        XCTAssertGreaterThan(simd_determinant(cone), 0)
        func surrounds(_ eye: SIMD3<Double>, _ isCone: Bool) -> Bool { SceneEngineGlow.surrounds(eye, lamp, isCone: isCone, near: 0.01) }
        XCTAssertTrue(surrounds(SIMD3(10, 2, 0), true)); XCTAssertFalse(surrounds(SIMD3(10, -2, 0), true)); XCTAssertFalse(surrounds(SIMD3(13, 1, 0), true))
        XCTAssertTrue(surrounds(SIMD3(10, -2, 0), false)); XCTAssertFalse(surrounds(SIMD3(10, -5, 0), false))
    }

    func testOnlyLampsThatAskForItGlowAndThrowShadows() throws {
        func light(_ more: [String: Any]) throws -> SceneEngineLighting.Light {
            try XCTUnwrap(SceneEngineLighting.Light(["light": "lpoint"].merging(more) { $1 }, user: ["on": true]))
        }
        XCTAssertNil(try light([:]).glow); XCTAssertFalse(try light([:]).castsShadow)
        let bright = try light(["castvolumetrics": ["user": "on", "value": false], "castshadow": true, "density": 3])
        XCTAssertEqual(bright.glow?.density.base, [3]); XCTAssertTrue(bright.castsShadow)
        XCTAssertFalse(try light(["light": "ltube", "castshadow": true, "castvolumetrics": true]).castsShadow)
        var lighting = SceneEngineLighting()
        XCTAssertNil(lighting.combos["LIGHTS_SHADOW_MAPPING"])
        lighting.hasShadows = true; lighting.counts = [.point: 1, .directional: 1]
        lighting.update([.init(kind: .point)])
        XCTAssertEqual(lighting.combos["LIGHTS_SHADOW_MAPPING"], 1)
        XCTAssertEqual(lighting.uniform("scene_LPoint_Tile"), [0, 0, 0, 0], "A lamp without a part of the picture lights everything")
        XCTAssertEqual(lighting.uniform("scene_LDirectional_Matrix")?.count, 48)
    }
}
