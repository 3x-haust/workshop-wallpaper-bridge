import AppKit

enum WallpaperWindowLevel {
    static var desktopWallpaper: NSWindow.Level {
        level(interactive: false, coversDesktopItems: false)
    }

    /// Desktop widgets have no public level key; on macOS 27 they sit two levels above
    /// Finder's desktop icons, so covering both needs three levels above the icons.
    static func level(interactive: Bool, coversDesktopItems: Bool) -> NSWindow.Level {
        let icons = Int(CGWindowLevelForKey(.desktopIconWindow))
        if coversDesktopItems {
            return NSWindow.Level(rawValue: icons + 3)
        }
        return NSWindow.Level(rawValue: interactive ? icons + 1 : icons - 1)
    }
}
