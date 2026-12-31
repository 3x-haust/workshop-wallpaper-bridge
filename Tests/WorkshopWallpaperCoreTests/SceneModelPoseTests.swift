import XCTest
import simd
@testable import WorkshopWallpaperCore

final class SceneModelPoseTests: XCTestCase {
    /// Parts of a character can lie apart where they were drawn; the resting place puts them together.
    func testAnimationsStartFromTheRestingPlace() throws {
        func pose(_ x: Double) -> SceneModel.Pose { SceneModel.Pose(angles: .zero, translation: SIMD3(x, 0, 0), scale: SIMD3(1, 1, 1)) }
        let joint = SceneModel.Joint(name: "tail", parent: -1, bind: pose(100), rest: pose(10))
        let animation = SceneModel.Animation(id: 1, name: "", mode: .loop, framesPerSecond: 1, length: 2, tracks: [[pose(10), pose(14), pose(10)]])
        let model = SceneModel(meshes: [], joints: [joint], animations: [animation], attachments: [])
        func place(_ playing: [SceneModel.Playing]) -> Double { model.placements(playing)[0].columns.3.x }
        XCTAssertEqual(place([]), 10, accuracy: 0.001)
        XCTAssertEqual(place([.init(animation: 1, time: 0, blend: 3, isAdditive: true)]), 10, accuracy: 0.001, "Standing still adds nothing however strong it is")
        XCTAssertEqual(place([.init(animation: 1, time: 1, blend: 0.5, isAdditive: true)]), 12, accuracy: 0.001)
        XCTAssertEqual(place([.init(animation: 1, time: 1)]), 14, accuracy: 0.001)
        XCTAssertEqual(model.skin(model.placements([]))[0].columns.3.x, -90, accuracy: 0.001)
    }
}
