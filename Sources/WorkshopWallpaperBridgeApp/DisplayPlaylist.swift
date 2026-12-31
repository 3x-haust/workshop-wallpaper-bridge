import Foundation
import WorkshopWallpaperCore

/// When a playlist changes the wallpaper, in which order and how.
struct PlaylistOptions: Codable, Equatable {
    enum Timing: String, Codable, CaseIterable { case login, timer, dayAndNight, timeOfDay, weekday, never }
    enum Daylight: String, Codable, CaseIterable { case hours, appearance }

    var timing = Timing.timer
    var minutes = 60
    var isShuffled = true
    var transition = WallpaperTransition.fade
    var transitionMilliseconds = 1500.0
    var changesWhenVideoEnds = false
    var changesWhilePaused = false
    var startsWithFirst = false
    var playsFirstOnlyAtLaunch = false
    /// How day and night are told apart, and what happens within each of them.
    var daylight = Daylight.hours
    var sunrise = 7 * 60
    var sunset = 20 * 60
    var groupTiming = Timing.timer

    static let groupTimings: [Timing] = [.login, .timer, .never]

    /// Whether wallpapers follow one another, instead of each having its own time.
    var isSequence: Bool { timing != .timeOfDay && timing != .weekday }
    var usesTimer: Bool { timing == .timer || timing == .dayAndNight && groupTiming == .timer }
}

/// The wallpapers one display, or several displays together, play in turn.
struct DisplayPlaylist: Codable, Equatable {
    /// Displays with the same playlist change together.
    var id = UUID()
    var items: [WallpaperAsset.ID] = []
    /// Used while the playlist follows day and night; the other items are the ones for the day.
    var nightItems: [WallpaperAsset.ID] = []
    var options = PlaylistOptions()

    var isEmpty: Bool { items.isEmpty && nightItems.isEmpty }

    func isDay(at date: Date, isDark: Bool, calendar: Calendar = .current) -> Bool {
        if options.daylight == .appearance { return !isDark }
        let minute = Self.minute(of: date, calendar)
        return options.sunrise <= options.sunset
            ? (options.sunrise..<options.sunset).contains(minute) : !(options.sunset..<options.sunrise).contains(minute)
    }

    /// The items to choose from now.
    func items(isDay: Bool) -> [WallpaperAsset.ID] {
        guard options.timing == .dayAndNight else { return items }
        let own = isDay ? items : nightItems
        return own.isEmpty ? (isDay ? nightItems : items) : own
    }

    /// Where each item begins when they share the day (in minutes) or the week (in days from Sunday).
    static func starts(_ count: Int, sharing length: Int) -> [Int] { (0..<count).map { $0 * length / count } }

    /// The item whose turn the clock or the calendar says it is.
    func scheduled(_ items: [WallpaperAsset.ID], at date: Date, calendar: Calendar = .current) -> WallpaperAsset.ID? {
        let place: Int, length: Int
        switch options.timing {
        case .timeOfDay: (place, length) = (Self.minute(of: date, calendar), 1440)
        case .weekday: (place, length) = (calendar.component(.weekday, from: date) - 1, 7)
        default: return nil
        }
        let items = items.prefix(length)
        return Self.starts(items.count, sharing: length).lastIndex { $0 <= place }.map { items[$0] }
    }

    private static func minute(of date: Date, _ calendar: Calendar) -> Int {
        calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }
}

/// Where a playlist is, from one change to the next.
struct PlaylistRun {
    /// What the playlist showed last. The person may have put something else on the desktop since.
    var last: WallpaperAsset.ID?
    /// The rest of a shuffled round.
    var upcoming: [WallpaperAsset.ID] = []
    var nextChange: Date?
    var isDay: Bool?
    var isDue = false

    mutating func restartTimer(_ options: PlaylistOptions, at date: Date) {
        nextChange = options.usesTimer ? date.addingTimeInterval(Double(max(1, options.minutes)) * 60) : nil
    }

    /// The wallpaper to follow the last one. Shuffling plays each once before any comes again.
    mutating func next(of items: [WallpaperAsset.ID], _ options: PlaylistOptions, isLaunch: Bool = false) -> WallpaperAsset.ID? {
        if isLaunch, options.startsWithFirst { upcoming = []; last = items.first; return last }
        var choices = items
        if options.startsWithFirst, options.playsFirstOnlyAtLaunch, items.count > 1 { choices.removeFirst() }
        guard !choices.isEmpty else { return nil }
        if options.isShuffled {
            upcoming.removeAll { !choices.contains($0) }
            if upcoming.isEmpty {
                upcoming = choices.shuffled()
                if upcoming.count > 1, upcoming.first == last { upcoming.append(upcoming.removeFirst()) }
            }
            last = upcoming.removeFirst()
        } else {
            let place = last.flatMap(choices.firstIndex) ?? -1
            last = choices[(place + 1) % choices.count]
        }
        return last
    }
}

