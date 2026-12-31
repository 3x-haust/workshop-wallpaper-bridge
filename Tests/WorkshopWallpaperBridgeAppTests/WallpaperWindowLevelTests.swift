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
        let below = WallpaperWindowLevel.level(coversDesktopItems: false).rawValue
        let covering = WallpaperWindowLevel.level(coversDesktopItems: true).rawValue

        XCTAssertGreaterThan(covering, widgets)
        XCTAssertLessThan(covering, NSWindow.Level.normal.rawValue)
        XCTAssertLessThan(below, icons)
        XCTAssertEqual(WallpaperWindowLevel.desktopWallpaper.rawValue, below)
    }
}
