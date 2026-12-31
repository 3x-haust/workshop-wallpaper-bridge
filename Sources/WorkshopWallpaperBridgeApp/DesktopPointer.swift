import AppKit

/// Hands clicks and drags on the empty desktop to the wallpaper beneath it.
/// Finder's desktop lies above the wallpaper and receives the real events, so these are copies of what other apps get.
@MainActor
final class DesktopPointer {
    static let shared = DesktopPointer()

    private final class Target { weak var window: DesktopWallpaperWindow?; init(_ window: DesktopWallpaperWindow) { self.window = window } }
    private var targets: [Target] = []
    private var monitor: Any?
    private weak var pressed: DesktopWallpaperWindow?

    func add(_ window: DesktopWallpaperWindow) {
        targets.removeAll { $0.window == nil || $0.window === window }
        targets.append(Target(window))
        guard monitor == nil else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
            MainActor.assumeIsolated { DesktopPointer.shared.receive(event.type, at: NSEvent.mouseLocation, clicks: event.clickCount) }
        }
    }

    func remove(_ window: DesktopWallpaperWindow) {
        targets.removeAll { $0.window == nil || $0.window === window }
        if pressed === window { pressed = nil }
        guard targets.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    private func receive(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int) {
        if type == .leftMouseDown {
            pressed = Self.isDesktop(at: point) ? targets.compactMap(\.window).first { $0.isVisible && $0.frame.contains(point) } : nil
        }
        pressed?.receiveDesktopEvent(type, at: point, clicks: clicks)
        if type == .leftMouseUp { pressed = nil }
    }

    /// Whether a click here lands on the desktop itself, not on a window, the Dock, the menu bar or a widget.
    private static func isDesktop(at point: CGPoint) -> Bool {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0 else { return true }
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(number)) as? [[String: Any]]
        guard let layer = list?.first?[kCGWindowLayer as String] as? Int else { return false }
        return layer <= Int(CGWindowLevelForKey(.desktopIconWindow))
    }
}

extension NSView {
    /// Whether clicks reach this wallpaper, directly or through the desktop above it.
    var receivesClicks: Bool {
        guard let window else { return false }
        return !window.ignoresMouseEvents || (window as? DesktopWallpaperWindow)?.receivesDesktopClicks == true
    }
}
