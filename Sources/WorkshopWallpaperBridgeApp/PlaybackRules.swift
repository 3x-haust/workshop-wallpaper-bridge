import AppKit
import CoreAudio

/// What the wallpaper does while something else goes on.
enum PlaybackAnswer: String, Codable, CaseIterable, Sendable {
    case run, mute
    /// Only the display where it happens.
    case pause
    case pauseAll
    /// Closes the wallpaper, which gives its memory back.
    case stop
}

struct PlaybackRules: Codable, Equatable, Sendable {
    var focused = PlaybackAnswer.run
    var maximized = PlaybackAnswer.pause
    var fullscreen = PlaybackAnswer.pause
    var audio = PlaybackAnswer.run
    var asleep = PlaybackAnswer.stop
    var apps: [AppRule] = []

    var listens: Bool { audio != .run || apps.contains { $0.condition == .audio } }
}

/// What the wallpaper does because of one app.
struct AppRule: Codable, Equatable, Identifiable, Sendable {
    enum Condition: String, Codable, CaseIterable, Sendable { case running, focused, maximized, fullscreen, audio }
    enum Action: String, Codable, CaseIterable, Sendable {
        case mute, pause, stop, wallpaper, playlist, profile
        var needsTarget: Bool { [.wallpaper, .playlist, .profile].contains(self) }
    }

    var id = UUID()
    var app = ""
    var condition = Condition.running
    var action = Action.pause
    /// The wallpaper, playlist or display profile to load.
    var target: String?

    var isComplete: Bool { !app.trimmingCharacters(in: .whitespaces).isEmpty && (!action.needsTarget || target != nil) }
}

/// What the rules look at. Places are as the window server gives them, with the origin at the top left.
struct DesktopSituation {
    struct Display { let id: String; let frame: CGRect; let usable: CGRect; var hasMenuBar = true }
    struct Window { let process: Int; let bounds: CGRect }
    struct App { let process: Int; let names: [String]; let bundleID: String? }
    struct Sound { let process: Int; let bundleID: String? }

    var displays: [Display] = []
    /// Ordinary windows of other apps, front to back.
    var windows: [Window] = []
    var focused: Int?
    var apps: [App] = []
    var sounds: [Sound] = []

    private func display(of window: Window) -> Display? {
        func shared(_ display: Display) -> CGFloat {
            let part = display.frame.intersection(window.bounds)
            return part.isNull ? 0 : part.width * part.height
        }
        return displays.filter { shared($0) > 0 }.max { shared($0) < shared($1) }
    }

    /// Displays where a window of these processes is in front, as large as it gets, or alone on the screen.
    func displays(where condition: AppRule.Condition, by isMeant: (Int) -> Bool) -> Set<String> {
        switch condition {
        case .running, .audio: return []
        case .focused:
            guard let focused, isMeant(focused), let window = windows.first(where: { $0.process == focused }), let display = display(of: window) else { return [] }
            return [display.id]
        case .maximized, .fullscreen:
            return Set(displays.filter { display in
                let isAlone = !display.hasMenuBar && windows.contains { Self.fills(display.frame, $0.bounds, top: 40) }
                guard isAlone == (condition == .fullscreen) else { return false }
                return windows.contains { isMeant($0.process) && Self.fills(isAlone ? display.frame : display.usable, $0.bounds, top: isAlone ? 40 : 20) }
            }.map(\.id))
        }
    }

    /// Some apps stop a few points short of the edges when they fill the screen.
    private static func fills(_ area: CGRect, _ window: CGRect, top: CGFloat) -> Bool {
        window.minX <= area.minX + 20 && window.maxX >= area.maxX - 20 && window.minY <= area.minY + top && window.maxY >= area.maxY - 20
    }

    func processes(of name: String) -> Set<Int> {
        let wanted = Self.plain(name)
        return Set(apps.filter { app in (app.names + [app.bundleID].compactMap { $0 }).contains { Self.plain($0) == wanted } }.map(\.process))
    }

    private static func plain(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespaces).lowercased()
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// Browsers and others play through helpers whose names begin with their own.
    func makesSound(_ processes: Set<Int>) -> Bool {
        let bundles = apps.filter { processes.contains($0.process) }.compactMap(\.bundleID)
        return sounds.contains { sound in processes.contains(sound.process) || bundles.contains { sound.bundleID?.hasPrefix($0) == true } }
    }
}

struct PlaybackVerdict: Equatable {
    var paused: Set<String> = []
    var stopped: Set<String> = []
    var isMuted = false
    /// Rules that show something else for as long as they apply.
    var loads: [AppRule] = []

    init() {}

