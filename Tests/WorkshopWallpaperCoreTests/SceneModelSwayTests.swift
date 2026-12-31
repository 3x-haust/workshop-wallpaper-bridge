import XCTest
import simd
@testable import WorkshopWallpaperCore

final class SceneModelSwayTests: XCTestCase {
    private func model(_ settings: [String: Any], isOlder: Bool = false) -> SceneModel {
        func pose(_ x: Double) -> SceneModel.Pose { SceneModel.Pose(translation: SIMD3(x, 0, 0)) }
        var sway = SceneJointSway(settings)
        if isOlder { sway?.adaptFromOlderFile() }
        return SceneModel(joints: [SceneModel.Joint(name: "body", parent: -1, bind: pose(0), rest: pose(0)),
                                   SceneModel.Joint(name: "tail", parent: 0, bind: pose(10), rest: pose(10), sway: sway)])
    }

    /// Where the tail is beside the body, and how far it has turned, after each picture.
    private func play(_ settings: [String: Any], isOlder: Bool = false, pictures: Int = 200, _ change: (Int, inout SceneModel.Stance) -> SIMD3<Double> = { _, _ in .zero }) -> [(place: SIMD3<Double>, turn: Double)] {
        let model = model(settings, isOlder: isOlder)
        var stance = SceneModel.Stance(model)
        return (0..<pictures).map { index in
            var place = matrix_identity_double4x4
            place.columns.3 = SIMD4(change(index, &stance), 1)
            let output = model.stand([], &stance, in: place, 1.0 / 60)
            return (SIMD3(output[1][3].x, output[1][3].y, output[1][3].z), atan2(output[1][0].y, output[1][0].x) * 180 / .pi)
        }
    }

    func testOnlyJointsThatAreSwitchedOnSwing() {
        XCTAssertNil(SceneJointSway(["tm": 100.0, "tp": "100 0 0"]))
        XCTAssertNil(SceneJointSway(["r": true]))
        XCTAssertNil(SceneJointSway(["se": true]))
        XCTAssertNotNil(SceneJointSway(["se": true, "t": true]))
        XCTAssertEqual(SceneJointSway(["re": true, "r": true, "rax": false, "ray": false, "raz": true])?.heldTurns, .init(true, true, false))
    }

    func testAJointStaysBehindAndComesBack() {
        let path = play(["se": true, "t": true, "ts": 60, "tf": 4]) { index, _ in SIMD3(index < 5 ? 0 : 50, 0, 0) }
        XCTAssertEqual(path[4].place.x, 10, accuracy: 0.001)
        XCTAssertEqual(path[5].place.x, -40, accuracy: 1, "It is still where it was")
        XCTAssertEqual(path[199].place.x, 10, accuracy: 0.2)
    }

    func testItNeverGoesFurtherThanItMay() {
        let path = play(["se": true, "t": true, "ts": 60, "tm": 20]) { index, _ in SIMD3(index < 5 ? 0 : 50, 0, 0) }
        XCTAssertEqual(path.map { abs($0.place.x - 10) }.max() ?? 0, 20, accuracy: 0.001)
        let hinge = play(["se": true, "r": true, "rs": 200, "tp": "60 0 0", "rax": false, "ray": false, "raz": true, "la": true, "lamin": "0 0 -0.1", "lamax": "0 0 0.2"]) { index, swing in
            if index == 5 { swing.push(1, move: .zero, turn: SIMD3(0, 0, 10)) }
            return .zero
        }
        XCTAssertEqual(hinge.map(\.turn).max() ?? 0, 0.2 * 180 / .pi, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(hinge.map(\.turn).min() ?? -90, -0.1 * 180 / .pi - 0.001)
    }

    func testAPushTurnsItAndOlderFilesAreLessStiff() {
        func turns(_ isOlder: Bool) -> [Double] {
            play(["se": true, "r": true, "rs": 400, "rf": 3, "tp": "60 0 0"], isOlder: isOlder) { index, swing in
                if index == 1 { swing.push(1, move: .zero, turn: SIMD3(0, 0, 4)) }
                return .zero
            }.map(\.turn)
        }
        let new = turns(false), old = turns(true)
        XCTAssertEqual(new[0], 0); XCTAssertEqual(new[1], 4, accuracy: 0.001); XCTAssertEqual(old[1], 4, accuracy: 0.001)
        XCTAssertGreaterThan(old.max() ?? 0, (new.max() ?? 0) * 1.05)
        XCTAssertEqual(new[199], 0, accuracy: 0.2)
    }

    func testSomethingLooseHangsDown() {
        let path = play(["re": true, "r": true, "rf": 8, "tp": "60 0 0", "ge": true, "gd": "0 -1 0", "m": 1000], pictures: 900)
        XCTAssertEqual(path[899].turn, -90, accuracy: 3)
    }
}
