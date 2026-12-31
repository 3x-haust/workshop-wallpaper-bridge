import XCTest
@testable import WorkshopWallpaperBridgeApp

final class DisplayArrangementTests: XCTestCase {
    private func display(_ id: String, x: CGFloat = 0) -> WallpaperDisplay {
        WallpaperDisplay(id: id, name: id, frame: CGRect(x: x, y: 0, width: 200, height: 100), scale: 1, isPrimary: x == 0)
    }

    func testSplitsAndGroupsApplyOnlyWhileEveryDisplayHasItsOwnWallpaper() {
        let parts = DisplayArrangement.parts(of: "A")
        var arrangement = DisplayArrangement(splits: ["A": .init(isVertical: true, position: 0.25)])
        XCTAssertEqual(arrangement.applied(to: [display("A")]).map(\.frame.width), [50, 150])

        arrangement.groups = [.init(ids: parts, isStretched: false)]
        let group = arrangement.applied(to: [display("A")])
        XCTAssertEqual(group.map(\.parts.count), [2])
        XCTAssertEqual(group.map(\.isStretched), [false])

        for layout in [DisplayArrangement.Layout.stretch, .clone] {
            arrangement.layout = layout
            XCTAssertEqual(arrangement.applied(to: [display("A")]), [display("A")])
            let joined = arrangement.applied(to: [display("A"), display("B", x: 200)])
            XCTAssertEqual(joined.map(\.isStretched), [layout == .stretch])
            XCTAssertEqual(joined.first?.parts.map(\.width), [200, 200])
        }
    }

    func testOnlyPartsBelongToALargerDisplay() {
        XCTAssertEqual(DisplayArrangement.whole(of: "A/2"), "A")
        XCTAssertEqual(DisplayArrangement.whole(of: "A/2/1"), "A/2")
        XCTAssertNil(DisplayArrangement.whole(of: "A"))
        XCTAssertNil(DisplayArrangement.whole(of: DisplayArrangement.Group(ids: ["A/1", "A/2"], isStretched: true).id))
    }
}
