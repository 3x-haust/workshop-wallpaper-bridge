#if DEBUG
import AppKit
import WorkshopWallpaperCore

/// Clicks and types inside the background dev window from a script, through this app's own event queue.
/// The real pointer, keyboard focus and front app are never touched.
///
/// Commands are the object of a `dev.3xhaust.wwb.dev` distributed notification:
/// `click x y [shift|command]`, `drag x1 y1 x2 y2`, `press title`, `audio volume`, `scroll x y dy`, `display id`, `transition kind ms`, `timing kind`, `next`, `text …`, `key code [command]`, `size w h`.
/// Coordinates start at the top left of the open sheet or popover, or of the window when there is none.
@MainActor
enum DevRemote {
    private static var observer: NSObjectProtocol?

    private static weak var model: AppViewModel?
    private static var waiting: [String] = []

    static func start(window: NSWindow, model: AppViewModel) {
        guard DevSession.isBackground, observer == nil else { return }
        self.model = model
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.3xhaust.wwb.dev"), object: nil, queue: .main
        ) { notification in
            let command = notification.object as? String ?? ""
            MainActor.assumeIsolated { run(command, in: window) }
        }
    }

    private static func downloadWaiting() async {
        while let id = waiting.first, let workshop = model?.workshop {
            while workshop.isBusy || !workshop.isAuthenticated { try? await Task.sleep(for: .milliseconds(200)) }
            workshop.download(WorkshopItem(id: id, title: id, description: "", previewURL: nil, kind: nil, size: nil))
            try? await Task.sleep(for: .milliseconds(500))
            while workshop.isBusy { try? await Task.sleep(for: .milliseconds(200)) }
            NSLog("DevRemote: \(id) \(workshop.statusKey)")
            waiting.removeFirst()
        }
    }

    private static func run(_ command: String, in main: NSWindow) {
        let words = command.split(separator: " ").map(String.init)
        guard let name = words.first else { return }
        var window = main
        while let next = window.attachedSheet ?? window.childWindows?.last(where: \.isVisible) { window = next }
        let numbers = words.dropFirst().compactMap(Double.init)
        let flags: NSEvent.ModifierFlags = words.last == "shift" ? .shift : words.last == "command" ? .command : []
        switch name {
        case "click" where numbers.count >= 2:
            let point = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
            for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, 0)] {
                if let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: pressure
                ) { NSApp.postEvent(event, atStart: false) }
            }
        case "scene":
            // What the scene engine last said, left in the development home.
            let line = "\(SceneWallpaperContentFactory.lastDiagnostic ?? "-") \(LiveSceneWallpaperView.summary)"
            try? line.write(to: URL.applicationSupportDirectory.appending(path: "scene.txt"), atomically: true, encoding: .utf8)
        case "download":
            // Fetches Workshop items by number, one after another.
            let isIdle = waiting.isEmpty
            waiting += words.dropFirst()
            if isIdle { Task { await downloadWaiting() } }
        case "play" where words.count == 2:
            if let model, let asset = model.libraryAssets.first(where: { $0.id == words[1] || $0.workshopId == words[1] }) {
                model.selectedLibraryAssetId = asset.id
                model.playSelected()
            }
        case "display" where words.count == 2:
            // The display that later choices are for.
            model?.selectedDisplayID = words[1]
        case "transition" where words.count == 3:
            // `transition circle 1500`
            model?.editPlaylist {
                $0.options.transition = WallpaperTransition(rawValue: words[1]) ?? .fade
                $0.options.transitionMilliseconds = numbers.first ?? 1500
            }
        case "page" where words.count == 2:
            if words[1] == "settings", let model {
                SettingsWindowCoordinator.shared.showSettings(model: model)
            } else {
                model?.requestedPage = words[1] == "workshop" ? .workshop : .library
            }
        case "timing" where words.count == 2:
            model?.editPlaylist { $0.options.timing = PlaylistOptions.Timing(rawValue: words[1]) ?? .timer }
        case "next":
            if let model { for (playlist, displays) in model.activePlaylists { model.playNext(playlist, on: displays) } }
        case "record" where words.count == 2:
            // The film for the lock screen, without turning that feature on.
            if let asset = try? LibraryStore.defaultStore().load().assets.first(where: { $0.id == words[1] || $0.workshopId == words[1] }) {
                SceneWallpaperContentFactory.recordForSystemIfNeeded(asset)
            }
        case "audio" where numbers.count == 1:
            // The volume of wallpapers from 0 to 1; anything below turns their sound off.
            model?.wallpaperAudioVolume = max(0, numbers[0])
            model?.wallpaperAudioEnabled = numbers[0] >= 0
        case "press":
            // AppKit buttons ignore the first click in a window that is not key.
            let title = command.dropFirst(6)
            var views = [window.contentView].compactMap { $0 }
            while let view = views.popLast() {
                if let button = view as? NSButton, button.title.contains(title) { button.performClick(nil); return }
                views += view.subviews
            }
            NSLog("DevRemote: no button \(title)")
        case "drag" where numbers.count >= 4:
            let steps = 6
            for step in 0...(steps + 1) {
                let progress = Double(min(step, steps)) / Double(steps)
                let point = NSPoint(
                    x: numbers[0] + (numbers[2] - numbers[0]) * progress,
                    y: window.frame.height - (numbers[1] + (numbers[3] - numbers[1]) * progress)
                )
                let type: NSEvent.EventType = step == 0 ? .leftMouseDown : step > steps ? .leftMouseUp : .leftMouseDragged
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(step)) {
                    if let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    ) { NSApp.postEvent(event, atStart: false) }
                }
            }
        case "scroll" where numbers.count >= 3:
            let point = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
            var view = window.contentView?.hitTest(point)
            while let current = view, !(current is NSScrollView) { view = current.superview }
            guard let scroll = view as? NSScrollView else { return }
            var origin = scroll.contentView.bounds.origin
            origin.y += numbers[2]
            scroll.contentView.scroll(to: scroll.contentView.constrainBoundsRect(NSRect(origin: origin, size: scroll.contentView.bounds.size)).origin)
            scroll.reflectScrolledClipView(scroll.contentView)
        case "text":
            let text = String(command.dropFirst(5))
            (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        case "key" where !numbers.isEmpty:
            let code = UInt16(numbers[0])
            let characters = [36: "\r", 53: "\u{1b}", 0: "a", 51: "\u{7f}"][Int(code)] ?? ""
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                ) { NSApp.postEvent(event, atStart: false) }
            }
        case "size" where numbers.count >= 2:
            main.setContentSize(NSSize(width: numbers[0], height: numbers[1]))
        default:
            NSLog("DevRemote: unknown command \(command)")
        }
    }
}
#endif