struct WallpaperPlaylist: Codable, Equatable, Identifiable {
    var name: String
    var assetIDs: [WallpaperAsset.ID]
    var nightAssetIDs: [WallpaperAsset.ID]?
    var options: PlaylistOptions?
    var shortcut: Shortcut?
    var id: String { name }
}

// MARK: - Playing playlists

extension AppViewModel {
    /// The playlist of the chosen display.
    var currentPlaylist: DisplayPlaylist {
        let ids = selectedDisplayID.isEmpty ? connectedDisplays.map(\.id) : [selectedDisplayID]
        return ids.lazy.compactMap { self.displayPlaylists[$0] }.first ?? DisplayPlaylist()
    }

    /// The part of the playlist that tiles, checkboxes and buttons act on.
    var playlist: [WallpaperAsset.ID] {
        isEditingNight ? currentPlaylist.nightItems : currentPlaylist.items
    }

    var isEditingNight: Bool { editsNightPlaylist && currentPlaylist.options.timing == .dayAndNight }

    func setPlaylist(_ ids: [WallpaperAsset.ID]) {
        let isNight = isEditingNight
        editPlaylist { if isNight { $0.nightItems = ids } else { $0.items = ids } }
    }

    func togglePlaylist(_ id: WallpaperAsset.ID) {
        setPlaylist(playlist.contains(id) ? playlist.filter { $0 != id } : playlist + [id])
    }

    func setPlaylistOptions(_ options: PlaylistOptions) { editPlaylist { $0.options = options } }

    func editPlaylist(_ change: (inout DisplayPlaylist) -> Void) {
        let ids = selectedDisplayIDs
        var edited = currentPlaylist
        change(&edited)
        guard !ids.isEmpty, ids.contains(where: { displayPlaylists[$0] != edited }) else { return }
        // Other displays keep the playlist as it was.
        if displayPlaylists.contains(where: { !ids.contains($0.key) && $0.value.id == edited.id }) { edited.id = UUID() }
        for id in ids { displayPlaylists[id] = edited }
        savePlaylists()
        updatePlaylistRuns()
    }

