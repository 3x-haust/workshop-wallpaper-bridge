import XCTest
@testable import WorkshopWallpaperBridgeApp

final class LibraryFilterTests: XCTestCase {
    private let wallpaper = LibraryFilter(tags: ["Scene", "Everyone", "Anime", "1920 x 1080", "Approved"])

    func testEveryGroupNeedsOneShownTagAndMarksNeedAllOfTheirs() {
        var filters = WorkshopSearchFilters.everything
        XCTAssertTrue(wallpaper.passes(filters))
        filters.setShown(false, tag: "Scene", in: .type)
        XCTAssertFalse(wallpaper.passes(filters))

        filters = .everything
        filters.setAllShown(false, in: .genre)
        XCTAssertFalse(wallpaper.passes(filters))
        filters.setShown(true, tag: "Anime", in: .genre)
        XCTAssertTrue(wallpaper.passes(filters))

        filters.setSelection(.include, for: "Approved")
        XCTAssertTrue(wallpaper.passes(filters))
        filters.setSelection(.include, for: "Audio responsive")
        XCTAssertFalse(wallpaper.passes(filters))
    }

    func testPicturesGetTheResolutionTagTheirAuthorsWouldChoose() {
        let known = Set(WorkshopSearchFilters.Category.resolution.tags)
        for (size, tag) in [(CGSize(width: 1920, height: 1080), "1920 x 1080"), (CGSize(width: 640, height: 360), "Standard Definition"),
                            (CGSize(width: 360, height: 640), "Portrait Standard Definition"), (CGSize(width: 1234, height: 987), "Other resolution")] {
            XCTAssertEqual(LibraryFilter.resolution(size), tag)
            XCTAssertTrue(known.contains(tag), tag)
        }
        XCTAssertEqual(LibraryFilter.resolution(nil), "Other resolution")
    }

    func testRecommendedResolutionsFollowTheConnectedDisplays() {
        let one = WorkshopSearchFilters.resolutions(for: [CGSize(width: 1920, height: 1080)])
        XCTAssertTrue(one.isSuperset(of: ["1920 x 1080", "Dynamic resolution"]))
        let tall = WorkshopSearchFilters.resolutions(for: [CGSize(width: 1080, height: 1920)])
        XCTAssertFalse(tall.contains("1920 x 1080"))
        XCTAssertGreaterThan(WorkshopSearchFilters.resolutions(for: Array(repeating: CGSize(width: 1920, height: 1080), count: 2)).count, one.count)
    }
}
