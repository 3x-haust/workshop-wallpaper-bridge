import AppKit
import WorkshopWallpaperCore

struct WallpaperDisplay: Identifiable, Equatable {
    let id: String
    let name: String
    let frame: CGRect
    let scale: CGFloat
    let isPrimary: Bool
    /// The displays a group consists of; empty for a single one.
    var parts: [CGRect] = []
    var isStretched = false
    /// The whole picture, of which this display shows its part.
    var canvas: CGRect?

    @MainActor static var arrangement = DisplayArrangement()

    @MainActor
    static func connected() -> [WallpaperDisplay] { arrangement.applied(to: physical()) }

    @MainActor
    static func physical() -> [WallpaperDisplay] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
                return nil
            }
            #if DEBUG
            // Background development must never cover the screen the developer is working on.
            if DevSession.isBackground, number.uint32Value == CGMainDisplayID() { return nil }
            #endif
            return WallpaperDisplay(
                id: CFUUIDCreateString(nil, uuid) as String,
                name: screen.localizedName,
                frame: screen.frame,
                scale: screen.backingScaleFactor,
                isPrimary: number.uint32Value == CGMainDisplayID()
            )
        }
    }

    var pixelSizeLabel: String {
        "\(Int(frame.width * scale)) × \(Int(frame.height * scale)) · \(scale.formatted())×"
    }
}

struct DisplayWallpaperAssignment: Codable, Equatable {
    var assetID: String?
    var displayMode: WallpaperDisplayMode
    var isPlaying: Bool
}

/// Window/media operations are the OS boundary; the routing logic is also used by tests.
@MainActor
protocol DisplayWallpaperWindow: AnyObject {
    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void)
    func show()
    func close()
    func updateDisplay(_ display: WallpaperDisplay)
    func setSuspended(_ suspended: Bool)
    func setDisplayMode(_ mode: WallpaperDisplayMode)
    func setCoversDesktopItems(_ covers: Bool)
    func setAudio(enabled: Bool, volume: Double)
    func reassertDesktopOrder()
    func setAdjustments(_ adjustments: WallpaperAdjustments)
    /// Whether it takes changed settings while it runs, or asks to be loaded again itself.
    var followsProperties: Bool { get }
    /// What it shows at this moment.
    func picture() async -> CGImage?
    /// Shows itself above the wallpaper it replaces, which stays until `completion`.
    func show(over previous: any DisplayWallpaperWindow, with transition: WallpaperTransition, duration: TimeInterval, completion: @escaping @MainActor () -> Void)
}

typealias WallpaperWindowControlling = DisplayWallpaperWindow

extension DisplayWallpaperWindow {
    func updateDisplay(_ display: WallpaperDisplay) {}
    func setCoversDesktopItems(_ covers: Bool) {}
    func setAdjustments(_ adjustments: WallpaperAdjustments) {}
    var followsProperties: Bool { false }
    func picture() async -> CGImage? { nil }
    func show(over previous: any DisplayWallpaperWindow, with transition: WallpaperTransition, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        show()
        completion()
    }
}

@MainActor
final class DisplayPlaybackSessions {
    struct Assignment {
        let asset: WallpaperAsset
        var mode: WallpaperDisplayMode
    }

    typealias WindowFactory = (WallpaperAsset, WallpaperDisplay, WallpaperDisplayMode, Bool, Double) throws -> any DisplayWallpaperWindow

    private final class PendingPlayback {
        var assignments: [String: Assignment]
        var windows: [String: any DisplayWallpaperWindow]
        var readyIDs: Set<String> = []
        var audioEnabled: Bool
        var audioVolume: Double
        let completion: ((Result<Set<String>, Error>) -> Void)?

        init(assignments: [String: Assignment], windows: [String: any DisplayWallpaperWindow],
             audioEnabled: Bool, audioVolume: Double,
             completion: ((Result<Set<String>, Error>) -> Void)?) {
            self.assignments = assignments
            self.windows = windows
            self.audioEnabled = audioEnabled
            self.audioVolume = audioVolume
            self.completion = completion
        }
    }

