import AppKit
import XCTest
@testable import WorkshopWallpaperBridgeApp

final class WallpaperWindowLevelTests: XCTestCase {
    func testWallpaperWindowLevelSitsAboveSystemWallpaperAndBelowDesktopIcons() {
        // Given
        let level = WallpaperWindowLevel.desktopWallpaper.rawValue
        let systemWallpaperLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let desktopIconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))

        // Then
        XCTAssertGreaterThan(level, systemWallpaperLevel)
        XCTAssertLessThan(level, desktopIconLevel)
    }

    func testCoveringDesktopItemsSitsAboveIconsAndWidgetsAndBelowAppWindows() {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        let widgets = icons + 2
        let below = WallpaperWindowLevel.level(interactive: false, coversDesktopItems: false).rawValue
        let interactive = WallpaperWindowLevel.level(interactive: true, coversDesktopItems: false).rawValue

        for interactive in [false, true] {
            let covering = WallpaperWindowLevel.level(interactive: interactive, coversDesktopItems: true).rawValue
            XCTAssertGreaterThan(covering, widgets)
            XCTAssertLessThan(covering, NSWindow.Level.normal.rawValue)
        }
        XCTAssertLessThan(below, icons)
        XCTAssertGreaterThan(interactive, icons)
        XCTAssertEqual(WallpaperWindowLevel.desktopWallpaper.rawValue, below)
    }
}
