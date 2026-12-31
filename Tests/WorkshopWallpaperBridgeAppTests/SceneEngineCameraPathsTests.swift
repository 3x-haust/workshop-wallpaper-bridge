import simd
import XCTest
@testable import WorkshopWallpaperBridgeApp

final class SceneEngineCameraPathsTests: XCTestCase {
    private func curve(_ from: Double, _ to: Double, frames: Int = 30) -> [[String: Any]] { [["frame": 0, "value": from], ["frame": frames, "value": to]] }
    private func path(_ name: String, _ options: [String: Any] = [:], _ more: [String: Any] = [:]) -> [String: Any] {
        ["name": name, "id": name, "options": ["length": 30, "fps": 30, "mode": "single"].merging(options) { $1 }, "eye": ["c0": curve(0, 10)]].merging(more) { $1 }
    }
    private func paths(_ list: [[String: Any]], _ layer: [String: Any] = ["queuemode": "sequential"], clocks: [Int: [String: Any]] = [:]) -> SceneEngineCameraPaths? {
        SceneEngineCameraPaths(["paths": list], of: layer, clocks: clocks)
    }

    func testACurveThatIsMissingLeavesTheNumberToTheLayer() throws {
        let paths = try XCTUnwrap(paths([path("a", [:], ["eye": ["c0": curve(0, 10), "c2": curve(4, 4)], "fov": curve(40, 60)])]))
        var place = double4x4(diagonal: SIMD4(2, 2, 2, 1)); place.columns.3 = SIMD4(1, 7, 3, 1)
        let (pose, fieldOfView) = paths.pose(path: 0, at: 0.5, from: place)
        XCTAssertEqual(pose.eye, SIMD3(5, 7, 4)); XCTAssertEqual(pose.center, SIMD3(1, 7, -2)); XCTAssertEqual(pose.up, SIMD3(0, 1, 0))
        XCTAssertEqual(fieldOfView, 50, accuracy: 1e-9); XCTAssertEqual(pose.zoom, 1)
        XCTAssertNil(self.paths([]))
    }

    func testPathsFollowOneAnotherAndALoopNeverEnds() throws {
        let one = try XCTUnwrap(paths([path("a"), path("b")]))
        var flown: [Int] = []
        for _ in 0..<5 { flown.append(try XCTUnwrap(one.step(0.6, at: 0, isActive: true).flown).path) }
        XCTAssertEqual(flown, [0, 0, 1, 1, 0])
        let loop = try XCTUnwrap(paths([path("a", ["mode": "loop"]), path("b")]))
        for _ in 0..<9 { XCTAssertEqual(loop.step(0.5, at: 0, isActive: true).flown?.path, 0) }
        XCTAssertEqual(try XCTUnwrap(loop.step(0.75, at: 0, isActive: true).flown).time, 0.25, accuracy: 1e-9)
        let mirror = try XCTUnwrap(paths([path("a", ["mode": "mirror"])]))
        XCTAssertEqual(try XCTUnwrap(mirror.step(1.25, at: 0, isActive: true).flown).time, 0.75, accuracy: 1e-9)
    }

    func testARoundWithoutRepeatStaysAtItsEnd() throws {
        let paths = try XCTUnwrap(paths([path("a"), path("b")], ["repeatsequence": false, "disableaftercompletion": true]))
        var seen: Set<Int> = [], wentAway = 0, last = 0.0
        for _ in 0..<8 { let step = paths.step(0.6, at: 0, isActive: true); seen.insert(step.flown?.path ?? -1); wentAway += step.isGone ? 1 : 0; last = step.flown?.time ?? -1 }
        XCTAssertEqual(seen, [0, 1]); XCTAssertEqual(wentAway, 1); XCTAssertEqual(last, 1)
    }

    func testAnyOrderNeverShowsTheSamePathTwiceInARow() throws {
        let paths = try XCTUnwrap(paths([path("a"), path("b"), path("c")], [:]))
        var before = -1
        for _ in 0..<60 { let now = try XCTUnwrap(paths.step(1, at: 0, isActive: true).flown).path; XCTAssertNotEqual(now, before); before = now }
    }

    func testACameraThatIsNotLookedThroughCanWait() throws {
        let paths = try XCTUnwrap(paths([path("a")], ["backgroundplay": false]))
        XCTAssertNil(paths.step(0.5, at: 0, isActive: false).flown)
        XCTAssertEqual(paths.step(0.25, at: 0, isActive: true).flown?.time, 0.25); XCTAssertEqual(paths.step(0.5, at: 0, isActive: false).flown?.time, 0.25)
    }