    private var pending: [String: PendingPlayback] = [:]
    var pendingDisplayIDs: Set<String> { Set(pending.keys) }
    var playbackStatusHandler: ((WallpaperPlaybackEvent) -> Void)?
    private let makeWindow: WindowFactory
    private(set) var assignments: [String: Assignment] = [:]
    private(set) var windows: [String: any DisplayWallpaperWindow] = [:]
    private(set) var displays: [WallpaperDisplay] = []
    private(set) var sleeping = false
    private(set) var coveredIDs: Set<String> = []
    private(set) var paused = false
    private var transitions: [String: (kind: WallpaperTransition, duration: TimeInterval)] = [:]
    var coversDesktopItems = false
    var audioEnabled = false
    var audioVolume = 0.5
    private(set) var adjustments: [String: WallpaperAdjustments] = [:]
    private(set) var stoppedIDs: Set<String> = []
    private var isMutedByRule = false
    private(set) var mutedIDs: Set<String> = []

    init(makeWindow: @escaping WindowFactory) {
        self.makeWindow = makeWindow
    }

    /// A request commits only after every remaining target is ready. Other requests stay independent.
    func play(asset: WallpaperAsset, on ids: Set<String>, mode: WallpaperDisplayMode,
              audioEnabled: Bool? = nil, audioVolume: Double? = nil,
              completion: ((Result<Set<String>, Error>) -> Void)? = nil) throws {
        cancelPendingPlayback(on: ids)
        guard asset.supportStatus == .playable else {
            throw PlaybackError.notPlayable(asset.supportStatus.rawValue)
        }
        guard asset.entrypoint != nil else { throw PlaybackError.missingEntrypoint }
        guard !ids.isEmpty else { throw PlaybackError.noScreens }
        let nextAudioEnabled = audioEnabled ?? self.audioEnabled
        let nextAudioVolume = audioVolume ?? self.audioVolume
        var replacements: [String: any DisplayWallpaperWindow] = [:]
        do {
            for display in displays where ids.contains(display.id) {
                let window = try makeWindow(asset, display, mode, false, nextAudioVolume)
                if let adjustments = adjustments[asset.id] { window.setAdjustments(adjustments) }
                replacements[display.id] = window
            }
        } catch {
            replacements.values.forEach { $0.close() }
            throw error
        }
        let batch = PendingPlayback(
            assignments: Dictionary(uniqueKeysWithValues: ids.map { ($0, Assignment(asset: asset, mode: mode)) }),
            windows: replacements, audioEnabled: nextAudioEnabled, audioVolume: nextAudioVolume, completion: completion
        )
        for id in ids { pending[id] = batch }
        for display in displays where ids.contains(display.id) {
            guard pending[display.id] === batch, let window = batch.windows[display.id] else { continue }
            let id = display.id
            window.whenReady { [weak self, weak batch, weak window] result in
                guard let self, let batch, let window,
                      self.pending[id] === batch, batch.windows[id] === window else { return }
                switch result {
                case .success:
                    batch.readyIDs.insert(id)
                    self.commitIfReady(batch)
                case .failure(let error):
                    self.fail(batch, error: error)
                }
            }
        }
        commitIfReady(batch)
    }

    func cancelPendingPlayback(on ids: Set<String>) {
        for id in ids where pending[id] != nil { transitions[id] = nil }
        var affected: [PendingPlayback] = []
        for id in ids {
            guard let batch = pending.removeValue(forKey: id) else { continue }
            batch.assignments.removeValue(forKey: id)
            batch.readyIDs.remove(id)
            batch.windows.removeValue(forKey: id)?.close()
            if !affected.contains(where: { $0 === batch }) { affected.append(batch) }
        }
        for batch in affected { commitIfReady(batch) }
    }

