import XCTest
import simd
@testable import WorkshopWallpaperCore

final class SceneModelLimbsTests: XCTestCase {
    /// Three joints in a row, ten apart, and where the last one should be.
    private func places(_ goal: SIMD3<Double>, elbow: Double = 0, pole: SIMD3<Double>? = nil, isRope: Bool = false, reach: SceneModel.Reach = .init(), pictures: Int = 1) -> [SIMD3<Double>] {
        func pose(_ place: SIMD3<Double>) -> SceneModel.Pose { SceneModel.Pose(translation: place) }
        let step = pose(SIMD3(10, 0, 0)), first = pose(SIMD3((100 - elbow * elbow).squareRoot(), elbow, 0))
        let joints = [SceneModel.Joint(name: "root", parent: -1, bind: pose(.zero), rest: pose(.zero)), SceneModel.Joint(name: "shoulder", parent: 0, bind: pose(.zero), rest: pose(.zero)),
                      SceneModel.Joint(name: "elbow", parent: 1, bind: first, rest: first, isHelper: true), SceneModel.Joint(name: "hand", parent: 2, bind: step, rest: step, isHelper: true, reach: reach)]
        let branch = SceneModel.Chain.Branch(end: 3, flags: isRope ? 4 : 1, longest: 20, shortest: 0, joints: [1, 2, 3])
        var goals = [SceneModel.Goal(joint: 3, rest: pose(goal))]
        if let pole { goals.append(SceneModel.Goal(joint: 3, isPole: true, rest: pose(pole))) }
        let limbs = SceneModel.Limbs(goals: goals, chains: [.init(first: 1, segments: [.init(start: 1, branches: [branch])])],
                                     lengths: [0, 0, 10, 10], ways: [[:], [2: SIMD3(1, 0, 0)], [3: SIMD3(1, 0, 0)], [:]])
        let model = SceneModel(joints: joints, animations: [.init(id: 1, name: "stand", mode: .loop, framesPerSecond: 30, length: 1, tracks: [])], limbs: limbs)
        var stance = SceneModel.Stance(model), output: [double4x4] = []
        for _ in 0..<pictures { output = model.stand([.init(animation: 1, time: 0)], &stance, 1.0 / 60) }
        return output.map { SIMD3($0[3].x, $0[3].y, $0[3].z) }
    }

    func testAHandGetsWhereItShouldBeWithoutGrowing() {
        // A little bent, as an arm is drawn; one that is quite straight has no side to bend to.
        let places = places(SIMD3(12, 0, 0), elbow: 1, pole: SIMD3(6, 50, 0))
        XCTAssertEqual(simd_distance(places[3], SIMD3(12, 0, 0)), 0, accuracy: 0.4)
        XCTAssertEqual(simd_distance(places[1], places[2]), 10, accuracy: 1e-6); XCTAssertEqual(simd_distance(places[2], places[3]), 10, accuracy: 1e-6)
        XCTAssertGreaterThan(places[2].y, 5, "The elbow is on the side of its pole")
        XCTAssertLessThan(self.places(SIMD3(12, 0, 0), elbow: 1, pole: SIMD3(6, -50, 0))[2].y, -5)
    }

    func testAnArmPointsAtWhatIsTooFarAway() {
        let places = places(SIMD3(0, 300, 0))
        XCTAssertEqual(simd_distance(places[2], SIMD3(0, 10, 0)), 0, accuracy: 0.01); XCTAssertEqual(simd_distance(places[3], SIMD3(0, 20, 0)), 0, accuracy: 0.01)
    }

    func testALooseRopeFallsAndKeepsItsLength() {
        let places = places(SIMD3(20, 0, 0), isRope: true, reach: .init(["ikfe": true, "ge": true, "gd": "0 -1 0", "tf": 40]), pictures: 300)
        XCTAssertLessThan(places[3].y, -15)
        XCTAssertEqual(simd_distance(places[1], places[2]), 10, accuracy: 1); XCTAssertEqual(simd_distance(places[2], places[3]), 10, accuracy: 1)
    }
}