    func savePlaylist(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), playlist = currentPlaylist
        guard !name.isEmpty, !playlist.isEmpty else { return }
        savedPlaylists.removeAll { $0.name == name }
        savedPlaylists.append(WallpaperPlaylist(name: name, assetIDs: playlist.items, nightAssetIDs: playlist.nightItems, options: playlist.options))
        storeSavedPlaylists()
    }

    func loadPlaylist(_ saved: WallpaperPlaylist) {
        editPlaylist {
            $0.items = saved.assetIDs
            $0.nightItems = saved.nightAssetIDs ?? []
            if let options = saved.options { $0.options = options }
        }
    }

    func deletePlaylist(_ saved: WallpaperPlaylist) {
        savedPlaylists.removeAll { $0.name == saved.name }
        storeSavedPlaylists()
    }

    func setShortcut(_ shortcut: Shortcut?, forPlaylist name: String) {
        guard let index = savedPlaylists.firstIndex(where: { $0.name == name }) else { return }
        savedPlaylists[index].shortcut = shortcut
        storeSavedPlaylists()
    }

    /// Playlists that change the wallpaper by themselves, with the displays each one plays on.
    var activePlaylists: [(playlist: DisplayPlaylist, displays: Set<String>)] {
        Dictionary(grouping: displayPlaylists, by: { $0.value.id }).values.compactMap { entries in
            guard let playlist = entries.first?.value else { return nil }
            let count = Set(playable(playlist.items) + (playlist.options.timing == .dayAndNight ? playable(playlist.nightItems) : [])).count
            return count > 1 ? (playlist, Set(entries.map(\.key))) : nil
        }
        .sorted { $0.playlist.id.uuidString < $1.playlist.id.uuidString }
    }

    private func playable(_ ids: [WallpaperAsset.ID]) -> [WallpaperAsset.ID] {
        ids.filter { id in libraryAssets.contains { $0.id == id && $0.supportStatus == .playable } }
    }

    /// Keeps each playlist where it is; new ones wait their full time first.
    func updatePlaylistRuns(now: Date = Date()) {
        let active = activePlaylists
        playlistRuns = playlistRuns.filter { run in active.contains { $0.playlist.id == run.key } }
        for (playlist, displays) in active {
            let known = playlistRuns[playlist.id]
            var run = known ?? PlaylistRun(last: displays.sorted().lazy.compactMap { self.displayAssignments[$0]?.assetID }.first)
            if known == nil || playlistTimers[playlist.id] != playlist.options { run.restartTimer(playlist.options, at: now) }
            playlistRuns[playlist.id] = run
        }
        playlistTimers = Dictionary(uniqueKeysWithValues: active.map { ($0.playlist.id, $0.playlist.options) })
        startPlaylistTimer(!active.isEmpty)
    }

    /// The first wallpapers after the app opens, on displays that are not already showing the right one.
    func startPlaylists(now: Date = Date()) {
        updatePlaylistRuns(now: now)
        for (playlist, displays) in activePlaylists {
            let options = playlist.options, shown = displays.compactMap { displayAssignments[$0]?.isPlaying == true ? displayAssignments[$0]?.assetID : nil }
            let isShowing = shown.count == displays.count && shown.contains(where: playlist.items(isDay: isDay(playlist, now)).contains)
            if options.startsWithFirst || options.timing == .login || (options.timing == .dayAndNight && options.groupTiming == .login) || !isShowing {
                playNext(playlist, on: displays, now: now, isLaunch: true)
            }
        }
        checkPlaylists(now: now)
    }

    /// Runs every second; does something only when a change is due.
    func checkPlaylists(now: Date = Date()) {
        for (playlist, displays) in activePlaylists {
            guard var run = playlistRuns[playlist.id] else { continue }
            let options = playlist.options
            if !options.isSequence {
                let items = playable(playlist.items)
                if let turn = playlist.scheduled(items, at: now), turn != run.last {
                    run.last = turn
                    playlistRuns[playlist.id] = run
                    play(turn, of: playlist, on: displays)
                }
                continue
            }
            if options.timing == .dayAndNight {
                let day = isDay(playlist, now)
                if let before = run.isDay, before != day, playlist.items(isDay: day) != playlist.items(isDay: before) {
                    run.isDue = true
                    run.upcoming = []
                }
                run.isDay = day
            }
            if let next = run.nextChange, now >= next, !waitsForVideo(options, displays) { run.isDue = true }
            playlistRuns[playlist.id] = run
            if run.isDue, options.changesWhilePaused || !displays.isSubset(of: pausedDisplayIDs) {
                playNext(playlist, on: displays, now: now)
            }
        }
    }

    /// A video that is playing came to its end.
    func videoEnded(_ assetID: WallpaperAsset.ID, now: Date = Date()) {
        for (playlist, displays) in activePlaylists
        where playlist.options.changesWhenVideoEnds && (playlist.options.timing == .timer || playlist.options.timing == .dayAndNight)
            && displays.contains(where: { displayAssignments[$0]?.assetID == assetID }) {
            playNext(playlist, on: displays, now: now)
        }
    }

    private func waitsForVideo(_ options: PlaylistOptions, _ displays: Set<String>) -> Bool {
        guard options.changesWhenVideoEnds, let id = displays.sorted().lazy.compactMap({ self.displayAssignments[$0]?.assetID }).first else { return false }
        return libraryAssets.contains { $0.id == id && $0.kind == .video }
    }

    private func isDay(_ playlist: DisplayPlaylist, _ now: Date) -> Bool { playlist.isDay(at: now, isDark: isSystemDark()) }

    func playNext(_ playlist: DisplayPlaylist, on displays: Set<String>, now: Date = Date(), isLaunch: Bool = false) {
        guard var run = playlistRuns[playlist.id] else { return }
        let items = playable(playlist.items(isDay: isDay(playlist, now)))
        // It goes on from the wallpaper on the desktop, whoever chose that one.
        if let shown = displays.sorted().lazy.compactMap({ self.displayAssignments[$0]?.assetID }).first, items.contains(shown) { run.last = shown }
        run.isDue = false
        run.restartTimer(playlist.options, at: now)
        // One that cannot be played must not stop the others.
        for attempt in 0..<max(1, items.count) {
            guard let id = playlist.options.isSequence
                ? run.next(of: items, playlist.options, isLaunch: isLaunch && attempt == 0) : playlist.scheduled(items, at: now) else { break }
            run.last = id
            playlistRuns[playlist.id] = run
            if play(id, of: playlist, on: displays) { return }
        }
        playlistRuns[playlist.id] = run
    }

    @discardableResult
    private func play(_ id: WallpaperAsset.ID, of playlist: DisplayPlaylist, on displays: Set<String>) -> Bool {
        let connected = displays.intersection(connectedDisplays.map(\.id))
        let targets = connected.isEmpty ? displays : connected
        guard let asset = libraryAssets.first(where: { $0.id == id }) else { return false }
        if targets.allSatisfy({ displayAssignments[$0]?.assetID == id && displayAssignments[$0]?.isPlaying == true }) { return true }
        return playFromPlaylist(asset, on: targets, transition: playlist.options.transition, duration: playlist.options.transitionMilliseconds / 1000)
    }
}