    private func commitIfReady(_ batch: PendingPlayback) {
        let ids = Set(batch.assignments.keys)
        guard !ids.isEmpty, ids.allSatisfy({ pending[$0] === batch }),
              Set(batch.windows.keys).isSubset(of: batch.readyIDs) else { return }
        let orderedIDs = displays.map(\.id).filter { ids.contains($0) }
        for id in ids { pending.removeValue(forKey: id) }
        var replaced: [String: any DisplayWallpaperWindow] = [:]
        for id in orderedIDs {
            guard let old = windows.removeValue(forKey: id) else { continue }
            let isSeen = !sleeping && !paused && !coveredIDs.contains(id)
            if isSeen, let transition = transitions[id], !transition.kind.isInstant { replaced[id] = old } else { old.close() }
        }
        audioEnabled = batch.audioEnabled
        audioVolume = batch.audioVolume
        for id in ids { assignments[id] = batch.assignments[id] }
        for id in orderedIDs {
            if let window = batch.windows[id] {
                guard !stoppedIDs.contains(id) else { window.close(); replaced[id]?.close(); continue }
                windows[id] = window
                configure(window, id: id, replacing: replaced[id])
            }
        }
        for id in ids { transitions[id] = nil }
        let assetID = batch.assignments.values.first!.asset.id
        batch.completion?(.success(ids))
        playbackStatusHandler?(.ready(assetID: assetID))
    }

    private func fail(_ batch: PendingPlayback, error: Error) {
        let ids = Set(batch.assignments.keys)
        for id in ids { transitions[id] = nil }
        guard let assetID = batch.assignments.values.first?.asset.id else { return }
        for id in ids { pending.removeValue(forKey: id) }
        let discarded = batch.windows.values
        batch.windows = [:]
        batch.assignments = [:]
        discarded.forEach { $0.close() }
        batch.completion?(.failure(error))
        playbackStatusHandler?(.failed(assetID: assetID, message: error.localizedDescription))
    }

    func stop(on ids: Set<String>) {
        cancelPendingPlayback(on: ids)
        for id in ids {
            assignments.removeValue(forKey: id)
            windows.removeValue(forKey: id)?.close()
            coveredIDs.remove(id)
        }
    }

