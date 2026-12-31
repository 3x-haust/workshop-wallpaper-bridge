import simd
@testable import WorkshopWallpaperBridgeApp
@testable import WorkshopWallpaperCore
import XCTest

final class SceneEnginePathsTests: SceneEngineTestCase {
    private typealias Knot = ScenePath.Knot
    private func line(_ ends: SIMD3<Double>..., isClosed: Bool = false) -> ScenePath { ScenePath(ends.map { Knot(id: 0, bend: .corner, position: $0) }, isClosed: isClosed) }
    private func bend(_ values: [String: Any]) -> SceneEngineBend { SceneEngineBend { values[$0] } }
    private var straight: ScenePath { line(.zero, SIMD3(100, 0, 0)) }

    // MARK: Ribbons

    func testARibbonLiesAlongThePath() {
        let corners = bend(["pathdeformprogress": 0]).ribbon(straight, SIMD2(40, 10))
        XCTAssertEqual(corners.map(\.position.x), [0, 0, 40, 40])
        XCTAssertEqual(corners.map(\.position.y), [5, -5, 5, -5])
        XCTAssertEqual(corners.map(\.u), [0, 0, 1, 1])
        XCTAssertEqual(bend(["pathdeformprogress": 1]).ribbon(straight, SIMD2(40, 10)).map(\.position.x), [60, 60, 100, 100])
        XCTAssertEqual(bend(["pathdeformmode": 1, "pathdeformprogress": 0.5, "pathdeformwidth": 30]).ribbon(straight, SIMD2(40, 10)).map(\.position), [SIMD3(0, 15, 0), SIMD3(0, -15, 0), SIMD3(50, 15, 0), SIMD3(50, -15, 0)])
        XCTAssertTrue(bend([:]).ribbon(straight, .zero).isEmpty)
    }

    func testARibbonOnAClosedPathCrossesItsStart() {
        let round = line(SIMD3(0, 0, 0), SIMD3(100, 0, 0), SIMD3(100, 100, 0), SIMD3(0, 100, 0), isClosed: true)
        let corners = bend(["pathdeformprogress": 0.05]).ribbon(round, SIMD2(60, 10))
        XCTAssertEqual(corners.first?.u, 0); XCTAssertEqual(corners.last?.u, 1)
        XCTAssertEqual(corners.first.map { ($0.position.y).rounded() }, 40)
        XCTAssertEqual(corners.last.map { ($0.position.x).rounded() }, 20)
        XCTAssertTrue(zip(corners, corners.dropFirst()).allSatisfy { $0.u <= $1.u })
    }

    func testAPictureCanAppearAlongThePath() {
        XCTAssertEqual(bend([:]).reveal(100), SIMD2(-1, 0))
        XCTAssertEqual(bend(["pathdeformmode": 2, "pathdeformprogress": 0.5]).reveal(100), SIMD2(50, 0))
        XCTAssertEqual(bend(["pathdeformmode": 2, "pathdeformprogress": 1, "pathdeformfeather": 20]).reveal(100), SIMD2(100, 0))
        XCTAssertEqual(bend(["pathdeformmode": 2, "pathdeformprogress": 0, "pathdeformfeather": 20]).reveal(100), SIMD2(0, 20))
    }

    // MARK: Layers

    private func path(_ id: Int, _ places: [String], _ more: [String: Any] = [:]) -> [String: Any] {
        let points = places.enumerated().map { ["id": $0.offset, "mode": 3, "position": $0.element, "incoming": "0 0 0", "outgoing": "0 0 0"] as [String: Any] }
        return ["id": id, "name": "path", "origin": "100 50 0", "path": ["closed": false, "points": points]].merging(more) { $1 }
    }
    private func red(_ id: Int, _ size: String, _ more: [String: Any]) -> [String: Any] {
        ["id": id, "image": "models/util/solidlayer.json", "size": size, "color": "1 0 0", "origin": "0 0 0"].merging(more) { $1 }
    }

    func testALayerStandsOnAPathAndTurnsWithIt() throws {
        func colors(_ more: [String: Any], _ places: [String] = ["-60 0 0", "60 0 0"]) throws -> (Int, Int) -> [Int] {
            try draw(engine([path(1, places), red(2, "20 6", ["pathfollow": true, "pathsource": 1].merging(more) { $1 })]))
        }
        let end = try colors(["pathprogress": 1])
        XCTAssertEqual(end(160, 50), [255, 0, 0]); XCTAssertEqual(end(100, 50), [51, 51, 51])
        let middle = try colors(["pathprogress": 0.5])
        XCTAssertEqual(middle(100, 50), [255, 0, 0]); XCTAssertEqual(middle(160, 50), [51, 51, 51])
        let up = try colors(["pathprogress": 0.5, "pathalign": true], ["0 -40 0", "0 40 0"])
        XCTAssertEqual(up(100, 42), [255, 0, 0]); XCTAssertEqual(up(108, 50), [51, 51, 51])
    }

