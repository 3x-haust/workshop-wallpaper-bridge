import AppKit
import WorkshopWallpaperCore

/// How the displays are cut up or joined before wallpapers are put on them.
struct DisplayArrangement: Codable, Equatable {
    enum Layout: String, Codable, CaseIterable { case perDisplay, stretch, clone }

    struct Split: Codable, Equatable {
        /// Upright line, so the parts lie side by side.
        var isVertical = true
        /// Where the line runs, as a share of the width or, from the top, of the height.
        var position = 0.5
    }

    struct Group: Codable, Equatable {
        var ids: [String]
        /// One picture across all of them, or the same one on each.
        var isStretched: Bool
        var id: String { "group:" + ids.joined(separator: "+") }
    }

    var layout = Layout.perDisplay
    /// By display, or by the part of a display that is split again.
    var splits: [String: Split] = [:]
    var groups: [Group] = []

    static func parts(of id: String) -> [String] { ["\(id)/1", "\(id)/2"] }

    /// The part's display or larger part; nil for a whole display and for a group.
    static func whole(of id: String) -> String? {
        !id.hasPrefix("group:") && ["/1", "/2"].contains { id.hasSuffix($0) } ? String(id.dropLast(2)) : nil
    }

    func applied(to displays: [WallpaperDisplay]) -> [WallpaperDisplay] {
        if layout != .perDisplay {
            // One picture for everything: lines and groups wait until every display has its own again.
            return displays.count < 2 ? displays : [Self.join(displays, as: Group(ids: displays.map(\.id).sorted(), isStretched: layout == .stretch))]
        }
        var all = displays.flatMap(split)
        for group in groups {
            let members = all.filter { group.ids.contains($0.id) }
            guard members.count > 1, let place = all.firstIndex(where: { group.ids.contains($0.id) }) else { continue }
            all.removeAll { group.ids.contains($0.id) }
            all.insert(Self.join(members, as: group), at: place)
        }
        return all
    }

    private func split(_ display: WallpaperDisplay) -> [WallpaperDisplay] {
        guard let split = splits[display.id] else { return [display] }
        let position = min(max(split.position, 0.05), 0.95), frame = display.frame, ids = Self.parts(of: display.id)
        let first: CGRect, second: CGRect
        if split.isVertical {
            (first, second) = frame.divided(atDistance: (frame.width * position).rounded(), from: .minXEdge)
        } else {
            // Screen coordinates grow upwards, so the first part is the upper one.
            (first, second) = frame.divided(atDistance: (frame.height * position).rounded(), from: .maxYEdge)
        }
        return zip(ids, [first, second]).flatMap { id, frame in
            self.split(WallpaperDisplay(id: id, name: display.name, frame: frame, scale: display.scale, isPrimary: display.isPrimary && id == ids[0]))
        }
    }

    private static func join(_ members: [WallpaperDisplay], as group: Group) -> WallpaperDisplay {
        WallpaperDisplay(
            id: group.id, name: members.map(\.name).joined(separator: " + "), frame: members.reduce(.null) { $0.union($1.frame) },
            scale: members.map(\.scale).max() ?? 1, isPrimary: members.contains(where: \.isPrimary),
            parts: members.map(\.frame), isStretched: group.isStretched
        )
    }
}

/// One wallpaper on several displays: a window on each, as no window reaches from one display to the next.
@MainActor
final class JoinedWallpaperWindow: DisplayWallpaperWindow {
    private let members: [any DisplayWallpaperWindow]

    init(_ display: WallpaperDisplay, make: (CGRect) throws -> any DisplayWallpaperWindow) throws {
        var members: [any DisplayWallpaperWindow] = []
        do {
            for part in display.parts { members.append(try make(display.isStretched ? display.frame : part)) }
        } catch {
            members.forEach { $0.close() }
            throw error
        }
        self.members = members
        updateDisplay(display)
    }

    func whenReady(_ completion: @escaping (Result<Void, Error>) -> Void) {
        var waiting = members.count, isDone = false
        for member in members {
            member.whenReady { result in
                guard !isDone else { return }
                waiting -= 1
                if case .failure = result { isDone = true; completion(result) } else if waiting == 0 { isDone = true; completion(.success(())) }
            }
        }
    }

