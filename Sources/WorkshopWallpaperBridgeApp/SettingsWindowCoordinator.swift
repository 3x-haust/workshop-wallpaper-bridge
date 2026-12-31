import AppKit
import SwiftUI

@MainActor
final class SettingsWindowCoordinator: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowCoordinator()

    private let defaultWindowSize = CGSize(width: 1240, height: 820)
    private let minimumWindowSize = CGSize(width: 640, height: 560)
    private var window: NSWindow?
    private var settings: NSWindow?
    private weak var model: AppViewModel?

    func show(model: AppViewModel) {
        self.model = model
        model.beginBrowsing()
        if let window {
            #if DEBUG
            // Opening it from the menu bar brings a background window onto the screen.
            window.level = .normal
            window.collectionBehavior = []
            #endif
            center(window)
            showExisting(window)
            return
        }
        let window = makeWindow(model: model)
        self.window = window
        #if DEBUG
        if DevSession.isActive {
            if !window.setFrameUsingName(DevSession.windowFrameName) { center(window) }
            window.setFrameAutosaveName(DevSession.windowFrameName)
            DevRemote.start(window: window, model: model)
            if DevSession.isBackground || DevSession.isReload {
                if DevSession.isBackground { DevSession.orderBehindDesktop(window) } else { window.orderFrontRegardless() }
                clearInitialFocus(window)
                return
            }
            showExisting(window)
            return
        }
        #endif
        center(window)
        showExisting(window)
    }

    /// Settings stand in a window of their own. Nothing changes before OK.
    func showSettings(model: AppViewModel) {
        if let settings, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
            return
        }
        let size = CGSize(width: 620, height: 757)
        let controller = NSHostingController(rootView: SettingsTabView(model: model) { [weak self] in self?.settings?.close() })
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        panel.title = model.L("settings.window")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentMinSize = CGSize(width: 620, height: 520)
        panel.contentViewController = controller
        panel.setContentSize(size)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        settings = panel
        if let window, window.isVisible {
            let frame = window.frame
            panel.setFrameOrigin(CGPoint(x: frame.midX - size.width / 2, y: max(frame.minY, frame.midY - size.height / 2)))
            #if DEBUG
            if DevSession.isBackground, window.level != .normal {
                window.addChildWindow(panel, ordered: .above)
                return
            }
            #endif
        } else {
            panel.center()
        }
        showExisting(panel)
    }

    /// Closing keeps what was chosen, whether with OK or the window's own button.
    func close() {
        window?.performClose(nil)
    }

    func cancel(model: AppViewModel) {
        model.cancelBrowsing()
        close()
    }

    func windowWillClose(_ notification: Notification) { model?.endBrowsing() }

    private func makeWindow(model: AppViewModel) -> NSWindow {
        let controller = NSHostingController(
            rootView: ContentView(model: model)
                .frame(minWidth: 640, minHeight: 560)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = model.L("app.title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.contentMinSize = minimumWindowSize
        window.contentViewController = controller
        // Assigning the controller shrinks the window to the view's minimum size.
        window.setContentSize(defaultWindowSize)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.delegate = self
        return window
    }

    private func center(_ window: NSWindow) {
        let fallback = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? window.frame
        let screenFrame = SettingsWindowPlacement.preferredScreenFrame(
            mouseLocation: NSEvent.mouseLocation,
            screenFrames: NSScreen.screens.map(\.visibleFrame),
            fallback: fallback
        )
        let frame = SettingsWindowPlacement.centeredFrame(
            windowSize: window.frame.size,
            minimumWindowSize: minimumWindowSize,
            screenFrame: screenFrame
        )
        window.setFrame(frame, display: true, animate: false)
    }

    private func showExisting(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        clearInitialFocus(window)
    }

    /// SwiftUI focuses the first button once the window is up, which opens it with a focus ring.
    private func clearInitialFocus(_ window: NSWindow) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { window.makeFirstResponder(nil) }
    }
}
