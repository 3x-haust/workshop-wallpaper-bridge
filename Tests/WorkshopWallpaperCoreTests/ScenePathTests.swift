import simd
import XCTest
@testable import WorkshopWallpaperCore

final class ScenePathTests: XCTestCase {
    private typealias Knot = ScenePath.Knot
    private func corner(_ x: Double, _ y: Double) -> Knot { Knot(id: 0, bend: .corner, position: SIMD3(x, y, 0)) }
    private var square: ScenePath { ScenePath([corner(0, 0), corner(100, 0), corner(100, 100), corner(0, 100)], isClosed: true) }

    func testCornersAreJoinedByStraightLines() {
        let path = ScenePath([corner(0, 0), corner(100, 0), corner(100, 50)])
        XCTAssertEqual(path.length, 150, accuracy: 1e-6)
        XCTAssertEqual(path.at(0.5).position.x, 75, accuracy: 1e-6)
        XCTAssertEqual(path.at(0.5).way, SIMD3(1, 0, 0))
        XCTAssertEqual(path.at(1).position, SIMD3(100, 50, 0))
        // An open path ends; it does not start again.
        XCTAssertEqual(path.at(4).position, SIMD3(100, 50, 0))
        XCTAssertEqual(path.at(-1).position, .zero)
    }

    func testAClosedPathGoesRound() {
        XCTAssertEqual(square.length, 400, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(square.at(1.125).position, SIMD3(50, 0, 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(square.at(-0.125).position, SIMD3(0, 50, 0)), 0, accuracy: 1e-6)
    }

    func testAutomaticKnotsBendWithoutAKink() {
        let path = ScenePath([SIMD3(0, 0, 0), SIMD3(100, 100, 0), SIMD3(200, 0, 0)].map { Knot(id: 0, position: $0) })
        XCTAssertGreaterThan(path.length, 200 * 2.squareRoot())
        let middle = path.at(0.5)
        XCTAssertEqual(simd_distance(middle.position, SIMD3(100, 100, 0)), 0, accuracy: 0.5)
        XCTAssertEqual(middle.way.x, 1, accuracy: 0.01)
    }

    func testTheNearestPlaceCanBeLimited() {
        let places = square.placed(matrix_identity_double4x4)
        XCTAssertEqual(square.nearest(SIMD3(50, -30, 0), in: places), 0.125, accuracy: 1e-6)
        XCTAssertEqual(square.nearest(SIMD3(50, -30, 0), in: places, from: 0.25, to: 0.5), 0.25, accuracy: 1e-6)
    }

    func testARangeCanHangOverTheEnds() {
        let path = ScenePath([corner(0, 0), corner(100, 0)])
        XCTAssertTrue(path.range(0, 20) == (0, 20) && path.range(1, 20) == (80, 100))
        XCTAssertTrue(path.range(0, 20, alignsStart: false) == (-20, 0) && path.range(1, 20, alignsEnd: false) == (100, 120))
        XCTAssertTrue(square.range(0.5, 40) == (160, 200))
    }

    func testBrokenFilesAreRead() {
        let read: (Any?) -> SIMD3<Double>? = { $0 as? SIMD3<Double> }
        XCTAssertEqual(ScenePath.knots([:], vector: read).map(\.position.x), [0, 200])
        let knots = ScenePath.knots(["points": [["id": 3, "position": SIMD3(1.0, 0, 0)], ["id": 3, "position": SIMD3(2.0, 0, 0)],
                                                ["position": SIMD3(Double.nan, 0, 0)], ["mode": 99, "position": SIMD3(3.0, 0, 0)]]], vector: read)
        XCTAssertEqual(knots.map(\.position.x), [1, 2, 3])
        XCTAssertEqual(Set(knots.map(\.id)).count, 3)
        XCTAssertEqual(ScenePath([]).at(0.5).position, .zero)
        // One knot is not a path yet.
        XCTAssertEqual(ScenePath([corner(5, 5)]).length, 0)
    }

    func testShortcutsAreFilesFoldersOrWebsites() throws {
        XCTAssertEqual(WallpaperShortcut("example.com")?.url.absoluteString, "https://example.com")
        XCTAssertEqual(WallpaperShortcut("http://example.com/a")?.kind, .website)
        XCTAssertEqual(WallpaperShortcut(NSTemporaryDirectory())?.kind, .directory)
        for text in ["", "words", "/no/such/file", "file:///etc/hosts", "javascript://example.com", "steam://run/1", "x-apple.systempreferences:a.b"] {
            XCTAssertNil(WallpaperShortcut(text), text)
        }
        XCTAssertEqual(WallpaperShortcut.note("")["isbound"] as? Bool, false)
        // A script learns the name of a file, not where it is.
        let file = FileManager.default.temporaryDirectory.appending(path: "shortcut-\(UUID().uuidString).txt")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(WallpaperShortcut.note(file.path)["file"] as? String, file.lastPathComponent)
        XCTAssertEqual(WallpaperShortcut.note(file.path)["commandtype"] as? String, "file")
    }
}
