import AppKit

enum WallpaperWindowLevel {
    static var desktopWallpaper: NSWindow.Level { level(coversDesktopItems: false) }

    /// Desktop widgets have no public level key; on macOS 27 they sit two levels above
    /// Finder's desktop icons, so covering both needs three levels above the icons.
    static func level(coversDesktopItems: Bool) -> NSWindow.Level {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        return NSWindow.Level(rawValue: coversDesktopItems ? icons + 3 : icons - 1)
    }
}
