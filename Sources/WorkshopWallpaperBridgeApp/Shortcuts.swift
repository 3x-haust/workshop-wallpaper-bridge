import AppKit
import Carbon.HIToolbox

/// Keys that work whichever app is in front.
enum ShortcutAction: String, Codable, CaseIterable, Sendable {
    case pause, stop, mute, next, audioRecording, desktopItems, screenSaver, browse, settings

    static let groups: [(name: String, actions: [ShortcutAction])] = [
        ("playback", [.pause, .stop, .mute, .next]), ("general", [.audioRecording, .desktopItems, .screenSaver]), ("windows", [.browse, .settings])
    ]
}

struct Shortcut: Codable, Equatable, Sendable {
    let keyCode: UInt16
    let modifiers: UInt
    /// What the key prints, for showing it.
    let key: String

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers).intersection([.command, .option, .control, .shift]) }
    /// A key alone would be taken away from every other app.
    var isValid: Bool { !flags.isEmpty && (flags != .shift || Self.functionKeys.contains(Int(keyCode))) }
    var label: String {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1).joined() + key
    }

    init(keyCode: UInt16, flags: NSEvent.ModifierFlags, key: String) {
        self.keyCode = keyCode; modifiers = flags.intersection([.command, .option, .control, .shift]).rawValue; self.key = key
    }

    init(_ event: NSEvent) {
        let code = Int(event.keyCode)
        let printed = Self.names[code] ?? Self.functionKeys.firstIndex(of: code).map { "F\($0 + 1)" } ?? event.charactersIgnoringModifiers?.uppercased() ?? "?"
        self.init(keyCode: event.keyCode, flags: event.modifierFlags, key: printed)
    }

    var carbonModifiers: UInt32 {
        [(NSEvent.ModifierFlags.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)]
            .filter { flags.contains($0.0) }.reduce(0) { $0 | UInt32($1.1) }
    }

    private static let names = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"
    ]
    private static let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
}

/// Registers the keys with the system, which needs no permission.
@MainActor
final class ShortcutCenter {
    static let shared = ShortcutCenter()
    var perform: ((ShortcutAction) -> Void)?
    /// Loads the playlist of that name.
    var load: ((String) -> Void)?
    private var playlists: [(name: String, shortcut: Shortcut)] = []
    private var registered: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    /// Gives back the actions whose keys something else already holds.
    @discardableResult func use(_ shortcuts: [ShortcutAction: Shortcut], playlists: [(name: String, shortcut: Shortcut)] = []) -> Set<ShortcutAction> {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
        self.playlists = playlists
        guard !shortcuts.isEmpty || !playlists.isEmpty else { return [] }
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                let index = Int(id.id)
                MainActor.assumeIsolated {
                    let center = ShortcutCenter.shared, actions = ShortcutAction.allCases
                    if actions.indices.contains(index) {
                        center.perform?(actions[index])
                    } else if center.playlists.indices.contains(index - actions.count) {
                        center.load?(center.playlists[index - actions.count].name)
                    }
                }
                return noErr
            }, 1, &kind, nil, &handler)
        }
        var refused: Set<ShortcutAction> = []
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard let shortcut = shortcuts[action], shortcut.isValid else { continue }
            if !register(shortcut, as: index) { refused.insert(action) }
        }
        for (index, playlist) in playlists.enumerated() where playlist.shortcut.isValid {
            register(playlist.shortcut, as: ShortcutAction.allCases.count + index)
        }
        return refused
    }

    @discardableResult private func register(_ shortcut: Shortcut, as index: Int) -> Bool {
        var key: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x5757_4252), id: UInt32(index))
        guard RegisterEventHotKey(UInt32(shortcut.keyCode), shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &key) == noErr, let key else { return false }
        registered.append(key)
        return true
    }
}
