#if DEBUG
import AppKit

/// State that `Scripts/dev.sh` carries across rebuilds.
enum DevSession {
    private static let environment = ProcessInfo.processInfo.environment

    static let lockPath = environment["WWB_DEV_LOCK"]
    static let isActive = lockPath != nil
    static let isReload = environment["WWB_DEV_RELOAD"] == "1"
    /// Keeps the window behind the desktop so a rebuild never appears on screen.
    static let isBackground = environment["WWB_DEV_BACKGROUND"] == "1"
    /// A stand-in beside the lock file answers without asking Steam.
    static var steamHelper: URL? {
        guard let lockPath else { return nil }
        let helper = URL(filePath: lockPath).deletingLastPathComponent().appending(path: "steam-helper")
        return FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil
    }
    static let windowFrameName = "dev.main"

    static var selectedTab: String? {
        get { isActive ? UserDefaults.standard.string(forKey: "dev.selectedTab") : nil }
        set { if isActive { UserDefaults.standard.set(newValue, forKey: "dev.selectedTab") } }
    }

    @MainActor static func orderBehindDesktop(_ window: NSWindow) {
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.orderFrontRegardless()
    }
}
#endif