    /// Disconnection removes resources, not assignments. Relayout never restarts healthy players.
    func reconcile(_ current: [WallpaperDisplay]) -> [String] {
        let connected = Set(current.map(\.id))
        cancelPendingPlayback(on: pendingDisplayIDs.subtracting(connected))
        for id in Array(windows.keys) where !connected.contains(id) {
            windows.removeValue(forKey: id)?.close()
            coveredIDs.remove(id)
        }
        let previous = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, $0) })
        displays = current
        var errors: [String] = []
        for display in current {
            if previous[display.id] != display {
                windows[display.id]?.updateDisplay(display)
                pending[display.id]?.windows[display.id]?.updateDisplay(display)
            }
            if windows[display.id] == nil, pending[display.id] == nil, !stoppedIDs.contains(display.id),
               let assignment = assignments[display.id] {
                do {
                    try play(asset: assignment.asset, on: [display.id], mode: assignment.mode)
                } catch {
                    errors.append("\(display.name): \(error.localizedDescription)")
                }
            }
        }
        return errors
    }

    func refreshScene(assetID: String) -> [String] {
        var errors: [String] = []
        let targets = displays.filter {
            pending[$0.id] == nil && !stoppedIDs.contains($0.id) && assignments[$0.id]?.asset.id == assetID
                && assignments[$0.id]?.asset.kind == .scene
        }
        // Group matching modes so refreshing a shared scene preserves batch readiness.
        for mode in Set(targets.compactMap { assignments[$0.id]?.mode.rawValue }) {
            let ids = Set(targets.filter { assignments[$0.id]?.mode.rawValue == mode }.map(\.id))
            guard let id = ids.first, let assignment = assignments[id] else { continue }
            do {
                try play(asset: assignment.asset, on: ids, mode: assignment.mode)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        return errors
    }

    func setMode(_ mode: WallpaperDisplayMode, on ids: Set<String>) {
        for id in ids {
            assignments[id]?.mode = mode
            windows[id]?.setDisplayMode(mode)
            pending[id]?.assignments[id]?.mode = mode
            pending[id]?.windows[id]?.setDisplayMode(mode)
        }
    }

    func setAdjustments(_ value: WallpaperAdjustments, assetID: String) {
        adjustments[assetID] = value
        for (id, assignment) in assignments where assignment.asset.id == assetID { windows[id]?.setAdjustments(value) }
        for (id, batch) in pending where batch.assignments[id]?.asset.id == assetID { batch.windows[id]?.setAdjustments(value) }
    }

    func followsProperties(assetID: String) -> Bool {
        let shown = assignments.filter { $0.value.asset.id == assetID }.compactMap { windows[$0.key] }
        let coming = pending.compactMap { id, batch in batch.assignments[id]?.asset.id == assetID ? batch.windows[id] : nil }
        return !(shown + coming).isEmpty && (shown + coming).allSatisfy(\.followsProperties)
    }

    func setSleeping(_ value: Bool) {
        guard sleeping != value else { return }
        sleeping = value
        applySuspension()
    }

    func setCovered(_ ids: Set<String>) {
        guard coveredIDs != ids else { return }
        coveredIDs = ids
        applySuspension()
    }

    func setMutedByRule(_ value: Bool) {
        guard isMutedByRule != value else { return }
        isMutedByRule = value
        applySettings()
    }

    func setMuted(_ ids: Set<String>) {
        guard mutedIDs != ids else { return }
        mutedIDs = ids
        applySettings()
    }

    /// Closes the wallpapers on these displays for now; the others come back.
    @discardableResult func setStopped(_ ids: Set<String>) -> [String] {
        guard stoppedIDs != ids else { return [] }
        let returns = !stoppedIDs.subtracting(ids).isEmpty
        stoppedIDs = ids
        for id in ids { windows.removeValue(forKey: id)?.close() }
        return returns ? reconcile(displays) : []
    }

    func setAudioSettings(enabled: Bool, volume: Double) {
        audioEnabled = enabled
        audioVolume = volume
        for batch in pending.values {
            batch.audioEnabled = enabled
            batch.audioVolume = volume
        }
        applySettings()
    }

    func applySettings() {
        for (id, window) in windows {
            window.setCoversDesktopItems(coversDesktopItems)
            window.setAudio(enabled: isAudible(id), volume: audioVolume)
        }
    }

    private func configure(_ window: any DisplayWallpaperWindow, id: String, replacing old: (any DisplayWallpaperWindow)?) {
        window.setCoversDesktopItems(coversDesktopItems)
        window.setAudio(enabled: isAudible(id), volume: audioVolume)
        window.setSuspended(isSuspended(id))
        guard let old, let transition = transitions[id] else { window.show(); return }
        old.setAudio(enabled: false, volume: audioVolume)
        window.show(over: old, with: transition.kind, duration: transition.duration) { old.close() }
    }

    /// Used by the next wallpaper that becomes ready on these displays, and only by that one.
    func setNextTransition(_ kind: WallpaperTransition, duration: TimeInterval, on ids: Set<String>) {
        for id in ids { transitions[id] = (kind, duration) }
    }

    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        applySuspension()
    }

    var suspendedDisplayIDs: Set<String> { Set(displays.map(\.id).filter(isSuspended)) }

    var playsWebSound: Bool { windows.keys.contains { assignments[$0]?.asset.kind == .web && isAudible($0) && !isSuspended($0) } }

    private func isAudible(_ id: String) -> Bool { audioEnabled && !isMutedByRule && !mutedIDs.contains(id) }

    private func isSuspended(_ id: String) -> Bool { sleeping || paused || coveredIDs.contains(id) || stoppedIDs.contains(id) }

    private func applySuspension() {
        for (id, window) in windows { window.setSuspended(isSuspended(id)) }
    }
}