    init(_ rules: PlaybackRules, _ situation: DesktopSituation) {
        let all = Set(situation.displays.map(\.id))
        func follow(_ answer: PlaybackAnswer, on ids: Set<String>) {
            guard !ids.isEmpty else { return }
            switch answer {
            case .run: break
            case .mute: isMuted = true
            case .pause: paused.formUnion(ids)
            case .pauseAll: paused = all
            case .stop: stopped = all
            }
        }
        follow(rules.focused, on: situation.displays(where: .focused) { _ in true })
        follow(rules.maximized, on: situation.displays(where: .maximized) { _ in true })
        follow(rules.fullscreen, on: situation.displays(where: .fullscreen) { _ in true })
        if !situation.sounds.isEmpty { follow(rules.audio, on: all) }
        for rule in rules.apps {
            let processes = situation.processes(of: rule.app)
            let place = situation.displays(where: rule.condition, by: processes.contains)
            let applies = switch rule.condition {
            case .running: !processes.isEmpty
            case .audio: situation.makesSound(processes)
            case .focused: situation.focused.map(processes.contains) == true
            case .maximized, .fullscreen: !place.isEmpty
            }
            guard applies else { continue }
            switch rule.action {
            case .mute: isMuted = true
            case .pause: paused.formUnion(place.isEmpty ? all : place)
            case .stop: stopped = all
            case .wallpaper, .playlist, .profile: loads.append(rule)
            }
        }
    }
}

/// Looks around for the rules, and only at what they ask about.
@MainActor
enum DesktopObserver {
    /// Many apps hold an output open without a sound, so what counts is whether anything is heard. Needs the permission to record system sound.
    static let hearing = SystemAudioAnalysis()
    private static var listener: UUID?
    private static var lastHeard = Date.distantPast

    static func listen(_ isNeeded: Bool) {
        guard isNeeded != (listener != nil) else { return }
        hearing.setEnabled(isNeeded)
        if isNeeded { listener = hearing.acquire() } else { listener.map(hearing.release); listener = nil }
    }

    /// Quiet passages do not end a sound at once.
    private static var hearsSomething: Bool {
        if hearing.currentPeak > 0.002 { lastHeard = Date() }
        return Date().timeIntervalSince(lastHeard) < 2
    }

    /// `hearsItself`: a web wallpaper plays sound, which cannot be told from that of other apps.
    static func look(_ displays: [WallpaperDisplay], for rules: PlaybackRules, hearsItself: Bool = false) -> DesktopSituation {
        var situation = DesktopSituation()
        let own = Int(ProcessInfo.processInfo.processIdentifier)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = list.map { item in
            (process: item[kCGWindowOwnerPID as String] as? Int ?? 0, owner: item[kCGWindowOwnerName as String] as? String ?? "",
             layer: item[kCGWindowLayer as String] as? Int ?? .max, alpha: item[kCGWindowAlpha as String] as? Double ?? 1,
             bounds: (item[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero)
        }
        let menuBars = windows.filter { $0.layer == Int(CGWindowLevelForKey(.mainMenuWindow)) && $0.owner == "Window Server" }.map(\.bounds)
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        situation.displays = displays.map { display in
            let screen = NSScreen.screens.first { $0.frame.contains(display.frame) }, usable = screen?.visibleFrame.intersection(display.frame)
            let frame = serverFrame(display.frame, primaryTop: primaryTop)
            return .init(id: display.id, frame: frame, usable: serverFrame(usable ?? display.frame, primaryTop: primaryTop),
                         hasMenuBar: menuBars.contains { $0.intersects(frame) && $0.width >= frame.width - 1 })
        }
        situation.windows = windows.filter { $0.layer == 0 && $0.alpha > 0.05 && $0.process != own }.map { .init(process: $0.process, bounds: $0.bounds) }
        if let front = NSWorkspace.shared.frontmostApplication, Int(front.processIdentifier) != own { situation.focused = Int(front.processIdentifier) }
        if !rules.apps.isEmpty {
            situation.apps = NSWorkspace.shared.runningApplications.map { app in
                .init(process: Int(app.processIdentifier),
                      names: [app.localizedName, app.bundleURL?.deletingPathExtension().lastPathComponent, app.executableURL?.lastPathComponent].compactMap { $0 },
                      bundleID: app.bundleIdentifier)
            }
        }
        if rules.listens, !hearsItself, hearsSomething {
            situation.sounds = outputs().filter { $0.process != own }
            if situation.sounds.isEmpty { situation.sounds = [.init(process: 0, bundleID: nil)] }
        }
        return situation
    }

    static func serverFrame(_ frame: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
    }

    /// Processes with an open output.
    private static func outputs() -> [DesktopSituation.Sound] {
        guard #available(macOS 14.2, *) else { return [] }
        func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        }
        func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
            var place = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : nil
        }
        func text(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
            var place = address(selector), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr else { return nil }
            return value?.takeRetainedValue() as String?
        }
        var place = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &objects) == noErr else { return [] }
        return objects.compactMap { object in
            guard number(object, kAudioProcessPropertyIsRunningOutput) == 1, let process = number(object, kAudioProcessPropertyPID) else { return nil }
            return .init(process: Int(process), bundleID: text(object, kAudioProcessPropertyBundleID))
        }
    }
}