    func testAPictureIsBentAlongAPath() throws {
        let shaders = root.appending(path: "assets/shaders")
        for kind in ["vert", "frag"] { try FileManager.default.copyItem(at: shaders.appending(path: "genericimage2.\(kind)"), to: shaders.appending(path: "genericimage4.\(kind)")) }
        let colors = try draw(engine([path(1, ["-60 -20 0", "0 -20 0", "0 40 0"]), red(2, "200 10", ["pathdeform": true, "pathdeformsource": 1, "pathdeformmode": 1])]))
        XCTAssertEqual(colors(70, 70), [255, 0, 0]); XCTAssertEqual(colors(100, 30), [255, 0, 0])
        XCTAssertEqual(colors(130, 70), [51, 51, 51]); XCTAssertEqual(colors(70, 30), [51, 51, 51])
    }

    // MARK: Things particles meet

    func testRaysMeetTheFirstTriangle() throws {
        // Enough of them to be sorted into boxes.
        let ground = SceneEngineGround((0..<40).map { let z = -Double($0); return (SIMD3(-10, -10, z), SIMD3(10, -10, z), SIMD3(0, 10, z)) })
        let hit = try XCTUnwrap(ground.hit(SIMD3(0, 0, 10), SIMD3(0, 0, -100)))
        XCTAssertEqual(hit.part, 0.1, accuracy: 1e-9)
        XCTAssertGreaterThan(hit.normal.z, 0)
        XCTAssertNil(ground.hit(SIMD3(0, 0, 10), SIMD3(0, 0, -5)))
        XCTAssertNil(ground.hit(SIMD3(50, 0, 10), SIMD3(0, 0, -100)))
        XCTAssertNil(SceneEngineGround([]).hit(.zero, SIMD3(0, 0, 1)))
    }

    func testAJointIsMetAsARoundedStick() throws {
        let stick = try XCTUnwrap(SceneEngineStick(half: SIMD3(10, 3, 1), matrix_identity_double4x4))
        XCTAssertEqual(stick.length, 14); XCTAssertEqual(stick.radius, 3); XCTAssertEqual(stick.start, SIMD3(-7, 0, 0)); XCTAssertEqual(stick.axis, SIMD3(1, 0, 0))
        let large = stick.moved(simd_double4x4(diagonal: SIMD4(2, 2, 2, 1)))
        XCTAssertEqual(large.length, 28); XCTAssertEqual(large.radius, 6)
        XCTAssertNil(SceneEngineStick(half: .zero, matrix_identity_double4x4))
    }

    func testOnlyWhatCanBeSeenOfAPictureGivesPlaces() {
        let spots = SceneEngineCutout.spots([255, 0, 0, 255, 0, 255, 0, 0, 0, 0, 255, 126, 255, 255, 255, 127], 2, 2, of: SIMD2(20, 20))
        XCTAssertEqual(spots.map(\.place), [SIMD2(-5, 5), SIMD2(5, -5)])
        XCTAssertEqual(spots.map(\.color), [SIMD3(1, 0, 0), SIMD3(1, 1, 1)])
    }

    // MARK: Shortcuts

    @MainActor func testAWallpaperNeverSaysItselfWhatAClickOpens() throws {
        let project = root.appending(path: "project")
        try json(["general": ["properties": ["go": ["type": "usershortcut", "value": "https://example.com", "text": "Go"], "name": ["type": "textinput", "value": "x"]]]], "project/project.json")
        let row = try XCTUnwrap(WallpaperPropertyDefinition.load(projectDirectory: project).first { $0.id == "go" })
        XCTAssertEqual(row.control, .shortcut); XCTAssertNil(row.defaultValue)
        XCTAssertNil(SceneScriptSession.shortcut("go", at: project))
        XCTAssertEqual((SceneScriptSession.projectProperties(at: project)["go"] as? [String: Any])?["isbound"] as? Bool, false)
        WallpaperPropertyOverrides.shared.set(["go": .string("example.org"), "name": .string("example.org")], projectDirectory: project.path)
        defer { WallpaperPropertyOverrides.shared.set([:], projectDirectory: project.path) }
        XCTAssertEqual(SceneScriptSession.shortcut("go", at: project)?.url.host(), "example.org")
        XCTAssertNil(SceneScriptSession.shortcut("name", at: project))
    }
}