    func updateDisplay(_ display: WallpaperDisplay) {
        for (member, part) in zip(members, display.parts) {
            member.updateDisplay(WallpaperDisplay(id: display.id, name: display.name, frame: part, scale: display.scale, isPrimary: display.isPrimary,
                                                  canvas: display.isStretched ? display.frame : nil))
        }
    }

    func show(over previous: any DisplayWallpaperWindow, with transition: WallpaperTransition, duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        guard let previous = previous as? JoinedWallpaperWindow, previous.members.count == members.count else { show(); completion(); return }
        var waiting = members.count
        for (member, old) in zip(members, previous.members) {
            member.show(over: old, with: transition, duration: duration) {
                waiting -= 1
                if waiting == 0 { completion() }
            }
        }
    }

    func show() { members.forEach { $0.show() } }
    func close() { members.forEach { $0.close() } }
    func setSuspended(_ suspended: Bool) { members.forEach { $0.setSuspended(suspended) } }
    func setDisplayMode(_ mode: WallpaperDisplayMode) { members.forEach { $0.setDisplayMode(mode) } }
    func setCoversDesktopItems(_ covers: Bool) { members.forEach { $0.setCoversDesktopItems(covers) } }
    func reassertDesktopOrder() { members.forEach { $0.reassertDesktopOrder() } }
    func setAdjustments(_ adjustments: WallpaperAdjustments) { members.forEach { $0.setAdjustments(adjustments) } }
    /// Heard once, not once per display.
    func setAudio(enabled: Bool, volume: Double) {
        for (index, member) in members.enumerated() { member.setAudio(enabled: enabled && index == 0, volume: volume) }
    }
}

// MARK: - Choosing

extension AppViewModel {
    func setLayout(_ layout: DisplayArrangement.Layout) { rearrange { $0.layout = layout } }

    func split(_ id: String, _ split: DisplayArrangement.Split) { rearrange { $0.splits[id] = split } }

    /// Joins the part with its other half again, and whatever that one is split into.
    func removeSplit(of part: String) {
        guard let whole = DisplayArrangement.whole(of: part) else { return }
        rearrange { arrangement in
            arrangement.splits = arrangement.splits.filter { $0.key != whole && !$0.key.hasPrefix(whole + "/") }
            arrangement.groups.removeAll { $0.ids.contains { $0.hasPrefix(whole + "/") } }
        }
    }

    func group(_ ids: [String], isStretched: Bool) {
        rearrange { arrangement in
            // Joining a group with one more display makes a larger group.
            let members = ids.flatMap { id in arrangement.groups.first { $0.id == id }?.ids ?? [id] }
            arrangement.groups.removeAll { ids.contains($0.id) }
            arrangement.groups.append(.init(ids: members, isStretched: isStretched))
        }
    }

    func removeGroup(_ id: String) { rearrange { $0.groups.removeAll { $0.id == id } } }

    private func rearrange(_ change: (inout DisplayArrangement) -> Void) {
        let before = connectedDisplays
        var arrangement = displayArrangement
        change(&arrangement)
        guard arrangement != displayArrangement else { return }
        displayArrangement = arrangement
        // New places show what was there before.
        for display in connectedDisplays where !before.contains(where: { $0.id == display.id }) {
            guard let old = before.first(where: { $0.frame.intersects(display.frame) }), let shown = displayAssignments[old.id], shown.isPlaying else { continue }
            showAssignments([display.id: shown], on: [display.id])
        }
    }

    /// Copies what `id` shows, with its playlist, to `target`; or each to the other.
    func copyWallpaper(from id: String, to target: String, swaps: Bool = false) {
        let assignments = displayAssignments, playlists = displayPlaylists
        displayPlaylists[target] = playlists[id]
        if swaps { displayPlaylists[id] = playlists[target] }
        savePlaylists()
        updatePlaylistRuns()
        let empty = DisplayWallpaperAssignment(assetID: nil, displayMode: displayMode, isPlaying: false)
        var wanted = [target: assignments[id] ?? empty]
        if swaps { wanted[id] = assignments[target] ?? empty }
        showAssignments(wanted, on: Set(wanted.keys))
    }
}