    func testAPathCanRunOnAClockOfTheScene() throws {
        let clocks = SceneEngineTimeline.shared([["id": 4, "options": ["length": 60, "fps": 30, "mode": "loop"]]]), paths = try XCTUnwrap(paths([path("a", [:], ["scope": "global", "globalanimation": 4])], clocks: clocks))
        XCTAssertEqual(try XCTUnwrap(paths.step(0.1, at: 2.5, isActive: true).flown).time, 0.5, accuracy: 1e-9)
        XCTAssertNil(self.paths([path("a", [:], ["scope": "global", "globalanimation": 5])], clocks: clocks))
        let other = SceneEngineTimeline.linked(["alpha": ["value": 1, "animation": ["globalanimation": 4, "options": ["length": 30, "fps": 30], "c0": curve(0, 1)]]], shared: clocks)
        XCTAssertEqual(((other["alpha"] as? [String: Any])?["animation"] as? [String: Any]).flatMap { ($0["options"] as? [String: Any])?["length"] as? Int }, 30)
    }

    func testTheCameraOfASceneEasesBetweenTwoPlaces() throws {
        let file: [String: Any] = ["paths": [["duration": 2, "transforms": [["eye": "0 0 0", "up": "0 1 0"], ["eye": "4 0 0", "up": "0 1 0", "zoom": 3]]], ["duration": 1, "transforms": [["eye": "9 0 0"]]]]]
        var flights = try XCTUnwrap(SceneEngineCameraFlights(files: [file]))
        XCTAssertEqual(flights.step(0.5).eye.x, 0); XCTAssertEqual(flights.brightness, 1)
        let way = 0.5 * 0.25 + 1.5 * 0.0625 - 0.015625, pose = flights.step(1.3)
        XCTAssertEqual(pose.eye.x, 4 * way, accuracy: 1e-9); XCTAssertEqual(pose.zoom, 1 + 2 * way, accuracy: 1e-9)
        XCTAssertEqual(flights.brightness, 0.4, accuracy: 1e-9)
        _ = flights.step(0.3)
        XCTAssertEqual(flights.step(0).eye.x, 9); XCTAssertEqual(flights.brightness, 0)
        XCTAssertNil(SceneEngineCameraFlights(files: [["paths": [["disabled": true, "transforms": [["eye": "1 0 0"]]]]]]))
    }

    func testATurnedLayerLooksTheSameWay() {
        let pose = SceneEnginePose(eye: SIMD3(1, 2, 3), center: SIMD3(-2, 1, -4), up: SIMD3(0.2, 1, 0)), angles = pose.angles
        func turn(_ angle: Double, _ axis: SIMD3<Double>) -> simd_quatd { simd_quatd(angle: angle, axis: axis) }
        let whole = turn(angles.z, SIMD3(0, 0, 1)) * turn(angles.y, SIMD3(0, 1, 0)) * turn(angles.x, SIMD3(1, 0, 0)), view = SceneEngineView.camera(eye: pose.eye, center: pose.center, up: pose.up, fieldOfView: 50, aspect: 1, near: 1, far: 2)
        XCTAssertLessThan(length(whole.act(SIMD3(0, 0, 1)) - view.forward), 1e-9); XCTAssertLessThan(length(whole.act(SIMD3(1, 0, 0)) - view.right), 1e-9)
    }

    func testTheCameraOfAFlatSceneMovesAndTurnsAboutItsCorner() {
        let flat = SceneEngineView.flat(CGRect(x: 0, y: 0, width: 200, height: 100), about: SIMD2(100, 50), zoom: 2)
        func show(_ pose: SceneEnginePose, _ point: SIMD3<Double>) -> SIMD2<Double> { let clip = flat.moved(pose).matrix * SIMD4(point, 1); return SIMD2(clip.x, clip.y) }
        let still = SceneEnginePose(eye: SIMD3(10, 0, 1), center: SIMD3(10, 0, 0), up: SIMD3(0, 1, 0)), turned = SceneEnginePose(eye: SIMD3(0, 0, 1), center: .zero, up: SIMD3(-1, 0, 0))
        XCTAssertEqual(show(still, SIMD3(110, 50, 0)), SIMD2(0, 0)); XCTAssertEqual(show(still, SIMD3(160, 50, 0)), SIMD2(1, 0))
        XCTAssertLessThan(length(show(turned, SIMD3(-50, 100, 0))), 1e-9)
    }
}
